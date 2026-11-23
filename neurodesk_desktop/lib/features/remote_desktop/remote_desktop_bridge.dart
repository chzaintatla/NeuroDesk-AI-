import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/config/agent_key.dart';
import '../../core/config/app_config.dart';
import '../../core/network/device_credential.dart';
import '../agent/services/python_agent_launcher.dart';

class RemoteDesktopState {
  const RemoteDesktopState({this.phase = 'idle', this.sessionId, this.requester = '', this.aiPaused = false, this.message});

  /// idle | connecting | awaiting_approval | active
  final String phase;
  final String? sessionId;
  final String requester;

  /// Work the user paused from the phone and that still waits; this PC can resume it once the phone is gone.
  final bool aiPaused;

  /// Why the last request did not work.
  final String? message;

  bool get open => phase != 'idle';
}

/// The PC side of Remote Desktop in this app, which only introduces the agent to the server: it takes the PC's side of the session
/// with the pairing credential and hands that to the agent. The agent asks the person at the PC, streams and takes the input;
/// nothing here can approve a session.
class RemoteDesktopBridge extends Notifier<RemoteDesktopState> {
  static const _agent = 'http://127.0.0.1:8002';
  static const _backend = AppConfig.backendUrl;

  http.Client _client = http.Client();
  Future<String?> Function(int deviceId) _credential = DeviceCredential.read;
  Future<bool> Function()? _ensureAgent;
  Timer? _timer;
  bool _disposed = false;

  @override
  RemoteDesktopState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
    });
    return const RemoteDesktopState();
  }

  @visibleForTesting
  void configureForTesting({required http.Client client, required Future<String?> Function(int) credential, required Future<bool> Function() ensureAgent}) {
    _client = client;
    _credential = credential;
    _ensureAgent = ensureAgent;
  }

  Map<String, dynamic> _json(http.Response r) {
    try {
      return (jsonDecode(r.body) as Map).cast<String, dynamic>();
    } catch (_) {
      return const {};
    }
  }

  Future<Map<String, dynamic>> _agentPost(String path, [Map<String, dynamic> body = const {}]) async => _json(await _client
      .post(Uri.parse('$_agent$path'), headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode(body))
      .timeout(const Duration(seconds: 12)));

  Future<void> start(String sessionId, int deviceId) async {
    if (state.sessionId == sessionId) return;
    state = RemoteDesktopState(phase: 'connecting', sessionId: sessionId);
    try {
      final credential = await _credential(deviceId);
      if (credential == null || credential.isEmpty) {
        return await _refuse(sessionId, 'This PC has no pairing credential. Pair it again with the QR code.');
      }
      final ensure = _ensureAgent ?? ref.read(pythonAgentLauncherProvider).ensureRunning;
      if (!await ensure()) return await _refuse(sessionId, 'The NeuroDesk agent on this PC could not be started.');
      final response = await _client
          .post(Uri.parse('$_backend/api/remote/attach'),
              headers: {'Content-Type': 'application/json', 'X-Device-Token': credential, 'X-Device-Id': '$deviceId'},
              body: jsonEncode({'session_id': sessionId}))
          .timeout(const Duration(seconds: 20));
      final session = _json(response);
      if (response.statusCode != 200) {
        final detail = session['detail'];
        return await _refuse(sessionId, detail is Map ? '${detail['message']}' : 'The server refused this PC.');
      }
      if (state.sessionId != sessionId) return; // the phone gave up meanwhile
      final started = await _agentPost('/remote/start', {
        'session_id': sessionId,
        'backend_url': _backend,
        'token': session['session_token'],
        'requester': session['requester'],
        'code': session['code'],
        'expires_in': session['expires_in'],
        // which phone: a PC that trusts it starts without the question (an older server sends none, so the PC just asks)
        'phone_id': session['phone_id'] ?? '',
      });
      if (started['ok'] != true) {
        return await _refuse(sessionId, (started['error'] as String?) ?? 'The agent on this PC does not support Remote Desktop. Restart it to update it.');
      }
      state = RemoteDesktopState(phase: 'awaiting_approval', sessionId: sessionId, requester: '${session['requester'] ?? ''}');
      watch();
    } catch (e) {
      debugPrint('[RemoteDesktop] could not start: $e');
      await _refuse(sessionId, 'This PC could not start Remote Desktop.');
    }
  }

  /// The phone asked but this PC will not: say why, so the phone does not wait.
  Future<void> refuse(String sessionId, String why) => _refuse(sessionId, why);

  Future<void> _refuse(String sessionId, String why) async {
    if (_disposed) return;
    state = RemoteDesktopState(message: why);
    try {
      final token = (await SharedPreferences.getInstance()).getString('access_token') ?? '';
      await _client
          .post(Uri.parse('$_backend/api/remote/disconnect'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'},
              body: jsonEncode({'session_id': sessionId, 'reason': why}))
          .timeout(const Duration(seconds: 10));
    } catch (_) {} // the server also ends a session the PC never joined
  }

  Future<void> stop({String? sessionId, String reason = 'stopped_on_pc'}) async {
    final id = sessionId ?? state.sessionId;
    try {
      await _agentPost('/remote/stop', {'session_id': ?id, 'reason': reason});
    } catch (_) {}
    if (_disposed || id != state.sessionId) return;
    state = RemoteDesktopState(aiPaused: state.aiPaused);
    watch();
  }

  Future<void> resumeAi() async {
    try {
      await _agentPost('/remote/ai/resume');
    } catch (_) {}
    await refresh();
  }

  /// Follows the agent while a session is open or paused work waits. Nothing is polled otherwise.
  void watch() {
    if (_disposed) return;
    _timer ??= Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  Future<void> refresh() async {
    try {
      final response = await _client.get(Uri.parse('$_agent/remote/status'), headers: AgentKey.headers()).timeout(const Duration(seconds: 3));
      if (_disposed || response.statusCode != 200) return;
      final status = _json(response);
      if (state.phase == 'connecting') return; // the agent does not know this session yet
      final active = status['active'] == true;
      final control = (status['control'] as Map?) ?? const {};
      state = RemoteDesktopState(
        phase: !active ? 'idle' : status['state'] == 'active' ? 'active' : 'awaiting_approval',
        sessionId: active ? status['session_id'] as String? : null,
        requester: active ? '${status['requester'] ?? ''}' : '',
        aiPaused: control['paused'] == true && control['pause_reason'] != 'approval',
        message: state.message,
      );
      if (!state.open && !state.aiPaused) {
        _timer?.cancel();
        _timer = null;
      }
    } catch (e) {
      debugPrint('[RemoteDesktop] status failed: $e');
    }
  }
}

final remoteDesktopProvider = NotifierProvider<RemoteDesktopBridge, RemoteDesktopState>(RemoteDesktopBridge.new);
