import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/network_config.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

class ChatMessage {
  final String text;
  final bool isUser;
  final String timestamp;
  final bool isTask;
  final String? taskStatus;
  final String? taskOutput;

  ChatMessage({
    required this.text,
    required this.isUser,
    required this.timestamp,
    this.isTask = false,
    this.taskStatus,
    this.taskOutput,
  });

  ChatMessage copyWith({String? taskStatus, String? taskOutput}) => ChatMessage(
        text: text,
        isUser: isUser,
        timestamp: timestamp,
        isTask: isTask,
        taskStatus: taskStatus ?? this.taskStatus,
        taskOutput: taskOutput ?? this.taskOutput,
      );
}

class ChatViewModel extends Notifier<List<ChatMessage>> {
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  // Buffer: commandId → {status, output} for results that arrive before the task message is in state
  final Map<int, Map<String, String>> _pendingResults = {};

  @override
  List<ChatMessage> build() => [];

  void addMessage(ChatMessage msg) => state = [...state, msg];

  void _setLoading(bool value) {
    _isLoading = value;
    state = [...state];
  }

  String _timeStr() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  /// Plain chat with Groq LLM (no execution).
  Future<void> sendCommand(String prompt) async {
    final t = _timeStr();
    addMessage(ChatMessage(text: prompt, isUser: true, timestamp: t));
    addMessage(ChatMessage(text: 'Communicating with NeuroDesk AI...', isUser: false, timestamp: t));
    _setLoading(true);

    try {
      final response = await apiClient.post(
        '/chat/groq',
        body: {'input': prompt, 'model': 'llama-3.1-8b-instant'},
      );
      state = state.sublist(0, state.length - 1);
      final outputText = (response.data['output_text'] as String?) ?? response.data.toString();
      addMessage(ChatMessage(text: outputText, isUser: false, timestamp: t));
    } on DioException catch (e) {
      state = state.sublist(0, state.length - 1);
      addMessage(ChatMessage(
        text: 'Error: ${e.response?.data?['detail'] ?? e.message}',
        isUser: false,
        timestamp: t,
      ));
    } catch (e) {
      state = state.sublist(0, state.length - 1);
      addMessage(ChatMessage(text: 'Error: $e', isUser: false, timestamp: t));
    } finally {
      _setLoading(false);
    }
  }

  /// Send automation command to the paired desktop via backend WebSocket pipeline.
  Future<void> sendToDesktop(String prompt) async {
    final t = _timeStr();
    addMessage(ChatMessage(text: prompt, isUser: true, timestamp: t));

    // Get the device id that was saved during pairing
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('paired_device_id');

    if (deviceId == null) {
      addMessage(ChatMessage(
        text: '⚠️ No desktop paired. Go to Dashboard → pair your desktop first.',
        isUser: false,
        timestamp: t,
      ));
      return;
    }

    addMessage(ChatMessage(
      text: 'Sending to desktop agent...',
      isUser: false,
      timestamp: t,
      isTask: true,
      taskStatus: 'Sending',
    ));
    _setLoading(true);

    try {
      final response = await apiClient.post(
        '/commands/send',
        body: {'command': prompt, 'device_id': deviceId},
      );

      final commandId = response.data['id'] as int?;
      state = state.sublist(0, state.length - 1);

      // Check if a result already arrived before the POST returned (race condition)
      final buffered = commandId != null ? _pendingResults.remove(commandId) : null;
      addMessage(ChatMessage(
        text: 'Command dispatched to desktop (ID: $commandId). Waiting for execution...',
        isUser: false,
        timestamp: t,
        isTask: true,
        taskStatus: buffered?['status'] ?? 'Running',
        taskOutput: buffered?['output'] ?? 'Executing on desktop agent via backend WebSocket',
      ));
    } on DioException catch (e) {
      state = state.sublist(0, state.length - 1);
      addMessage(ChatMessage(
        text: 'Failed to send: ${e.response?.data?['detail'] ?? e.message}',
        isUser: false,
        timestamp: t,
      ));
    } catch (e) {
      state = state.sublist(0, state.length - 1);
      addMessage(ChatMessage(text: 'Error: $e', isUser: false, timestamp: t));
    } finally {
      _setLoading(false);
    }
  }

