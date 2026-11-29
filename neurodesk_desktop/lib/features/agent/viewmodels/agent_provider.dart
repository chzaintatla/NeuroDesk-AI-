import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io' show SocketException;
import '../../../core/config/agent_key.dart';
import '../../remote_desktop/ai_control_gate.dart';
import '../../remote_desktop/remote_desktop_bridge.dart';
import '../../remote_view/remote_view_relay.dart';
import '../services/agent_server_service.dart';
import '../services/python_agent_launcher.dart';
import '../../../core/network/websocket_service.dart';
import '../../../core/network/device_credential.dart';
import '../../../core/config/app_config.dart';

class AgentState {
  final bool isRunning;
  final int port;
  final String aesKey;
  final String ipAddress;
  final int? deviceId;
  final bool stopped;

  AgentState({
    required this.isRunning,
    required this.port,
    required this.aesKey,
    required this.ipAddress,
    this.deviceId,
    this.stopped = false,
  });

  AgentState copyWith({
    bool? isRunning,
    int? port,
    String? aesKey,
    String? ipAddress,
    int? deviceId,
    bool? stopped,
  }) {
    return AgentState(
      isRunning: isRunning ?? this.isRunning,
      port: port ?? this.port,
      aesKey: aesKey ?? this.aesKey,
      ipAddress: ipAddress ?? this.ipAddress,
      deviceId: deviceId ?? this.deviceId,
      stopped: stopped ?? this.stopped,
    );
  }
}

class AgentNotifier extends Notifier<AgentState> {
  AgentServerService? _service;
  StreamSubscription<Map<String, dynamic>>? _wsSub;
  final Set<int> _handledCommands = {};
  static const String _baseUrl = AppConfig.backendUrl;

  /// Holds AI tasks while the phone's user has control of the PC (Remote Desktop).
  late AiControlGate _gate;

  @override
  AgentState build() {
    _gate = AiControlGate(onWaiting: () => ref.read(remoteDesktopProvider.notifier).watch());
    ref.onDispose(() {
      // state must not be changed while the provider is being disposed: stop the server directly
      _service?.stopServer();
      _service?.dispose();
      _service = null;
      _wsSub?.cancel();
    });
    return AgentState(isRunning: false, port: -1, aesKey: '', ipAddress: '');
  }

  Future<void> startServer(String ip) async {
    if (state.isRunning) return;

    final key = enc.Key.fromSecureRandom(32);
    final keyString = key.base64;

    _service = AgentServerService(keyString);
    final port = await _service!.startServer();

    if (port != -1) {
      state = state.copyWith(isRunning: true, port: port, aesKey: keyString, ipAddress: ip);
      debugPrint('[Agent] Server running on port $port');
    }
  }

  /// Connect to backend WebSocket and start listening for remote commands.
  void connectToBackend(int deviceId) {
    final ws = ref.read(desktopWsServiceProvider);
    ws.connect(deviceId);
    state = state.copyWith(deviceId: deviceId);

    _wsSub?.cancel();
    _wsSub = ws.messages.listen(_handleBackendMessage);
    debugPrint('[Agent] Connected to backend WS as device $deviceId');
  }

  static const String _pythonAgentUrl = 'http://127.0.0.1:8002';

  /// Builds one message in the shared envelope used on /ws/{device_id}:
  /// {message_id, type, task_id, timestamp, payload}.
  Map<String, dynamic> _buildMessage(String type, Map<String, dynamic> payload, {String? taskId}) {
    return {
      'message_id': 'msg_${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}',
      'type': type,
      'task_id': taskId,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'payload': payload,
    };
  }

  /// Emergency Stop: refuse new work and kill whatever the Python agent has
  /// in flight. [fromRemote] is true when this was triggered by the backend
  /// relaying a mobile-initiated stop over WS, rather than a local button —
  /// either way the effect is the same.
  Future<void> emergencyStop({bool fromRemote = false}) async {
    state = state.copyWith(stopped: true);
    debugPrint('[Agent] Emergency stop engaged${fromRemote ? ' (remote)' : ''}');
    try {
      await http.post(Uri.parse('$_pythonAgentUrl/agent/stop'), headers: AgentKey.headers()).timeout(const Duration(seconds: 5));
    } catch (e) {
      debugPrint('[Agent] Could not reach Python agent to stop it: $e');
    }
  }

