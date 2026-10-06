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

  /// The server-side command this card tracks. Results arrive by id, so each task updates its
  /// own card instead of whichever card happens to be the newest.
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

/// Server status ("completed") -> the label shown on a task card ("Completed").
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
    case 'pending':
      return 'Pending';
    default:
      return status.isEmpty ? status : status[0].toUpperCase() + status.substring(1);
  }
}

const _terminalLabels = {'Completed', 'Failed', 'Cancelled', 'Denied'};
const _inFlightLabels = {'Sending', 'Pending', 'Queued', 'Running'};

class ChatViewModel extends Notifier<List<ChatMessage>> {
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  // Buffer: commandId → {status, output} for results that arrive before the task message is in state
  final Map<int, Map<String, String>> _pendingResults = {};

  @override
  List<ChatMessage> build() => [];

  void addMessage(ChatMessage msg) => state = [...state, msg];

  int _indexOfCommand(int commandId) => state.indexWhere((m) => m.isTask && m.commandId == commandId);

  void _removeMessage(ChatMessage m) => state = state.where((x) => !identical(x, m)).toList();

  /// One card per task: create it the first time we hear about [commandId], update it after that.
  /// Pass '' for [output] to clear the output block.
  void _upsertTask(int commandId, {required String text, required String status, String? output}) {
    final i = _indexOfCommand(commandId);
    if (i == -1) {
      addMessage(ChatMessage(
        text: text,
        isUser: false,
        timestamp: _timeStr(),
        isTask: true,
        taskStatus: status,
        taskOutput: output,
        commandId: commandId,
      ));
    } else {
      final next = [...state];
      next[i] = state[i].copyWith(text: text, taskStatus: status, taskOutput: output);
      state = next;
    }
  }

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

    final placeholder = ChatMessage(
      text: 'Sending to your PC...',
      isUser: false,
      timestamp: t,
      isTask: true,
      taskStatus: 'Sending',
    );
    addMessage(placeholder);
    _setLoading(true);