  /// Show script without sending (for preview mode).
  Future<void> generateAutomation(String prompt) async {
    final t = _timeStr();
    addMessage(ChatMessage(text: prompt, isUser: true, timestamp: t));
    addMessage(ChatMessage(text: 'Generating automation script...', isUser: false, timestamp: t));
    _setLoading(true);

    try {
      final response = await apiClient.post('/chat/generate-automation', body: {'prompt': prompt});
      state = state.sublist(0, state.length - 1);
      final commandType = response.data['type'] ?? 'powershell';
      final commandScript = response.data['command'] ?? '';
      addMessage(ChatMessage(
        text: 'Script generated. Tap "Send to Desktop" to execute.',
        isUser: false,
        timestamp: t,
        isTask: true,
        taskStatus: 'Preview',
        taskOutput: 'Type: $commandType\n\nScript:\n$commandScript',
      ));
    } on DioException catch (e) {
      state = state.sublist(0, state.length - 1);
      addMessage(ChatMessage(
        text: 'Error: ${e.response?.data?['detail'] ?? e.message}',
        isUser: false,
        timestamp: t,
      ));
    } catch (e) {
      state = state.sublist(0, state.length - 1);
      addMessage(ChatMessage(text: 'Error: $e', isUser: false, timestamp: t));
    } finally {
      _setLoading(false);
    }
  }

  /// Update the last task message status (called when WS delivers result).
  /// [commandId] is used to buffer the result if the task message isn't in state yet
  /// (race: WS fires before POST /commands/send returns).
  void updateLastTaskStatus(String status, String output, {int? commandId}) {
    for (int i = state.length - 1; i >= 0; i--) {
      if (state[i].isTask) {
        final newState = [...state];
        newState[i] = state[i].copyWith(taskStatus: status, taskOutput: output);
        state = newState;
        return;
      }
    }
    // No task message yet — buffer so sendToDesktop can apply it when the message is added
    if (commandId != null) {
      _pendingResults[commandId] = {'status': status, 'output': output};
    }
  }

  /// Show clarification options when the AI Brain wasn't confident it understood the command.
  void showClarificationPrompt(int commandId, String intent, List<String> options) {
    final t = _timeStr();
    addMessage(ChatMessage(
      text: 'I need a little clarification. What did you mean?',
      isUser: false,
      timestamp: t,
      isTask: true,
      taskStatus: 'Clarify',
      taskOutput: '__clarify:${jsonEncode({'commandId': commandId, 'options': options})}',
    ));
  }

  /// User tapped one of the clarification options — resend it as the real command.
  Future<void> selectClarificationOption(int commandId, String option) async {
    for (int i = state.length - 1; i >= 0; i--) {
      if (state[i].isTask && (state[i].taskOutput ?? '').startsWith('__clarify:')) {
        final newState = [...state];
        newState[i] = state[i].copyWith(taskStatus: 'Resolved', taskOutput: 'Selected: $option');
        state = newState;
        break;
      }
    }
    await sendToDesktop(option);
  }

  /// Show a permission prompt (Allow Once / Always Allow / Deny) for a
  /// command the user's policy says to ask about.
  void showPermissionPrompt(int requestId, int commandId, String category, String riskLevel, String commandText) {
    final t = _timeStr();
    addMessage(ChatMessage(
      text: 'NeuroDesk wants permission for: $category ($riskLevel risk)\n"$commandText"',
      isUser: false,
      timestamp: t,
      isTask: true,
      taskStatus: 'Permission Required',
      taskOutput: '__permission:${jsonEncode({'requestId': requestId, 'commandId': commandId})}',
    ));
  }