  Future<void> resumeAgent({bool fromRemote = false}) async {
    state = state.copyWith(stopped: false);
    debugPrint('[Agent] Resumed${fromRemote ? ' (remote)' : ''}');
    try {
      await http.post(Uri.parse('$_pythonAgentUrl/agent/resume'), headers: AgentKey.headers()).timeout(const Duration(seconds: 5));
    } catch (e) {
      debugPrint('[Agent] Could not reach Python agent to resume it: $e');
    }
  }

  Future<void> _handleBackendMessage(Map<String, dynamic> msg) async {
    final type = msg['type'] as String? ?? '';

    if (type == 'agent.stop') {
      await emergencyStop(fromRemote: true);
      return;
    }
    if (type == 'agent.resume') {
      await resumeAgent(fromRemote: true);
      return;
    }
    if (type == 'remote_view.start' || type == 'remote_view.stop') {
      final id = ((msg['payload'] as Map?)?['session_id']) as String?;
      if (id != null) {
        final relay = ref.read(remoteViewProvider.notifier);
        if (type == 'remote_view.start') {
          if (state.stopped) {
            await relay.refuse(id, 'Emergency Stop is on.');
          } else {
            await relay.start(id);
          }
        } else if (ref.read(remoteViewProvider).sessionId == id) {
          await relay.stop(reason: 'The phone ended the view.', tellServer: false);
        }
      }
      return;
    }
    if (type == 'remote_desktop.start' || type == 'remote_desktop.stop') {
      final id = ((msg['payload'] as Map?)?['session_id']) as String?;
      if (id == null) return;
      final bridge = ref.read(remoteDesktopProvider.notifier);
      final deviceId = state.deviceId;
      if (type == 'remote_desktop.stop') {
        await bridge.stop(sessionId: id, reason: 'phone_disconnected');
      } else if (state.stopped || deviceId == null) {
        await bridge.refuse(id, state.stopped ? 'Emergency Stop is on.' : 'This PC is not signed in.');
      } else {
        await bridge.start(id, deviceId);
      }
      return;
    }
    if (type.startsWith('permission.')) return; // approval questions and their outcome: core/permissions/pending_approvals.dart
    if (type != 'task.execute') return;

    final payload = (msg['payload'] as Map?)?.cast<String, dynamic>() ?? const {};
    final commandId = payload['command_id'] as int?;
    if (commandId == null) return;

    // The server re-sends tasks that were pending when we reconnected; skip any we already took.
    if (!_handledCommands.add(commandId)) {
      debugPrint('[Agent] Command $commandId already handled, ignoring duplicate');
      return;
    }

    if (state.stopped) {
      debugPrint('[Agent] Ignoring command $commandId — emergency stop is active');
      await _reportStatus(commandId, 'cancelled', 'Emergency stop is active. Resume the agent to run commands again.');
      ref.read(desktopWsServiceProvider).send(_buildMessage(
        'task.result',
        {'command_id': commandId, 'status': 'cancelled', 'output': 'Emergency stop is active'},
        taskId: commandId.toString(),
      ));
      return;
    }

    final plan = payload['execution_plan'] as Map<String, dynamic>? ?? {};
    final psCommand = plan['powershell_command'] as String? ?? '';
    final commandText = payload['command_text'] as String? ?? psCommand;

    debugPrint('[Agent] Executing remote command $commandId: $commandText');
    if (!await _reportStatus(commandId, 'running', '')) return; // cancelled before it got here
    if (!AiControlGate.applies(plan)) return _runCommand(commandId, plan, psCommand);

    final waitedFrom = DateTime.now();
    if (!await _gate.begin(commandId, commandText)) {
      await _reportStatus(commandId, 'cancelled', 'Stopped by you.');
      return;
    }
    try {
      // it may have been cancelled while it waited for the user to hand control back
      if (DateTime.now().difference(waitedFrom) > const Duration(seconds: 1) && !await _reportStatus(commandId, 'running', '')) return;
      await _runCommand(commandId, plan, psCommand);
    } finally {
      await _gate.end(commandId);
    }
  }