    try {
      final response = await apiClient.post(
        '/commands/send',
        body: {'command': prompt, 'device_id': deviceId},
      );

      final commandId = response.data['id'] as int?;
      final serverStatus = (response.data['status'] as String? ?? 'pending').toLowerCase();
      _removeMessage(placeholder); // by identity: a permission card may have arrived after it

      if (commandId != null && serverStatus != 'clarification_needed') {
        // A result (or permission prompt) can reach us over the WebSocket before this POST returns.
        final buffered = _pendingResults.remove(commandId);
        if (_indexOfCommand(commandId) == -1) {
          final String status;
          final String text;
          if (buffered != null) {
            status = buffered['status']!;
            text = 'Task #$commandId';
          } else if (serverStatus == 'awaiting_permission') {
            status = 'Permission Required';
            text = 'Task #$commandId is waiting for your approval...';
          } else if (serverStatus == 'denied') {
            status = 'Denied';
            text = 'Task #$commandId was blocked by your permission settings.';
          } else {
            status = 'Running';
            text = 'Sent to your PC (task #$commandId)';
          }
          _upsertTask(commandId, text: text, status: status, output: buffered?['output'] ?? '');
        }
      }
    } on DioException catch (e) {
      _removeMessage(placeholder);
      addMessage(ChatMessage(
        text: 'Failed to send: ${e.response?.data?['detail'] ?? e.message}',
        isUser: false,
        timestamp: t,
      ));
    } catch (e) {
      _removeMessage(placeholder);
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

  /// A result arrived for [commandId]: update that task's card. If the card isn't there yet
  /// (the result beat the POST response) it is buffered and applied when the card is created.
  /// Without an id (old servers) it falls back to the newest task card.
  void updateTaskStatus(int? commandId, String status, String output) {
    var i = commandId != null ? _indexOfCommand(commandId) : state.lastIndexWhere((m) => m.isTask);
    if (i == -1) {
      if (commandId != null) _pendingResults[commandId] = {'status': status, 'output': output};
      return;
    }
    final next = [...state];
    next[i] = state[i].copyWith(taskStatus: status, taskOutput: output);
    state = next;
  }

  void updateLastTaskStatus(String status, String output, {int? commandId}) => updateTaskStatus(commandId, status, output);

  /// The PC started a task that was queued / pending: show "Running" (never downgrades a finished card).
  void markRunning(int commandId) {
    final i = _indexOfCommand(commandId);
    if (i == -1) return;
    final current = state[i].taskStatus ?? '';
    if (!_inFlightLabels.contains(current) || current == 'Running') return;
    final next = [...state];
    next[i] = state[i].copyWith(taskStatus: 'Running', taskOutput: '');
    state = next;
  }

  /// After the connection to the server was lost and came back, results may have been missed.
  /// Ask the server for the real status of every task still showing as in progress.
  Future<void> resyncTasks() async {
    final active = state.where((m) => m.isTask && m.commandId != null && _inFlightLabels.contains(m.taskStatus)).toList();
    if (active.isEmpty) return;
    try {
      final res = await apiClient.get('/commands/history');
      final byId = {for (final c in (res.data as List)) (c['id'] as int): (c['status'] as String? ?? '')};
      final next = [...state];
      var changed = false;
      for (var i = 0; i < next.length; i++) {
        final m = next[i];
        final server = m.commandId == null ? null : byId[m.commandId];
        if (!m.isTask || server == null || !_inFlightLabels.contains(m.taskStatus)) continue;
        final label = taskStatusLabel(server);
        if (_terminalLabels.contains(label) || label == 'Running') {
          next[i] = m.copyWith(taskStatus: label, taskOutput: _terminalLabels.contains(label) ? '' : m.taskOutput);
          changed = true;
        }
      }
      if (changed) state = next;
    } catch (_) {}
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
  /// command the user's policy says to ask about. It lives on the task's own card.
  void showPermissionPrompt(int requestId, int commandId, String category, String riskLevel, String commandText) {
    _upsertTask(
      commandId,
      text: 'NeuroDesk wants permission for: $category ($riskLevel risk)\n"$commandText"',
      status: 'Permission Required',
      output: '__permission:${jsonEncode({'requestId': requestId, 'commandId': commandId})}',
    );
  }

  /// Send the user's decision back for a pending permission request.
  Future<void> respondToPermission(int requestId, String decision) async {
    final t = _timeStr();
    final i = state.indexWhere((m) => m.isTask && (m.taskOutput ?? '').contains('"requestId":$requestId'));
    final commandId = i == -1 ? null : state[i].commandId;
    try {
      await apiClient.post('/permissions/requests/$requestId/respond', body: {'decision': decision});
      if (commandId == null) {
        addMessage(ChatMessage(text: decision == 'deny' ? 'Permission denied.' : 'Permission granted. Executing…', isUser: false, timestamp: t));
      } else if (decision == 'deny') {
        _upsertTask(commandId, text: 'Permission denied. This task was not run.', status: 'Denied', output: '');
      } else {
        // A result may already have arrived for this card while the request was in flight.
        final buffered = _pendingResults.remove(commandId);
        _upsertTask(commandId,
            text: 'Permission granted. Running on your PC…',
            status: buffered?['status'] ?? 'Running',
            output: buffered?['output'] ?? '');
      }
    } catch (e) {
      addMessage(ChatMessage(text: 'Failed to send decision: $e', isUser: false, timestamp: t));
    }
  }

  /// Show a confirm-required prompt for destructive commands.
  void showConfirmPrompt(int commandId, String commandText) {
    _upsertTask(
      commandId,
      text: '⚠️ Destructive command requires confirmation:\n"$commandText"\nTap Confirm to proceed.',
      status: 'Confirm Required',
      output: '__confirm_id:$commandId',
    );
  }

  /// Confirm a previously pending destructive command.
  Future<void> confirmCommand(int commandId) async {
    try {
      await apiClient.post('/commands/$commandId/confirm', body: {});
      _upsertTask(commandId, text: 'Confirmed. Running on your PC…', status: 'Running', output: '');
    } catch (e) {
      addMessage(ChatMessage(text: 'Failed to confirm: $e', isUser: false, timestamp: _timeStr()));
    }
  }

  /// Cancel a pending destructive command.
  Future<void> cancelCommand(int commandId) async {
    try {
      await apiClient.post('/commands/$commandId/cancel', body: {});
      _upsertTask(commandId, text: 'Command cancelled.', status: 'Cancelled', output: '');
    } catch (e) {
      addMessage(ChatMessage(text: 'Failed to cancel: $e', isUser: false, timestamp: _timeStr()));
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
