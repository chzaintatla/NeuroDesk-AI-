import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/remote_view/rtc_link.dart';

enum RemoteViewPhase { starting, waiting, live, ended, error }

/// The phone's side of the remote view of the PC's browser: opens the session, shows the pictures the PC sends, and sends back what the
/// user does (tap, long press, scroll, typing, keys). Everything goes through the server (see the backend's remote view service).
class RemoteViewController extends ChangeNotifier {
  RemoteViewController({
    required this.deviceId,
    ApiClient? api,
    this.frameGap = const Duration(milliseconds: 90),
    this.noFrameLimit = const Duration(seconds: 25),
    this.rtcFactory,
    this.directTimeout = const Duration(seconds: 20),
    this.signalGap = const Duration(milliseconds: 400),
  }) : _api = api ?? ApiClient();

  final int deviceId;
  final ApiClient _api;
  final Duration frameGap;
  final Duration noFrameLimit;

  /// Makes the phone's end of the direct video connection (see rtc_link.dart). Null: the picture relay only.
  final RtcLink Function()? rtcFactory;

  /// How long to wait for the direct connection to come up before staying on the relay.
  final Duration directTimeout;
  final Duration signalGap;

  /// The direct connection, while it is up. The screen shows its video instead of the relay's pictures.
  RtcLink? link;
  bool direct = false;
  StreamSubscription<dynamic>? _linkSubs;
  StreamSubscription<dynamic>? _candSubs;

  RemoteViewPhase phase = RemoteViewPhase.starting;
  String? message;
  Uint8List? frame;
  int frameSeq = 0;
  double aspect = 16 / 10;
  String quality = 'normal';
  bool phoneView = false;
  String? sessionId;
  int framesShown = 0;
  bool _disposed = false;
  DateTime _lastScroll = DateTime.fromMillisecondsSinceEpoch(0);

  bool get live => phase == RemoteViewPhase.live || phase == RemoteViewPhase.waiting;

  static String describe(Object e) {
    if (e is DioException) {
      final d = e.response?.data;
      if (d is Map && d['detail'] is Map && (d['detail'] as Map)['message'] is String) return (d['detail'] as Map)['message'] as String;
      if (d is Map && d['detail'] is String) return d['detail'] as String;
      return 'Cannot reach the server. Check your connection and try again.';
    }
    return 'Something went wrong. Try again.';
  }

  void _set(RemoteViewPhase p, {String? msg}) {
    phase = p;
    message = msg;
    if (!_disposed) notifyListeners();
  }

  Future<void> start() async {
    var servers = <Map<String, dynamic>>[];
    try {
      final r = await _api.post('/screen/stream/start', body: {'device_id': deviceId, 'target_window': 'browser'});
      sessionId = r.data['session_id'] as String?;
      servers = [for (final s in ((r.data['ice_servers'] as List?) ?? const [])) (s as Map).cast<String, dynamic>()];
      if (sessionId == null) throw StateError('no session');
    } catch (e) {
      _set(RemoteViewPhase.error, msg: describe(e));
      return;
    }
    _set(RemoteViewPhase.waiting);
    unawaited(_frameLoop(sessionId!));
    if (rtcFactory != null) unawaited(_connectDirect(sessionId!, servers));
  }

  /// Tries a direct video connection to the PC next to the relay: offer, wait for the PC's answer (through the server), wait for the
  /// path to come up. Any failure just leaves the relay in charge; nothing here can end the view.
  Future<void> _connectDirect(String id, List<Map<String, dynamic>> servers) async {
    try {
      final l = rtcFactory!();
      final sdp = await l.createOffer(servers);
      if (_disposed || sessionId != id) return l.close();
      link = l;
      _candSubs = l.localCandidates.listen((c) {
        if (sessionId == id) unawaited(_signal(id, 'ice_candidate', c));
      });
      final up = Completer<bool>();
      _linkSubs = l.connected.listen((ok) {
        if (ok && !up.isCompleted) up.complete(true);
        if (!ok) {
          if (!up.isCompleted) up.complete(false);
          if (direct) {
            direct = false; // the PC sees it drop and resumes the relay pictures by itself
            if (!_disposed) notifyListeners();
          }
        }
      });
      await _signal(id, 'offer', {'sdp': sdp});
      unawaited(_signalLoop(id, l));
      final ok = await up.future.timeout(directTimeout, onTimeout: () => false);
      if (ok && !_disposed && sessionId == id) {
        direct = true;
        if (phase == RemoteViewPhase.waiting) phase = RemoteViewPhase.live;
        notifyListeners();
      } else if (!ok) {
        await _dropDirect();
      }
    } catch (e) {
      debugPrint('[RemoteView] direct connection not available: $e');
      await _dropDirect();
    }
  }

