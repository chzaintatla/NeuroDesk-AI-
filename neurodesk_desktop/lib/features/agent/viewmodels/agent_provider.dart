import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../services/agent_server_service.dart';
import '../../../core/network/websocket_service.dart';

class AgentState {
  final bool isRunning;
  final int port;
  final String aesKey;
  final String ipAddress;
  final int? deviceId;

  AgentState({
    required this.isRunning,
    required this.port,
    required this.aesKey,
    required this.ipAddress,
    this.deviceId,
  });

  AgentState copyWith({
    bool? isRunning,
    int? port,
    String? aesKey,
    String? ipAddress,
    int? deviceId,
  }) {
    return AgentState(
      isRunning: isRunning ?? this.isRunning,
      port: port ?? this.port,
      aesKey: aesKey ?? this.aesKey,
      ipAddress: ipAddress ?? this.ipAddress,
      deviceId: deviceId ?? this.deviceId,
    );
  }
}

class AgentNotifier extends Notifier<AgentState> {
  AgentServerService? _service;
  StreamSubscription<Map<String, dynamic>>? _wsSub;
  static const String _baseUrl = 'http://127.0.0.1:8001';

  @override
  AgentState build() {
    ref.onDispose(() {
      stopServer();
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

  Future<void> _handleBackendMessage(Map<String, dynamic> msg) async {
    final event = msg['event'] as String? ?? '';
    if (event != 'new_command') return;

    final commandId = msg['command_id'] as int?;
    if (commandId == null) return;

    final plan = msg['execution_plan'] as Map<String, dynamic>? ?? {};
    final psCommand = plan['powershell_command'] as String? ?? '';
    final commandText = msg['command_text'] as String? ?? psCommand;

    debugPrint('[Agent] Executing remote command $commandId: $commandText');
    await _reportStatus(commandId, 'running', '');

    final agentType = plan['agent_type'] as String? ?? 'powershell';
    final target = plan['target'] as String? ?? '';

    final Map<String, dynamic> commandPayload;
    switch (agentType) {
      case 'media_action':
        commandPayload = {'type': 'media_action', 'target': target, 'action': target};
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
    ref.read(desktopWsServiceProvider).send({
      'event': 'command_result',
      'command_id': commandId,
      'status': status,
      'output': output,
      if (fileId != null) 'file_id': fileId,
      if (fileName != null) 'file_name': fileName,
    });
  }

  Future<void> _reportStatus(int commandId, String status, String output, {int exitCode = 0}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('access_token') ?? '';
      await http.put(
        Uri.parse('$_baseUrl/commands/$commandId/status'),
        headers: {
          'Content-Type': 'application/json',
          if (token.isNotEmpty) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'status': status, 'output': output, 'exit_code': exitCode}),
      );
    } catch (e) {
      debugPrint('[Agent] Failed to report status: $e');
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