  /// Send the user's decision back for a pending permission request.
  Future<void> respondToPermission(int requestId, String decision) async {
    final t = _timeStr();
    for (int i = state.length - 1; i >= 0; i--) {
      if (state[i].isTask && (state[i].taskOutput ?? '').contains('"requestId":$requestId')) {
        final newState = [...state];
        newState[i] = state[i].copyWith(taskStatus: 'Resolved', taskOutput: 'Decision: $decision');
        state = newState;
        break;
      }
    }
    try {
      await apiClient.post('/permissions/requests/$requestId/respond', body: {'decision': decision});
      if (decision != 'deny') {
        addMessage(ChatMessage(text: 'Permission granted. Executing…', isUser: false, timestamp: t, isTask: true, taskStatus: 'Running'));
      } else {
        addMessage(ChatMessage(text: 'Permission denied.', isUser: false, timestamp: t));
      }
    } catch (e) {
      addMessage(ChatMessage(text: 'Failed to send decision: $e', isUser: false, timestamp: t));
    }
  }

  /// Show a confirm-required prompt for destructive commands.
  void showConfirmPrompt(int commandId, String commandText) {
    final t = _timeStr();
    addMessage(ChatMessage(
      text: '⚠️ Destructive command requires confirmation:\n"$commandText"\nTap Confirm to proceed.',
      isUser: false,
      timestamp: t,
      isTask: true,
      taskStatus: 'Confirm Required',
      taskOutput: '__confirm_id:$commandId',
    ));
  }

  /// Confirm a previously pending destructive command.
  Future<void> confirmCommand(int commandId) async {
    final t = _timeStr();
    try {
      await apiClient.post('/commands/$commandId/confirm', body: {});
      addMessage(ChatMessage(text: 'Command confirmed. Executing on desktop…', isUser: false, timestamp: t, isTask: true, taskStatus: 'Running'));
    } catch (e) {
      addMessage(ChatMessage(text: 'Failed to confirm: $e', isUser: false, timestamp: t));
    }
  }

  /// Cancel a pending destructive command.
  Future<void> cancelCommand(int commandId) async {
    final t = _timeStr();
    try {
      await apiClient.post('/commands/$commandId/cancel', body: {});
      addMessage(ChatMessage(text: 'Command cancelled.', isUser: false, timestamp: t));
    } catch (e) {
      addMessage(ChatMessage(text: 'Failed to cancel: $e', isUser: false, timestamp: t));
    }
  }

  /// Download a file from the backend and save to app documents directory.
  Future<void> downloadFile(String fileId, String fileName) async {
    final t = _timeStr();
    addMessage(ChatMessage(text: 'Downloading $fileName…', isUser: false, timestamp: t));
    try {
      final prefs = await SharedPreferences.getInstance();
      final serverUrl = await getServerUrl();
      final token = prefs.getString('access_token') ?? '';

      final dio = Dio();
      final response = await dio.get<List<int>>(
        '$serverUrl/files/$fileId',
        options: Options(
          responseType: ResponseType.bytes,
          headers: {if (token.isNotEmpty) 'Authorization': 'Bearer $token'},
        ),
      );

      if (response.statusCode == 200 && response.data != null) {
        Directory dir;
        if (!kIsWeb) {
          try {
            dir = (await getExternalStorageDirectory()) ?? await getApplicationDocumentsDirectory();
          } catch (_) {
            dir = await getApplicationDocumentsDirectory();
          }
          final file = File('${dir.path}/$fileName');
          await file.writeAsBytes(response.data!);
          addMessage(ChatMessage(
            text: 'Saved: ${file.path}',
            isUser: false,
            timestamp: t,
          ));
        }
      } else {
        addMessage(ChatMessage(text: 'Download failed (${response.statusCode})', isUser: false, timestamp: t));
      }
    } on DioException catch (e) {
      addMessage(ChatMessage(text: 'Download error: ${e.message}', isUser: false, timestamp: t));
    } catch (e) {
      addMessage(ChatMessage(text: 'Download error: $e', isUser: false, timestamp: t));
    }
  }
}

final chatViewModelProvider = NotifierProvider<ChatViewModel, List<ChatMessage>>(
  ChatViewModel.new,
);