  Future<void> _signal(String id, String type, Map<String, dynamic> data) async {
    try {
      await _api.post('/screen/stream/signal', body: {'session_id': id, 'signal_type': type, 'data': data, 'role': 'phone'});
    } catch (_) {}
  }

  /// Reads the PC's answer (and any candidates). It keeps going, slowly, while the direct connection is up: that is what tells the
  /// server the phone is still looking (the pictures no longer pass through it), and how the phone learns the view ended.
  Future<void> _signalLoop(String id, RtcLink l) async {
    var after = 0;
    while (!_disposed && sessionId == id && live && link == l) {
      try {
        final r = await _api.get('/screen/stream/$id/signals?role=phone&after=$after');
        for (final s in ((r.data['signals'] as List?) ?? const [])) {
          final sig = (s as Map).cast<String, dynamic>();
          after = (sig['seq'] as int?) ?? after;
          final data = ((sig['data'] as Map?) ?? const {}).cast<String, dynamic>();
          if (sig['type'] == 'answer') await l.setAnswer(data['sdp'] as String);
          if (sig['type'] == 'ice_candidate') await l.addCandidate(data);
        }
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        if (code == 404 || code == 410) {
          _set(RemoteViewPhase.ended, msg: code == 410 ? 'Ended after 15 minutes without use.' : 'The view was ended on the PC.');
          return;
        }
      } catch (_) {}
      await Future<void>.delayed(direct ? const Duration(seconds: 5) : signalGap);
    }
  }

  Future<void> _dropDirect() async {
    direct = false;
    final l = link;
    link = null;
    await _linkSubs?.cancel();
    await _candSubs?.cancel();
    _linkSubs = _candSubs = null;
    try {
      await l?.close();
    } catch (_) {}
    if (!_disposed) notifyListeners();
  }

