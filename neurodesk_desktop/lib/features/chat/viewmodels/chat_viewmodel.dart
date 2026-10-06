import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/api_client.dart';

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

  @override
  List<ChatMessage> build() => [];

  void addMessage(ChatMessage msg) {
    state = [...state, msg];
  }

  void _setLoading(bool value) {
    _isLoading = value;
    state = [...state];
  }

  String _timeStr() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  /// Send command through backend pipeline:
  /// desktop chat → POST /commands/send → backend generates plan
  /// → WS new_command → desktop agent executes
  /// → PUT /commands/{id}/status → backend broadcasts command_result via WS
  /// → desktop chat screen picks up WS event → updates task status
  Future<void> sendCommand(String prompt) async {
    final t = _timeStr();
    addMessage(ChatMessage(text: prompt, isUser: true, timestamp: t));
    _setLoading(true);

    try {
      final prefs = await SharedPreferences.getInstance();
      final deviceId = prefs.getInt('device_id');

      if (deviceId == null) {
        addMessage(ChatMessage(
          text: 'Desktop agent not registered. Open the Connection screen first.',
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
        taskStatus: 'Running',
        taskOutput: 'Executing on desktop agent...',
      ));

      final response = await apiClient.post(
        '/commands/send',
        body: {'command': prompt, 'device_id': deviceId},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final commandId = data['id'] as int?;
        state = state.sublist(0, state.length - 1);
        addMessage(ChatMessage(
          text: 'Task dispatched (ID: $commandId). Waiting for result...',
          isUser: false,
          timestamp: t,
          isTask: true,
          taskStatus: 'Running',
          taskOutput: 'Executing on desktop agent via WebSocket pipeline...',
        ));
      } else {
        state = state.sublist(0, state.length - 1);
        addMessage(ChatMessage(
          text: 'Failed to dispatch: ${response.statusCode} — ${response.body}',
          isUser: false,
          timestamp: t,
        ));
      }
    } catch (e) {
      if (state.isNotEmpty && state.last.isTask) {
        state = state.sublist(0, state.length - 1);
      }
      addMessage(ChatMessage(text: 'Error: $e', isUser: false, timestamp: t));
    } finally {
      _setLoading(false);
    }
  }

  /// Called by the chat screen when the WS delivers a command_result event.
  void updateLastTaskStatus(String status, String output) {
    for (int i = state.length - 1; i >= 0; i--) {
      if (state[i].isTask) {
        final newState = [...state];
        newState[i] = state[i].copyWith(taskStatus: status, taskOutput: output);
        state = newState;
        return;
      }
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

  /// User clicked one of the clarification options — resend it as the real command.
  Future<void> selectClarificationOption(int commandId, String option) async {
    for (int i = state.length - 1; i >= 0; i--) {
      if (state[i].isTask && (state[i].taskOutput ?? '').startsWith('__clarify:')) {
        final newState = [...state];
        newState[i] = state[i].copyWith(taskStatus: 'Resolved', taskOutput: 'Selected: $option');
        state = newState;
        break;
      }
    }
    await sendCommand(option);
  }
}

final chatViewModelProvider = NotifierProvider<ChatViewModel, List<ChatMessage>>(() {
  return ChatViewModel();
});
