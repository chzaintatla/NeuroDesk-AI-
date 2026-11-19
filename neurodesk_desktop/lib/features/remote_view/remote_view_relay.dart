import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/config/agent_key.dart';
import '../../core/config/app_config.dart';

/// What the "phone is viewing" banner shows.
class RemoteViewState {
  final bool active;
  final String? sessionId;
  final String windowTitle;
  final int frames;
  final String? message; // why it ended, or what went wrong
  const RemoteViewState({this.active = false, this.sessionId, this.windowTitle = '', this.frames = 0, this.message});

  RemoteViewState copyWith({bool? active, String? sessionId, String? windowTitle, int? frames, String? message}) => RemoteViewState(
        active: active ?? this.active,
        sessionId: sessionId ?? this.sessionId,
        windowTitle: windowTitle ?? this.windowTitle,
        frames: frames ?? this.frames,
        message: message,
      );
}

/// The PC side of the phone's remote view. The server tells this app a session was opened (`remote_view.start`); from then on this
/// app (1) asks the local agent for pictures of the browser window and uploads them, (2) collects the phone's taps from the server and
/// hands each to the agent, which types and clicks for real, and (3) ends everything when the phone stops, the agent ends it (idle for
/// 15 minutes, Emergency Stop, the window closed) or the user presses Stop in the banner.
class RemoteViewNotifier extends Notifier<RemoteViewState> {
  static const _agent = 'http://127.0.0.1:8002';
  static const _backend = AppConfig.backendUrl;
  Map<String, dynamic> _settings = const {'max_width': 720, 'jpeg_quality': 60, 'mobile_view': false};
  bool _mobileApplied = false;
  http.Client _client = http.Client();
  bool _disposed = false;

  @override
  RemoteViewState build() {
    ref.onDispose(() => _disposed = true); // the loops end with the provider
    return const RemoteViewState();
  }

  @visibleForTesting
  set client(http.Client c) => _client = c;

  Future<Map<String, String>> _auth() async {
    final token = (await SharedPreferences.getInstance()).getString('access_token') ?? '';
    return {'Authorization': 'Bearer $token'};
  }