  Future<void> _frameLoop(String id) async {
    var lastFrame = DateTime.now();
    while (!_disposed && sessionId == id && live) {
      if (direct) { // the video comes straight from the PC; the relay waits (it takes over again if the direct path drops)
        lastFrame = DateTime.now();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        continue;
      }
      try {
        final r = await _api.getBytes('/screen/stream/$id/frame?after=$frameSeq');
        final code = r.statusCode ?? 0;
        if (code == 404 || code == 410) {
          _set(RemoteViewPhase.ended, msg: code == 410 ? 'Ended after 15 minutes without use.' : 'The view was ended on the PC.');
          return;
        }
        if (code == 200 && r.data != null && r.data!.isNotEmpty) {
          frame = Uint8List.fromList(r.data!);
          frameSeq = int.tryParse(r.headers.value('x-frame-seq') ?? '') ?? frameSeq + 1;
          final w = double.tryParse(r.headers.value('x-frame-width') ?? ''), h = double.tryParse(r.headers.value('x-frame-height') ?? '');
          if (w != null && h != null && w > 0 && h > 0) aspect = w / h;
          framesShown++;
          lastFrame = DateTime.now();
          if (phase != RemoteViewPhase.live) phase = RemoteViewPhase.live;
          if (!_disposed) notifyListeners();
        } else if (DateTime.now().difference(lastFrame) > noFrameLimit) {
          _set(RemoteViewPhase.error, msg: 'The PC is not sending pictures. Is NeuroDesk running there, with a browser window open?');
          unawaited(_endOnServer(id));
          return;
        }
      } catch (_) {
        if (DateTime.now().difference(lastFrame) > noFrameLimit) {
          _set(RemoteViewPhase.error, msg: 'Lost the connection to the server.');
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      await Future<void>.delayed(frameGap);
    }
  }

  Future<void> _send(Map<String, dynamic> event) async {
    final id = sessionId;
    if (id == null || !live) return;
    final l = link;
    if (direct && l != null && l.channelOpen) { // straight to the PC, no server in between
      try {
        l.sendInput(jsonEncode(event));
        return;
      } catch (_) {} // the channel just closed: fall through to the server
    }
    try {
      await _api.post('/screen/stream/$id/input', body: event);
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 404 || code == 410) _set(RemoteViewPhase.ended, msg: 'The view has ended.');
    } catch (_) {}
  }

  /// [x] and [y] are positions on the picture from 0 to 1.
  Future<void> tap(double x, double y) => _send({'action': 'tap', 'x': x.clamp(0.0, 1.0), 'y': y.clamp(0.0, 1.0)});
  Future<void> doubleTap(double x, double y) => _send({'action': 'double_tap', 'x': x.clamp(0.0, 1.0), 'y': y.clamp(0.0, 1.0)});
  Future<void> longPress(double x, double y) => _send({'action': 'long_press', 'x': x.clamp(0.0, 1.0), 'y': y.clamp(0.0, 1.0)});

  /// A finger drag of [dy] pixels (negative = finger moved up = the page goes down). Sent at most every 80 ms so a long drag does not flood.
  Future<void> scroll(double x, double y, double dy) {
    final now = DateTime.now();
    if (now.difference(_lastScroll) < const Duration(milliseconds: 80)) return Future.value();
    _lastScroll = now;
    return _send({'action': 'scroll', 'x': x.clamp(0.0, 1.0), 'y': y.clamp(0.0, 1.0), 'delta': (dy * 4).round().clamp(-1200, 1200)});
  }

  Future<void> typeText(String text) async {
    for (var i = 0; i < text.length; i += 400) {
      await _send({'action': 'text', 'text': text.substring(i, i + 400 > text.length ? text.length : i + 400)});
    }
  }

  Future<void> key(String key) => _send({'action': 'key', 'key': key});

  /// Address bar: focus it, type, Enter. Anything without a dot or a scheme is searched by the browser itself.
  Future<void> goTo(String address) async {
    final a = address.trim();
    if (a.isEmpty) return;
    await key('ctrl+l');
    await typeText(a);
    await key('enter');
  }

  Future<void> back() => key('alt+left');
  Future<void> forward() => key('alt+right');
  Future<void> reload() => key('f5');
  Future<void> zoomIn() => key('ctrl+=');
  Future<void> zoomOut() => key('ctrl+-');

  Future<void> _setting(Map<String, dynamic> body) async {
    final id = sessionId;
    if (id == null) return;
    try {
      await _api.post('/screen/stream/$id/settings', body: body);
    } catch (_) {}
  }

  Future<void> setQuality(String q) async {
    quality = q;
    notifyListeners();
    await _setting({'quality': q});
  }

  /// The browser window narrowed to phone width, so sites show their phone layout.
  Future<void> setPhoneView(bool on) async {
    phoneView = on;
    notifyListeners();
    await _setting({'mobile_view': on});
  }

  Future<void> _endOnServer(String id) async {
    try {
      await _api.post('/screen/stream/stop', body: {'session_id': id});
    } catch (_) {}
  }

  /// Ends the view for good: the PC's banner goes and it stops capturing.
  Future<void> stop() async {
    final id = sessionId;
    if (phase != RemoteViewPhase.ended && phase != RemoteViewPhase.error) _set(RemoteViewPhase.ended, msg: 'You stopped sharing.');
    sessionId = null;
    await _dropDirect();
    if (id != null) await _endOnServer(id);
  }

  @override
  void dispose() {
    _disposed = true;
    final id = sessionId;
    sessionId = null;
    unawaited(_dropDirect());
    if (id != null) unawaited(_endOnServer(id)); // leaving the screen ends the view
    super.dispose();
  }
}