  Future<void> _runCommand(int commandId, Map<String, dynamic> plan, String psCommand) async {
    await _followOpenedWindows(plan);

    // Multi-step plans (from the AI Brain's decomposition) go through the
    // Python automation agent's /plan/execute, which runs the steps in order
    // and reconciles benign per-step failures. Single-step commands keep
    // using the desktop app's own local executor below.
    final stepDetails = (plan['step_details'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    if (stepDetails.length > 1) {
      final handled = await _executeMultiStepPlan(commandId, stepDetails);
      if (handled) return;
      // Python agent unreachable — fall through and run just the first/primary
      // step locally so the command isn't silently dropped.
    }

    final agentType = plan['agent_type'] as String? ?? 'powershell';
    final target = plan['target'] as String? ?? '';

    // Email in a browser profile: the Python agent asks the NeuroDesk extension in that profile, which works in
    // the open Gmail tab. The JSON answer goes back to the server as the task's output.
    if (agentType == 'browser_mail') {
      await _runBrowserMail(commandId, plan);
      return;
    }
    // AI coding apps (Antigravity, Claude, Claude Code): the Python agent uses their own command lines. For a
    // Claude Code run it also reports progress and asks the user for permissions on the server while it works.
    if (agentType == 'dev_app') {
      await _runDevApp(commandId, plan);
      return;
    }
    // Files and folders: the Python agent's FileManagerService (it checks every path itself, and uploads files the
    // user asked to send straight to the server with this sign-in).
    if (agentType == 'file_op') {
      await _runFileOp(commandId, plan);
      return;
    }
    // Browser automation: the NeuroDesk Browser Agent extension in the chosen profile, through the Python agent.
    if (agentType == 'browser_op') {
      await _runBrowserOp(commandId, plan);
      return;
    }
    // Apps on this PC: the app list, open windows, opening an app from the list, arranging a window.
    // Terminals, software installs and Windows services: the Python agent's terminal sessions (live output goes to the
    // server as progress while a command runs).
    if (agentType == 'terminal_op') {
      await _runTerminalOp(commandId, plan);
      return;
    }
    if (agentType == 'app_op') {
      await _runAppOp(commandId, plan);
      return;
    }

    final Map<String, dynamic> commandPayload;
    switch (agentType) {
      case 'media_action':
        commandPayload = {'type': 'media_action', 'target': target, 'action': target};
        break;
      case 'file_send':
        commandPayload = {'type': 'file_send', 'path': target, 'command_id': commandId};
        break;
      case 'file_fetch':
        final drives = (plan['drives'] as List?)?.cast<String>() ?? ['C:', 'D:', 'E:', 'F:'];
        commandPayload = {
          'type': 'file_fetch',
          'target': target,
          'drives': drives,
          'command_id': commandId,
        };
        break;
      case 'open_app':
        commandPayload = psCommand.isNotEmpty
            ? {'type': 'powershell', 'command': psCommand}
            : {'type': 'open_app', 'target': target};
        break;
      case 'close_app':
        commandPayload = psCommand.isNotEmpty
            ? {'type': 'powershell', 'command': psCommand}
            : {'type': 'close_app', 'target': target};
        break;
      case 'browser_open':
        commandPayload = psCommand.isNotEmpty
            ? {'type': 'powershell', 'command': psCommand}
            : {'type': 'browser_open', 'url': target};
        break;
      default:
        if (psCommand.isNotEmpty) {
          commandPayload = {'type': 'powershell', 'command': psCommand};
        } else {
          await _reportStatus(commandId, 'failed',
              'This command cannot be performed: no implementation for agent_type="$agentType". Try a more specific command.');
          return;
        }
    }
    final commandJson = jsonEncode(commandPayload);

    String output = '';
    String status = 'completed';
    int exitCode = 0;

    String? fileId;
    String? fileName;

    try {
      final resultJson = await executeCommand(commandJson);
      if (resultJson != null) {
        final result = jsonDecode(resultJson) as Map<String, dynamic>;
        output = result['output'] as String? ?? '';
        exitCode = (result['exitCode'] as num?)?.toInt() ?? 0;
        status = (result['status'] == 'success') ? 'completed' : 'failed';
        fileId = result['file_id'] as String?;
        fileName = result['file_name'] as String?;
      } else {
        output = 'Agent not running';
        status = 'failed';
      }
    } catch (e) {
      output = 'Error: $e';
      status = 'failed';
      exitCode = -1;
    }

    await _reportStatus(commandId, status, output, exitCode: exitCode);

    // Notify via WS (include file_id if present so mobile can download)
    ref.read(desktopWsServiceProvider).send(_buildMessage(
      'task.result',
      {
        'command_id': commandId,
        'status': status,
        'output': output,
        'file_id': ?fileId,
        'file_name': ?fileName,
      },
      taskId: commandId.toString(),
    ));
  }

  /// Send a decomposed multi-step plan to the local Python automation agent's
  /// POST /plan/execute, then report the aggregated result the same way a
  /// single-step command would be reported. Returns false if the Python
  /// agent isn't reachable, so the caller can fall back gracefully.
  Future<bool> _executeMultiStepPlan(int commandId, List<Map<String, dynamic>> stepDetails) async {
    final steps = stepDetails
        .map((s) => {
              'tool': s['tool'] ?? 'general',
              'action': s['action'] ?? 'execute',
              'target': s['target'] ?? '',
              'powershell_command': s['powershell_command'] ?? '',
              'requires_confirmation': s['requires_confirmation'] ?? false,
              'category': s['category'],
              'risk_level': s['risk_level'],
            })
        .toList();

    http.Response response;
    try {
      response = await _gate.within(http
          .post(
            Uri.parse('$_pythonAgentUrl/plan/execute'),
            headers: AgentKey.headers({'Content-Type': 'application/json'}),
            body: jsonEncode({
              'steps': steps,
              'command_id': commandId,
              'device_id': state.deviceId,
              'stop_on_error': true,
              'async_exec': false,
            }),
          ), const Duration(seconds: 90));
    } catch (e) {
      debugPrint('[Agent] Python agent unreachable, falling back to local step: $e');
      return false;
    }

    if (response.statusCode != 200) {
      debugPrint('[Agent] /plan/execute returned ${response.statusCode}: ${response.body}');
      return false;
    }

    final result = jsonDecode(response.body) as Map<String, dynamic>;
    final planStatus = result['status'] as String? ?? 'failed'; // completed | partial | failed
    final status = planStatus == 'completed' ? 'completed' : 'failed';
    final stepResults = (result['steps'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    final completed = result['completed_steps'] ?? 0;
    final total = result['total_steps'] ?? stepResults.length;

    final output = StringBuffer('Plan: $completed/$total steps completed\n');
    for (final s in stepResults) {
      output.writeln('[${s['index']}] ${s['tool']}.${s['action']} (${s['target']}) — ${s['status']}');
      final out = (s['output'] ?? '').toString();
      if (out.isNotEmpty) output.writeln('    $out');
    }

    await _reportStatus(commandId, status, output.toString().trim());

    ref.read(desktopWsServiceProvider).send(_buildMessage(
      'task.result',
      {'command_id': commandId, 'status': status, 'output': output.toString().trim()},
      taskId: commandId.toString(),
    ));
    return true;
  }

  Future<void> _runBrowserMail(int commandId, Map<String, dynamic> plan) async {
    try {
      final res = await _gate.within(_postAgent('/mail/request',
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'op': plan['op'], 'install_id': plan['install_id'], 'args': plan['args'] ?? {}})),
          const Duration(seconds: 150));
      final ok = res.statusCode == 200 && (jsonDecode(res.body) as Map)['ok'] == true;
      await _reportStatus(commandId, ok ? 'completed' : 'failed', res.statusCode == 200 ? res.body : jsonEncode({'ok': false, 'error': 'Agent error ${res.statusCode}'}));
    } catch (e) {
      await _reportStatus(commandId, 'failed', jsonEncode({'ok': false, 'code': 'agent_unavailable', 'error': 'The NeuroDesk agent on this PC is not running and could not be started. Start it from Settings → Agent.', 'detail': '$e'}));
    }
  }

  Future<void> _runDevApp(int commandId, Map<String, dynamic> plan) async {
    try {
      final token = (await SharedPreferences.getInstance()).getString('access_token') ?? '';
      final res = await _gate.within(_postAgent('/dev/run',
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'op': plan['op'], 'app': plan['app'], 'folder': plan['folder'], 'name': plan['name'], 'prompt': plan['prompt'],
                'since': plan['since'], 'resume': plan['resume'], 'command_id': commandId, 'backend_url': _baseUrl, 'token': token,
              })),
          const Duration(minutes: 35));
      final ok = res.statusCode == 200 && (jsonDecode(res.body) as Map)['ok'] == true;
      await _reportStatus(commandId, ok ? 'completed' : 'failed', res.statusCode == 200 ? res.body : jsonEncode({'ok': false, 'error': 'Agent error ${res.statusCode}'}));
    } catch (e) {
      await _reportStatus(commandId, 'failed', jsonEncode({'ok': false, 'code': 'agent_unavailable', 'error': 'The NeuroDesk agent on this PC is not running and could not be started. Start it from Settings → Agent.', 'detail': '$e'}));
    }
  }

