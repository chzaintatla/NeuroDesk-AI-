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

  /// The server-side command this card tracks, so a result updates its own card.
  final int? commandId;

  ChatMessage({
    required this.text,
    required this.isUser,
    required this.timestamp,
    this.isTask = false,
    this.taskStatus,
    this.taskOutput,
    this.commandId,
  });

  ChatMessage copyWith({String? text, String? taskStatus, String? taskOutput}) => ChatMessage(
        text: text ?? this.text,
        isUser: isUser,
        timestamp: timestamp,
        isTask: isTask,
        taskStatus: taskStatus ?? this.taskStatus,
        taskOutput: taskOutput ?? this.taskOutput,
        commandId: commandId,
      );
}

String taskStatusLabel(String status) {
  switch (status.toLowerCase()) {
    case 'completed':
      return 'Completed';
    case 'failed':
      return 'Failed';
    case 'cancelled':
      return 'Cancelled';
    case 'denied':
      return 'Denied';
    case 'running':
      return 'Running';
    case 'queued':
      return 'Queued';
    default:
      return status.isEmpty ? status : status[0].toUpperCase() + status.substring(1);
  }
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

    final placeholder = ChatMessage(
      text: 'Sending to your PC...',
      isUser: false,
      timestamp: t,
      isTask: true,
      taskStatus: 'Running',
      taskOutput: 'Sending...',
    );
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

      addMessage(placeholder);

      final response = await apiClient.post(
        '/commands/send',
        body: {'command': prompt, 'device_id': deviceId, 'source': 'desktop'},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final commandId = data['id'] as int?;
        final serverStatus = (data['status'] as String? ?? 'pending').toLowerCase();
        _remove(placeholder); // by identity, not position
        if (commandId != null && serverStatus != 'clarification_needed' && _indexOfCommand(commandId) == -1) {
          final buffered = _pendingResults.remove(commandId);
          addMessage(ChatMessage(
            text: serverStatus == 'awaiting_permission'
                ? 'Task #$commandId is waiting for your approval...'
                : 'Sent to your PC (task #$commandId)',
            isUser: false,
            timestamp: t,
            isTask: true,
            taskStatus: buffered?['status'] ?? (serverStatus == 'awaiting_permission' ? 'Permission Required' : serverStatus == 'denied' ? 'Denied' : 'Running'),
            taskOutput: buffered?['output'] ?? '',
            commandId: commandId,
          ));
        }
      } else {
        _remove(placeholder);
        addMessage(ChatMessage(
          text: 'Failed to dispatch: ${response.statusCode} — ${response.body}',
          isUser: false,
          timestamp: t,
        ));
      }
    } catch (e) {
      _remove(placeholder);
      addMessage(ChatMessage(text: 'Error: $e', isUser: false, timestamp: t));
    } finally {
      _setLoading(false);
    }
  }

  final Map<int, Map<String, String>> _pendingResults = {};

  int _indexOfCommand(int commandId) => state.indexWhere((m) => m.isTask && m.commandId == commandId);

  void _remove(ChatMessage m) => state = state.where((x) => !identical(x, m)).toList();

  /// A result arrived for [commandId]: update that task's card (buffered if its card isn't there yet).
  void updateTaskStatus(int? commandId, String status, String output) {
    final i = commandId != null ? _indexOfCommand(commandId) : state.lastIndexWhere((m) => m.isTask);
    if (i == -1) {
      if (commandId != null) _pendingResults[commandId] = {'status': status, 'output': output};
      return;
    }
    final next = [...state];
    next[i] = state[i].copyWith(taskStatus: status, taskOutput: output);
    state = next;
  }

  /// Kept for older callers; prefer [updateTaskStatus].
  void updateLastTaskStatus(String status, String output) => updateTaskStatus(null, status, output);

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