  Map<String, dynamic>? _json(http.Response r) {
    try {
      final d = jsonDecode(r.body);
      return d is Map ? d.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> start(String sessionId) async {
    if (state.active && state.sessionId == sessionId) return;
    if (state.active) await stop(reason: 'Another remote view started.');
    _mobileApplied = false;
    _settings = const {'max_width': 720, 'jpeg_quality': 60, 'mobile_view': false};
    final r = await _client.post(Uri.parse('$_agent/screen/stream/start'),
        headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode({'session_id': sessionId, 'target': 'browser'}));
    final j = _json(r);
    if (r.statusCode != 200 || j == null || j['ok'] != true) {
      state = RemoteViewState(message: (j?['error'] as String?) ?? 'The PC could not share the browser.');
      await _tellServerStop(sessionId);
      return;
    }
    state = RemoteViewState(active: true, sessionId: sessionId);
    _direct = false;
    unawaited(_frameLoop(sessionId));
    unawaited(_inputLoop(sessionId));
    unawaited(_signalLoop(sessionId));
  }

  /// True while the phone and this PC's agent have a direct video connection: the pictures then go straight to the phone and the
  /// relay upload below pauses (it carries on by itself if the direct connection drops).
  bool _direct = false;
  bool get direct => _direct;

  /// The phone's WebRTC messages: its offer is handed to the agent, which answers; the answer goes back to the phone through the
  /// server. Candidates from the phone are handed to the agent as they come. Nothing here is needed for the relay to work.
  Future<void> _signalLoop(String id) async {
    var after = 0;
    var iceServers = const <dynamic>[];
    while (_current(id)) {
      try {
        final r = await _client.get(Uri.parse('$_backend/screen/stream/$id/signals?role=pc&after=$after'), headers: await _auth());
        if (r.statusCode == 404 || r.statusCode == 410) return; // the input loop ends the session
        final j = _json(r);
        if (j != null) {
          iceServers = (j['ice_servers'] as List?) ?? iceServers;
          for (final s in ((j['signals'] as List?) ?? const [])) {
            if (!_current(id)) return;
            final sig = (s as Map).cast<String, dynamic>();
            after = (sig['seq'] as int?) ?? after;
            final data = ((sig['data'] as Map?) ?? const {}).cast<String, dynamic>();
            if (sig['type'] == 'offer') {
              final a = _json(await _client.post(Uri.parse('$_agent/screen/rtc/offer'),
                  headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode({'session_id': id, 'sdp': data['sdp'], 'ice_servers': iceServers})));
              if (a != null && a['ok'] == true) {
                await _client.post(Uri.parse('$_backend/screen/stream/signal'),
                    headers: {...await _auth(), 'Content-Type': 'application/json'},
                    body: jsonEncode({'session_id': id, 'signal_type': 'answer', 'role': 'pc', 'data': {'sdp': a['sdp']}}));
              } // otherwise the phone never gets an answer and stays on the relay
            } else if (sig['type'] == 'ice_candidate') {
              await _client.post(Uri.parse('$_agent/screen/rtc/candidate'),
                  headers: AgentKey.headers({'Content-Type': 'application/json'}),
                  body: jsonEncode({'session_id': id, 'candidate': data['candidate'] ?? '', 'sdpMid': data['sdpMid'], 'sdpMLineIndex': data['sdpMLineIndex']}));
            }
          }
        }
      } catch (e) {
        debugPrint('[RemoteView] signal step failed: $e');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      await Future<void>.delayed(Duration(milliseconds: _direct ? 1500 : 400));
    }
  }

  bool _current(String id) => !_disposed && state.active && state.sessionId == id;

  Future<void> _frameLoop(String id) async {
    var lastStatus = DateTime.fromMillisecondsSinceEpoch(0);
    while (_current(id)) {
      final began = DateTime.now();
      try {
        if (began.difference(lastStatus) > const Duration(seconds: 2)) {
          lastStatus = began;
          final s = _json(await _client.get(Uri.parse('$_agent/screen/stream/status'), headers: AgentKey.headers()));
          if (s != null && s['active'] != true) {
            await stop(reason: s['ended_reason'] == 'idle_timeout' ? 'Ended: nobody used it for 15 minutes.' : s['ended_reason'] == 'emergency_stop' ? 'Ended: Emergency Stop.' : 'Ended.');
            return;
          }
          if (s != null && _current(id)) state = state.copyWith(windowTitle: (s['window_title'] as String?) ?? '');
          if (s != null) _direct = s['rtc_connected'] == true;
        }
        if (_direct) { // the phone is receiving video directly: no pictures to upload
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }
        final q = Uri(queryParameters: {'max_width': '${_settings['max_width']}', 'quality': '${_settings['jpeg_quality']}'}).query;
        final f = _json(await _client.get(Uri.parse('$_agent/screen/stream/frame?$q'), headers: AgentKey.headers()));
        if (f != null && f['ok'] == true) {
          final up = await _client.post(Uri.parse('$_backend/screen/stream/$id/frame'),
              headers: {...await _auth(), 'Content-Type': 'image/jpeg', 'X-Frame-Width': '${f['width']}', 'X-Frame-Height': '${f['height']}'},
              body: base64Decode(f['image_base64'] as String));
          if (up.statusCode == 404 || up.statusCode == 410) {
            await stop(reason: 'The phone ended the view.', tellServer: false);
            return;
          }
          if (_current(id)) state = state.copyWith(frames: state.frames + 1);
        } else if (f != null && (f['code'] == 'no_session' || f['code'] == 'window_closed')) {
          await stop(reason: f['code'] == 'window_closed' ? 'Ended: the browser window was closed.' : 'Ended.');
          return;
        }
      } catch (e) {
        debugPrint('[RemoteView] frame step failed: $e');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      final spent = DateTime.now().difference(began);
      if (spent < const Duration(milliseconds: 110)) await Future<void>.delayed(const Duration(milliseconds: 110) - spent);
    }
  }

  Future<void> _inputLoop(String id) async {
    while (_current(id)) {
      try {
        final r = await _client.get(Uri.parse('$_backend/screen/stream/$id/input'), headers: await _auth());
        if (r.statusCode == 404 || r.statusCode == 410) {
          await stop(reason: 'The phone ended the view.', tellServer: false);
          return;
        }
        final j = _json(r);
        if (j != null) {
          final s = (j['settings'] as Map?)?.cast<String, dynamic>();
          if (s != null) await _applySettings(s);
          for (final e in ((j['events'] as List?) ?? const [])) {
            if (!_current(id)) return;
            final ev = (e as Map).cast<String, dynamic>();
            await _client.post(Uri.parse('$_agent/screen/stream/input'),
                headers: AgentKey.headers({'Content-Type': 'application/json'}),
                body: jsonEncode({'action': ev['action'], 'x': ev['x'] ?? 0.5, 'y': ev['y'] ?? 0.5, 'delta': ev['delta'] ?? 0, 'text': ev['text'] ?? '', 'key': ev['key'] ?? ''}));
          }
        }
      } catch (e) {
        debugPrint('[RemoteView] input step failed: $e');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  Future<void> _applySettings(Map<String, dynamic> s) async {
    if (s['max_width'] != null && s['max_width'] != _settings['max_width'] && _direct) {
      await _client.post(Uri.parse('$_agent/screen/rtc/quality'), headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode({'max_width': s['max_width']}));
    }
    _settings = s;
    final wantMobile = s['mobile_view'] == true;
    if (wantMobile != _mobileApplied) {
      _mobileApplied = wantMobile;
      await _client.post(Uri.parse('$_agent/screen/stream/mobile_mode'),
          headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode({'enabled': wantMobile, 'width': 420}));
    }
  }

  /// The phone asked, but this PC will not: say so to the server so the phone stops waiting.
  Future<void> refuse(String sessionId, String why) async {
    state = RemoteViewState(message: why);
    await _tellServerStop(sessionId);
  }

  Future<void> _tellServerStop(String id) async {
    try {
      await _client.post(Uri.parse('$_backend/screen/stream/stop'), headers: {...await _auth(), 'Content-Type': 'application/json'}, body: jsonEncode({'session_id': id}));
    } catch (_) {}
  }

  /// Ends the view: the banner goes away, the agent stops capturing and refuses input. [tellServer] is false when the server already knows.
  Future<void> stop({String reason = 'Stopped.', bool tellServer = true}) async {
    if (_disposed) return;
    final id = state.sessionId;
    if (id == null) return;
    state = RemoteViewState(message: reason);
    _direct = false;
    try {
      await _client.post(Uri.parse('$_agent/screen/rtc/close'), headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode({'session_id': id}));
    } catch (_) {}
    try {
      await _client.post(Uri.parse('$_agent/screen/stream/stop'), headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode({'session_id': id}));
    } catch (_) {}
    if (tellServer) await _tellServerStop(id);
  }
}

final remoteViewProvider = NotifierProvider<RemoteViewNotifier, RemoteViewState>(RemoteViewNotifier.new);