  Future<void> _runBrowserOp(int commandId, Map<String, dynamic> plan) async {
    try {
      final token = (await SharedPreferences.getInstance()).getString('access_token') ?? '';
      final res = await _gate.within(_postAgent('/browser/op',
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'op': plan['op'], 'install_id': plan['install_id'], 'args': plan['args'] ?? {}, 'command_id': commandId,
                'backend_url': _baseUrl, 'token': token})),
          const Duration(minutes: 3));
      final ok = res.statusCode == 200 && (jsonDecode(res.body) as Map)['ok'] == true;
      await _reportStatus(commandId, ok ? 'completed' : 'failed', res.statusCode == 200 ? res.body : jsonEncode({'ok': false, 'error': 'Agent error ${res.statusCode}'}));
    } catch (e) {
      await _reportStatus(commandId, 'failed', jsonEncode({'ok': false, 'code': 'agent_unavailable', 'error': 'The NeuroDesk agent on this PC is not running and could not be started. Start it from Settings → Agent.', 'detail': '$e'}));
    }
  }

  Future<void> _runTerminalOp(int commandId, Map<String, dynamic> plan) async {
    try {
      final token = (await SharedPreferences.getInstance()).getString('access_token') ?? '';
      final res = await _gate.within(_postAgent('/terminal/op',
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'op': plan['op'], 'args': plan['args'] ?? {}, 'command_id': commandId, 'backend_url': _baseUrl, 'token': token})),
          const Duration(minutes: 65));
      final ok = res.statusCode == 200 && (jsonDecode(res.body) as Map)['ok'] == true;
      await _reportStatus(commandId, ok ? 'completed' : 'failed', res.statusCode == 200 ? res.body : jsonEncode({'ok': false, 'error': 'Agent error ${res.statusCode}'}));
    } catch (e) {
      await _reportStatus(commandId, 'failed', jsonEncode({'ok': false, 'code': 'agent_unavailable', 'error': 'The NeuroDesk agent on this PC is not running and could not be started.', 'detail': '$e'}));
    }
  }

  Future<void> _runAppOp(int commandId, Map<String, dynamic> plan) async {
    try {
      final res = await _gate.within(_postAgent('/apps/op',
              headers: {'Content-Type': 'application/json'}, body: jsonEncode({'op': plan['op'], 'args': plan['args'] ?? {}})),
          const Duration(minutes: 2));
      final ok = res.statusCode == 200 && (jsonDecode(res.body) as Map)['ok'] == true;
      await _reportStatus(commandId, ok ? 'completed' : 'failed', res.statusCode == 200 ? res.body : jsonEncode({'ok': false, 'error': 'Agent error ${res.statusCode}'}));
    } catch (e) {
      await _reportStatus(commandId, 'failed', jsonEncode({'ok': false, 'code': 'agent_unavailable', 'error': 'The NeuroDesk agent on this PC is not running and could not be started.', 'detail': '$e'}));
    }
  }

  Future<void> _runFileOp(int commandId, Map<String, dynamic> plan) async {
    try {
      final token = (await SharedPreferences.getInstance()).getString('access_token') ?? '';
      final res = await _gate.within(_postAgent('/files/op',
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'op': plan['op'], 'args': plan['args'] ?? {}, 'command_id': commandId, 'backend_url': _baseUrl, 'token': token})),
          const Duration(minutes: 20));
      final ok = res.statusCode == 200 && (jsonDecode(res.body) as Map)['ok'] == true;
      await _reportStatus(commandId, ok ? 'completed' : 'failed', res.statusCode == 200 ? res.body : jsonEncode({'ok': false, 'error': 'Agent error ${res.statusCode}'}));
    } catch (e) {
      await _reportStatus(commandId, 'failed', jsonEncode({'ok': false, 'code': 'agent_unavailable', 'error': 'The NeuroDesk agent on this PC is not running and could not be started. Start it from Settings → Agent.', 'detail': '$e'}));
    }
  }

  /// Windows opens things started in the background behind the window in use, so the Python agent is told about the
  /// task first and brings whatever it opens to the front. The task runs even if the agent cannot be asked.
  Future<void> _followOpenedWindows(Map<String, dynamic> plan) async {
    try {
      await _postAgent(
        '/window/follow',
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'plan': plan}),
      ).timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('[Agent] Could not ask the agent to bring new windows to the front: $e');
    }
  }

  /// POSTs to the local agent. If it is not running (connection refused), starts it and tries once more,
  /// so File Management / browser / email tasks do not fail just because the agent was not started yet.
  Future<http.Response> _postAgent(String path, {Map<String, String>? headers, Object? body}) async {
    Future<http.Response> send() => http.post(Uri.parse('$_pythonAgentUrl$path'), headers: AgentKey.headers(headers ?? const {}), body: body);
    try {
      return await send();
    } on SocketException {
      if (!await ref.read(pythonAgentLauncherProvider).ensureRunning()) rethrow;
      return send();
    } on http.ClientException {
      if (!await ref.read(pythonAgentLauncherProvider).ensureRunning()) rethrow;
      return send();
    }
  }

  /// False when the server says the task was already stopped, so it must not run.
  Future<bool> _reportStatus(int commandId, String status, String output, {int exitCode = 0}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('access_token') ?? '';
      // The PC's own credential too, so results still reach the server if the login token has expired.
      final deviceId = state.deviceId;
      final deviceToken = deviceId == null ? null : await DeviceCredential.read(deviceId);
      final response = await http.put(
        Uri.parse('$_baseUrl/commands/$commandId/status'),
        headers: {
          'Content-Type': 'application/json',
          if (token.isNotEmpty) 'Authorization': 'Bearer $token',
          if (deviceToken != null && deviceToken.isNotEmpty) ...{'X-Device-Token': deviceToken, 'X-Device-Id': '$deviceId'},
        },
        body: jsonEncode({'status': status, 'output': output, 'exit_code': exitCode}),
      );
      return !(response.statusCode == 200 && response.body.contains('Command already'));
    } catch (e) {
      debugPrint('[Agent] Failed to report status: $e');
      return true;
    }
  }

  void stopServer() {
    _service?.stopServer();
    _service?.dispose();
    _service = null;
    state = state.copyWith(isRunning: false, port: -1, aesKey: '');
  }

  Future<String?> executeCommand(String commandJson) async {
    if (_service != null) {
      return await _service!.executeCommand(commandJson);
    }
    return null;
  }
}

final agentProvider = NotifierProvider<AgentNotifier, AgentState>(() {
  return AgentNotifier();
});
