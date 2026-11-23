import 'dart:convert';
import '../../../core/permissions/pending_approvals.dart';
import 'dart:io';
import 'dart:math';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/api_client.dart';
import '../chat_return.dart';
import '../conversations.dart';
import '../../../core/network/network_config.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

/// The "now playing" card of a media result (play, pause, seek, speed, full screen ...): the state and its buttons travel in the
/// saved message's meta, and are shown instead of the plain text. Null for any other message.
String? mediaTaskOutput(Map<String, dynamic> message) {
  final meta = (message['meta'] as Map?) ?? const {};
  // search results with pictures (YouTube, shops...): cards the user taps to open or play one
  if (meta['kind'] == 'browser_results' && meta['items'] is List && (meta['items'] as List).isNotEmpty) {
    final items = (meta['items'] as List).take(12).map((e) {
      final m = Map<String, dynamic>.from(e as Map);
      return {for (final k in ['n', 'title', 'channel', 'duration', 'thumbnail', 'image', 'domain', 'price', 'url']) k: m[k]};
    }).toList();
    return '__results:${jsonEncode({'engine': meta['engine'], 'query': meta['query'], 'items': items})}\n${(message['content'] as String?) ?? ''}';
  }
  if (meta['kind'] != 'browser_media' || meta['state'] is! Map) return null;
  return '__media:${jsonEncode({'state': meta['state'], 'actions': meta['actions'] ?? const []})}\n${(message['content'] as String?) ?? ''}';
}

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

  /// What the user asked for (shown on the progress and result screens).
  final String? command;

  ChatMessage({
    required this.text,
    required this.isUser,
    required this.timestamp,
    this.isTask = false,
    this.taskStatus,
    this.taskOutput,
    this.commandId,
    this.command,
  });

  ChatMessage copyWith({String? text, String? taskStatus, String? taskOutput}) => ChatMessage(
        text: text ?? this.text,
        isUser: isUser,
        timestamp: timestamp,
        isTask: isTask,
        taskStatus: taskStatus ?? this.taskStatus,
        taskOutput: taskOutput ?? this.taskOutput,
        commandId: commandId,
        command: command,
      );
}

/// Server status ("completed") -> the label shown on a task card ("Completed").
String taskStatusLabel(String status) {
  switch (status.toLowerCase()) {
    case 'interrupted':
      return 'Interrupted';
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
    case 'waiting_for_device':
      return 'Waiting for PC';
    case 'pending':
      return 'Pending';
    case 'awaiting_permission':
      return 'Permission Required';
    case 'clarification_needed':
      return 'Clarify';
    default:
      return status.isEmpty ? status : status[0].toUpperCase() + status.substring(1);
  }
}

const _terminalLabels = {'Completed', 'Failed', 'Cancelled', 'Denied'};
const _inFlightLabels = {'Sending', 'Pending', 'Queued', 'Waiting for PC', 'Running'};

class ChatViewModel extends Notifier<List<ChatMessage>> {
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  // Buffer: commandId → {status, output} for results that arrive before the task message is in state
  final Map<int, Map<String, String>> _pendingResults = {};

  @override
  List<ChatMessage> build() => [];

  void addMessage(ChatMessage msg) => state = [...state, msg];

  // ---------------------------------------------------------------- saved conversations
  int? _oldestId; // id of the oldest server message loaded, for "load older"
  bool _hasMoreOlder = false;
  bool _loadingOlder = false;
  bool _loadingConversation = false;
  bool get hasMoreOlder => _hasMoreOlder;
  bool get loadingOlder => _loadingOlder;
  bool get loadingConversation => _loadingConversation;

  /// Forgets everything on screen (a new chat, or leaving a deleted one).
  void resetLocal() {
    _flows.clear();
    _pendingResults.clear();
    _lastProfileList.clear();
    _oldestId = null;
    _hasMoreOlder = false;
    _loadingOlder = false;
    _loadingConversation = false;
    state = [];
  }

  void clearConversation() => resetLocal();

  /// A task the server added to the open chat by itself (for example sending a screenshot once it is taken):
  /// show its card so its result has somewhere to go.
  void addServerTask(Map<String, dynamic> message) {
    final id = message['command_id'];
    if (id is! int || _indexOfCommand(id) != -1) return;
    final meta = (message['meta'] as Map?) ?? const {};
    final command = (meta['command'] as String?) ?? ((message['content'] as String?) ?? '').replaceFirst('On it: ', '');
    _registerCard(id, ((message['command_status'] as String?) ?? 'pending').toLowerCase(), prompt: command);
  }

  String _clock(String? iso) {
    final d = DateTime.tryParse(iso == null ? '' : (iso.endsWith('Z') ? iso : '${iso}Z'))?.toLocal();
    if (d == null) return '';
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  /// Turns saved messages into what the chat shows. A task's outcome is a separate saved message; it is merged
  /// into the task's card instead of appearing twice.
  List<ChatMessage> _fromServer(List<Map<String, dynamic>> msgs) {
    final results = <int, String>{};
    final files = <int, String>{}; // a screenshot or file the task produced, kept with its result
    for (final m in msgs) {
      if (m['message_type'] == 'result' && m['command_id'] is int) {
        results[m['command_id'] as int] = mediaTaskOutput(m) ?? (m['content'] as String?) ?? '';
        final meta = (m['meta'] as Map?) ?? const {};
        if (meta['file_id'] is String) files[m['command_id'] as int] = '__file_id:${meta['file_id']}\n__file_name:${meta['file_name'] ?? 'file'}';
      }
    }
    final out = <ChatMessage>[];
    for (final m in msgs) {
      final type = m['message_type'] as String? ?? 'text';
      final content = (m['content'] as String?) ?? '';
      final when = _clock(m['created_at'] as String?);
      if (m['role'] == 'user') {
        out.add(ChatMessage(text: content, isUser: true, timestamp: when));
      } else if (type == 'result') {
        continue;
      } else if (type == 'task' && m['command_id'] is int) {
        final id = m['command_id'] as int;
        final meta = (m['meta'] as Map?) ?? const {};
        final command = (meta['command'] as String?) ?? content.replaceFirst('On it: ', '');
        final label = taskStatusLabel((m['command_status'] as String?) ?? 'pending');
        final result = results[id] ?? '';
        final showOutput = (label == 'Completed' && result.isNotEmpty && result != 'Done.') || label == 'Failed';
        out.add(ChatMessage(
          text: 'On it! $command',
          isUser: false,
          timestamp: when,
          isTask: true,
          taskStatus: label,
          taskOutput: [if (showOutput) result, if (files[id] != null) files[id]!].join('\n'),
          commandId: id,
          command: command,
        ));
      } else if (((m['meta'] as Map?)?['options'] as List?)?.isNotEmpty == true && m['command_status'] == 'clarification_needed' && m['command_id'] is int) {
        // a question still waiting for an answer (e.g. "Which email account?"): its buttons, as when it was asked
        final options = ((m['meta'] as Map)['options'] as List).map((e) => e.toString()).toList();
        out.add(ChatMessage(
          text: content,
          isUser: false,
          timestamp: when,
          isTask: true,
          taskStatus: 'Clarify',
          taskOutput: '__clarify:${jsonEncode({'commandId': m['command_id'], 'options': options, 'intent': 'saved'})}',
        ));
      } else if (identical(m, msgs.last) && ((m['meta'] as Map?)?['kind'] == 'form_question')) {
        // a form field waiting for an answer: its options as buttons (several can be ticked for a checkbox group)
        final meta = Map<String, dynamic>.from(m['meta'] as Map);
        out.add(ChatMessage(
          text: content,
          isUser: false,
          timestamp: when,
          isTask: true,
          taskStatus: 'Clarify',
          taskOutput: '__formq:${jsonEncode({'options': ((meta['options'] as List?) ?? const []).map((e) => e.toString()).toList(), 'multi': meta['multi'] == true})}',
        ));
      } else {
        out.add(ChatMessage(text: content, isUser: false, timestamp: when));
      }
    }
    return out;
  }

  /// Opens a saved conversation: the newest messages first; older ones load as the user scrolls up.
  /// Returns false if it could not be opened.
  Future<bool> loadConversation(int id) async {
    resetLocal();
    _loadingConversation = true;
    state = [...state];
    try {
      final title = await apiClient.get('/conversations/$id');
      ref.read(conversationControllerProvider.notifier).onServerTitle(id, (title.data['title'] as String?) ?? 'NeuroDesk Ai');
      final res = await apiClient.get('/conversations/$id/messages?limit=50');
      final msgs = [for (final m in (res.data['messages'] as List)) Map<String, dynamic>.from(m as Map)];
      _hasMoreOlder = res.data['has_more'] == true;
      _oldestId = msgs.isEmpty ? null : msgs.map((m) => (m['id'] as num).toInt()).reduce((a, b) => a < b ? a : b);
      state = _fromServer(msgs);
      _loadingConversation = false;
      await _attachPendingApprovals();
      resyncTasks();
      return true;
    } catch (_) {
      _loadingConversation = false;
      state = [...state];
      return false;
    }
  }

  /// Older messages, added above the current ones.
  Future<void> loadOlder() async {
    final id = ref.read(conversationControllerProvider).activeId;
    if (_loadingOlder || !_hasMoreOlder || id == null || _oldestId == null) return;
    _loadingOlder = true;
    state = [...state];
    try {
      final res = await apiClient.get('/conversations/$id/messages?limit=50&before=$_oldestId');
      final msgs = [for (final m in (res.data['messages'] as List)) Map<String, dynamic>.from(m as Map)];
      _hasMoreOlder = res.data['has_more'] == true;
      if (msgs.isNotEmpty) _oldestId = msgs.map((m) => (m['id'] as num).toInt()).reduce((a, b) => a < b ? a : b);
      _loadingOlder = false;
      state = [..._fromServer(msgs), ...state];
    } catch (_) {
      _loadingOlder = false;
      state = [...state];
    }
  }

  /// A task that was waiting for approval when the chat was saved gets its Allow / Deny buttons back.
  Future<void> _attachPendingApprovals() async {
    if (!state.any((m) => m.isTask && m.taskStatus == 'Permission Required')) return;
    try {
      final r = await apiClient.get('/permissions/pending'); // from the database, only what is still open
      final byCommand = {for (final x in (r.data as List)) (x['task_id'] as int): x['request_id'] as int};
      final next = [...state];
      for (var i = 0; i < next.length; i++) {
        final m = next[i];
        final req = m.commandId == null ? null : byCommand[m.commandId];
        if (m.isTask && m.taskStatus == 'Permission Required' && req != null) {
          next[i] = m.copyWith(taskOutput: '__permission:${jsonEncode({'requestId': req, 'commandId': m.commandId})}');
        }
      }
      state = next;
    } catch (_) {}
  }

  int _indexOfCommand(int commandId) => state.indexWhere((m) => m.isTask && m.commandId == commandId);

  /// Hides one message from this screen (long-press → Delete).
  void removeMessage(ChatMessage m) => _removeMessage(m);

  void _removeMessage(ChatMessage m) => state = state.where((x) => !identical(x, m)).toList();

  /// One card per task: create it the first time we hear about [commandId], update it after that.
  /// Pass '' for [output] to clear the output block.
  void _upsertTask(int commandId, {required String text, required String status, String? output, String? command}) {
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
        command: command,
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

  /// "Chat only" mode: a conversation with the assistant, nothing runs on the PC. Saved in the open chat
  /// like any other message.
  Future<void> sendCommand(String prompt) async {
    final t = _timeStr();
    addMessage(ChatMessage(text: prompt, isUser: true, timestamp: t));
    addMessage(ChatMessage(text: 'Thinking...', isUser: false, timestamp: t));
    _setLoading(true);

    try {
      int? conversationId;
      try {
        conversationId = await ref.read(conversationControllerProvider.notifier).ensureActive();
      } catch (_) {/* not saved this time; the answer still comes */}
      final response = await apiClient.post(
        '/chat/groq',
        body: {'input': prompt, 'conversation_id': ?conversationId},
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
  /// True while the chat is waiting for the user to answer something (a question card, a list to pick from).
  bool _questionPending = false;

  /// The user answered what a tool screen's request asked: back to that screen, unless the chat has asked something more.
  void _backToScreen() => ref.read(chatReturnProvider.notifier).goBack();

  Future<void> sendToDesktop(String prompt) async {
    _questionPending = false;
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
      // Every message belongs to a saved conversation (made on the first one).
      int? conversationId;
      try {
        conversationId = await ref.read(conversationControllerProvider.notifier).ensureActive();
      } catch (_) {/* no history this time; the task still runs */}

      // Requests that need a choice ("find zain cv.pdf", "open chrome") are handled as guided flows.
      Map<String, dynamic>? flow;
      try {
        final r = await apiClient.post('/flows/interpret', body: {'text': prompt});
        if (r.data is Map && r.data['flow'] != null) flow = Map<String, dynamic>.from(r.data as Map);
      } catch (_) {/* not available: fall back to the normal planner */}

      if (flow != null) {
        final run = flow['run'] as Map;
        final commandId = await _runAction(deviceId, run['action'] as String, Map<String, dynamic>.from(run['params'] as Map),
            flow: {'step': 'list', 'flow': flow['flow'], 'browser': flow['browser'], 'url': flow['url'], 'query': flow['query'], 'folder': flow['folder']},
            placeholder: placeholder,
            prompt: prompt);
        if (commandId != null) {
          final i = _indexOfCommand(commandId);
          if (i != -1 && state[i].taskStatus == 'Running') {
            _upsertTask(commandId, text: flow['title'] as String? ?? 'Working on it...', status: 'Running', output: '');
          }
        }
        _questionPending = true; // a guided flow ends in a list the user picks from
        return;
      }

      // the same id on a retry: if the first try did reach the server, it is recognised and not run twice
      final body = {'command': prompt, 'device_id': deviceId, 'source': 'mobile', 'conversation_id': ?conversationId, 'client_message_id': newClientMessageId(),
          'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes};
      Response response;
      try {
        response = await apiClient.post('/commands/send', body: body);
      } on DioException catch (e) {
        final network = e.type == DioExceptionType.connectionError || e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.sendTimeout || e.type == DioExceptionType.connectionTimeout;
        if (!network) rethrow;
        response = await apiClient.post('/commands/send', body: body);
      }

      final commandId = response.data['id'] as int?;
      final serverStatus = (response.data['status'] as String? ?? 'pending').toLowerCase();
      _removeMessage(placeholder); // by identity: a permission card may have arrived after it
      _questionPending = serverStatus == 'clarification_needed';

      if (commandId != null && serverStatus != 'clarification_needed') {
        _registerCard(commandId, serverStatus, prompt: prompt);
      }
    } on DioException catch (e) {
      _removeMessage(placeholder);
      if (e.response?.statusCode == 409) return; // the first try is still being handled; its result arrives over the socket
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

  /// Creates the card for [commandId] unless one exists. A result (or permission prompt) can reach us
  /// over the WebSocket before the POST that created the task returns; that is applied here.
  void _registerCard(int commandId, String serverStatus, {String? prompt}) {
    final buffered = _pendingResults.remove(commandId);
    if (_indexOfCommand(commandId) != -1) return;
    final String status;
    final String text;
    var output = '';
    if (buffered != null) {
      final v = _flowView(commandId, buffered['status']!, buffered['output'] ?? '');
      status = v.status;
      text = v.text ?? 'Task #$commandId';
      output = v.output;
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
    _upsertTask(commandId, text: prompt == null ? text : "On it! $prompt", status: status, output: output, command: prompt);
    if (buffered != null) _afterFlowResult(commandId, status, buffered['output'] ?? '');
  }

  // ---------------------------------------------------------------- guided flows
  // commandId -> what the task was for, so its result can be turned into a list the user picks from.
  final Map<int, Map<String, dynamic>> _flows = {};

  /// Starts a quick action on the PC and gives it a card. Returns the command id, or null on failure.
  Future<int?> _runAction(int deviceId, String action, Map<String, dynamic> params,
      {Map<String, dynamic>? flow, ChatMessage? placeholder, String? prompt, bool savePrompt = false}) async {
    try {
      final conversationId = ref.read(conversationControllerProvider).activeId;
      final res = await apiClient.post('/actions/run', body: {
        'device_id': deviceId,
        'action': action,
        'params': params,
        'conversation_id': ?conversationId,
        if (conversationId != null && prompt != null && (savePrompt || (flow != null && flow['step'] == 'list'))) 'prompt': prompt, // the user's own words, saved with the chat
      });
      final commandId = res.data['command_id'] as int;
      if (flow != null) _flows[commandId] = flow;
      if (placeholder != null) _removeMessage(placeholder);
      _registerCard(commandId, (res.data['status'] as String? ?? 'pending').toLowerCase(), prompt: prompt);
      return commandId;
    } on DioException catch (e) {
      if (placeholder != null) _removeMessage(placeholder);
      addMessage(ChatMessage(text: 'Failed to send: ${e.response?.data?['detail'] ?? e.message}', isUser: false, timestamp: _timeStr()));
    } catch (e) {
      if (placeholder != null) _removeMessage(placeholder);
      addMessage(ChatMessage(text: 'Error: $e', isUser: false, timestamp: _timeStr()));
    }
    return null;
  }

  static String _fileSize(String bytes) {
    final n = int.tryParse(bytes) ?? 0;
    if (n >= 1 << 20) return '${(n / (1 << 20)).toStringAsFixed(1)} MB';
    if (n >= 1 << 10) return '${(n / (1 << 10)).toStringAsFixed(0)} KB';
    return '$n B';
  }

  /// Turns a finished search / profile-list result into a pick-one list on the card.
  ({String status, String output, String? text}) _flowView(int commandId, String status, String output) {
    final flow = _flows[commandId];
    if (flow != null && flow['step'] == 'zip' && status == 'Completed') {
      // the zip is ready; the next step sends it (see _afterFlowResult)
      final first = output.split('\n').map((l) => l.trim()).firstWhere((l) => l.isNotEmpty && !l.startsWith('ZIP:'), orElse: () => 'Zipped.');
      return (status: 'Running', output: '', text: '$first. Sending the zip to your phone...');
    }
    if (flow == null || flow['step'] != 'list' || status != 'Completed') return (status: status, output: output, text: null);
    final lines = output.split('\n').map((l) => l.trim()).where((l) => l.contains('|')).toList();
    if (flow['flow'] == 'find_folder') {
      final folders = <Map<String, String>>[];
      for (final l in lines) {
        final p = l.split('|');
        if (p.length < 3) continue;
        final path = p[0];
        final cut = path.lastIndexOf('\\');
        folders.add({'label': cut >= 0 ? path.substring(cut + 1) : path, 'sub': '${p[1]} items · ${p[2]}\n$path', 'value': path, 'kind': 'folder'});
      }
      final q = flow['query'];
      if (folders.isEmpty) return (status: 'Completed', output: '', text: 'No folder matching “$q” was found on your PC.');
      return (
        status: 'Choose',
        output: '__choices:${jsonEncode({'commandId': commandId, 'items': folders})}',
        text: folders.length == 1 ? 'I found 1 folder matching “$q”. Tap it to zip it and send it here.' : 'I found ${folders.length} folders matching “$q”. Tap the one to zip and send.',
      );
    }
    final isFile = flow['flow'] == 'find_file';
    final items = <Map<String, String>>[];
    for (final l in lines) {
      final p = l.split('|');
      if (isFile && p.length >= 3) {
        final path = p[0];
        final cut = path.lastIndexOf('\\');
        final folder = cut > 0 ? path.substring(0, cut) : '';
        items.add({'label': cut >= 0 ? path.substring(cut + 1) : path, 'sub': '${_fileSize(p[1])} · ${p[2]}\n$folder', 'value': path});
      } else if (!isFile && p.length >= 2) {
        final email = p.length > 2 ? p[2].trim() : '';
        items.add({'label': p[1].trim().isEmpty ? p[0] : p[1].trim(), 'sub': email, 'value': p[0].trim()});
      }
    }
    if (isFile) {
      final q = flow['query'];
      if (items.isEmpty) {
        final more = flow['folder'] != 'all'
            ? [{'label': 'Search my whole PC', 'sub': 'Slower, looks in every folder and drive', 'value': 'all', 'kind': 'search_all'}]
            : <Map<String, String>>[];
        return (
          status: more.isEmpty ? 'Completed' : 'Choose',
          output: more.isEmpty ? '' : '__choices:${jsonEncode({'commandId': commandId, 'items': more})}',
          text: 'No file matching “$q” was found.',
        );
      }
      return (
        status: 'Choose',
        output: '__choices:${jsonEncode({'commandId': commandId, 'items': items})}',
        text: items.length == 1 ? 'I found 1 file matching “$q”. Tap it to send it here.' : 'I found ${items.length} files matching “$q”. Tap the one you want.',
      );
    }
    final b = '${flow['browser']}';
    final name = b.isEmpty ? 'browser' : b[0].toUpperCase() + b.substring(1);
    if (items.isEmpty) return (status: 'Failed', output: '', text: 'No $name profiles were found on your PC.');
    if (items.length == 1) _lastProfileList[commandId] = items.first['value']!;
    return (
      status: items.length == 1 ? 'Running' : 'Choose',
      output: items.length == 1 ? '' : '__choices:${jsonEncode({'commandId': commandId, 'items': items})}',
      text: items.length == 1 ? 'Opening $name...' : 'Which $name profile should I use?',
    );
  }

  /// A single profile needs no question: open it straight away.
  void _afterFlowResult(int commandId, String status, [String output = '']) {
    final flow = _flows[commandId];
    if (flow != null && flow['step'] == 'zip' && status == 'Running') {
      if (flow['sent'] == true) return; // a late duplicate result must not send the zip twice
      final m = RegExp(r'^ZIP:(.+)\|(\d+)\s*$', multiLine: true).firstMatch(output);
      if (m != null) {
        flow['sent'] = true;
        Future.microtask(() => _sendZip(commandId, m.group(1)!.trim()));
      }
      return;
    }
    if (flow == null || flow['step'] != 'list' || flow['flow'] != 'browser_profile' || status != 'Running') return;
    final out = _lastProfileList.remove(commandId);
    if (out != null) Future.microtask(() => _openProfile(commandId, out));
  }

  final Map<int, String> _lastProfileList = {};

  Future<void> _sendZip(int zipCommandId, String zipPath) async {
    final deviceId = (await SharedPreferences.getInstance()).getInt('paired_device_id');
    if (deviceId == null) return;
    final id = await _runAction(deviceId, 'file_send', {'path': zipPath}, flow: {'step': 'send', 'flow': 'find_folder'});
    if (id != null) {
      final i = _indexOfCommand(zipCommandId);
      if (i != -1) _upsertTask(zipCommandId, text: state[i].text.replaceFirst('Sending the zip to your phone...', 'Sent the zip below.'), status: 'Completed', output: '');
    }
  }

  /// From the PC file browser: send one file into the chat.
  Future<void> sendPcFile(String path) => _sendFromBrowser('Send me ${path.split('\\').last}', 'file_send', {'path': path}, {'step': 'send', 'flow': 'find_file'});

  /// From the PC file browser: zip a folder and send the zip into the chat.
  Future<void> sendPcFolder(String path) => _sendFromBrowser('Send me the ${path.split('\\').where((x) => x.isNotEmpty).last} folder', 'folder_zip', {'path': path}, {'step': 'zip', 'flow': 'find_folder'});

  Future<void> _sendFromBrowser(String userText, String action, Map<String, dynamic> params, Map<String, dynamic> flow) async {
    final deviceId = (await SharedPreferences.getInstance()).getInt('paired_device_id');
    if (deviceId == null) {
      addMessage(ChatMessage(text: 'No PC is paired yet. Pair your desktop first.', isUser: false, timestamp: _timeStr()));
      return;
    }
    addMessage(ChatMessage(text: userText, isUser: true, timestamp: _timeStr()));
    try {
      await ref.read(conversationControllerProvider.notifier).ensureActive();
    } catch (_) {}
    await _runAction(deviceId, action, params, flow: flow, prompt: userText, savePrompt: true);
  }

  Future<void> _openProfile(int listCommandId, String profileDir) async {
    final flow = _flows[listCommandId];
    final deviceId = (await SharedPreferences.getInstance()).getInt('paired_device_id');
    if (flow == null || deviceId == null) return;
    final params = <String, dynamic>{'browser': flow['browser'], 'profile': profileDir};
    if (flow['url'] != null && '${flow['url']}'.isNotEmpty) params['url'] = flow['url'];
    await _runAction(deviceId, 'browser_open_profile', params);
  }

  /// The user tapped one of the choices on a card.
  Future<void> selectChoice(int commandId, Map<String, dynamic> item) async {
    final flow = _flows[commandId];
    final deviceId = (await SharedPreferences.getInstance()).getInt('paired_device_id');
    if (flow == null || deviceId == null) {
      addMessage(ChatMessage(text: 'That choice has expired. Please send your request again.', isUser: false, timestamp: _timeStr()));
      return;
    }
    final label = '${item['label']}';
    final value = '${item['value']}';
    if (item['kind'] == 'search_all') {
      _upsertTask(commandId, text: 'Searching your whole PC...', status: 'Resolved', output: '');
      await _runAction(deviceId, 'file_search', {'query': '${flow['query']}', 'folder': 'all'},
          flow: {...flow, 'folder': 'all', 'step': 'list'});
    } else if (flow['flow'] == 'find_folder') {
      _upsertTask(commandId, text: 'You picked the $label folder', status: 'Resolved', output: '');
      await _runAction(deviceId, 'folder_zip', {'path': value}, flow: {'step': 'zip', 'flow': 'find_folder'});
    } else if (flow['flow'] == 'find_file') {
      _upsertTask(commandId, text: 'You picked $label', status: 'Resolved', output: '');
      await _runAction(deviceId, 'file_send', {'path': value}, flow: {'step': 'send', 'flow': 'find_file'});
    } else {
      _upsertTask(commandId, text: 'You picked $label', status: 'Resolved', output: '');
      await _openProfile(commandId, value);
    }
    _backToScreen(); // the pick was the last question of that flow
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
    if (commandId != null && state[i].taskStatus == 'Resolved' && _flows.containsKey(commandId)) return;
    final v = commandId == null ? (status: status, output: output, text: null as String?) : _flowView(commandId, status, output);
    final next = [...state];
    next[i] = state[i].copyWith(text: v.text, taskStatus: v.status, taskOutput: v.output);
    state = next;
    if (commandId != null) _afterFlowResult(commandId, v.status, output);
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
      final guided = <int>[];
      var changed = false;
      for (var i = 0; i < next.length; i++) {
        final m = next[i];
        final server = m.commandId == null ? null : byId[m.commandId];
        if (!m.isTask || server == null || !_inFlightLabels.contains(m.taskStatus)) continue;
        final label = taskStatusLabel(server);
        if (label == 'Completed' && _flows[m.commandId]?['step'] != null) {
          // a guided task: its output is what the user picks from, so fetch it rather than clearing it
          guided.add(m.commandId!);
          continue;
        }
        if (_terminalLabels.contains(label) || label == 'Running') {
          next[i] = m.copyWith(taskStatus: label, taskOutput: _terminalLabels.contains(label) ? '' : m.taskOutput);
          changed = true;
        }
      }
      if (changed) state = next;
      for (final id in guided) {
        final r = await apiClient.get('/commands/$id/result');
        updateTaskStatus(id, 'Completed', (r.data['output'] as String?) ?? '');
      }
    } catch (_) {}
  }

  /// Show clarification options when the AI Brain wasn't confident it understood the command.
  /// [question] is what NeuroDesk asked ("Which browser should I use?"); older servers do not send it.
  void showClarificationPrompt(int commandId, String intent, List<String> options, {String? question}) {
    final t = _timeStr();
    addMessage(ChatMessage(
      text: (question != null && question.isNotEmpty) ? question : 'I need a little clarification. What did you mean?',
      isUser: false,
      timestamp: t,
      isTask: true,
      taskStatus: 'Clarify',
      taskOutput: '__clarify:${jsonEncode({'commandId': commandId, 'options': options, 'intent': intent})}',
    ));
  }

  /// User tapped one of the clarification options — resend it as the real command.
  /// [remember] (selection cards' "Always use this") saves the choice as the default on the server.
  Future<void> selectClarificationOption(int commandId, String option, {bool remember = false}) async {
    for (int i = state.length - 1; i >= 0; i--) {
      if (state[i].isTask && (state[i].taskOutput ?? '').startsWith('__clarify:')) {
        final newState = [...state];
        newState[i] = state[i].copyWith(taskStatus: 'Resolved', taskOutput: 'Selected: $option');
        state = newState;
        break;
      }
    }
    await sendToDesktop(remember ? 'always $option' : option);
    if (!_questionPending) _backToScreen(); // answered, and the chat has nothing more to ask (else the next question is answered first)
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
    final choice = switch (decision) {
      'deny' => ApprovalChoice.reject,
      'allow_session' => ApprovalChoice.session,
      'always_allow' => ApprovalChoice.always,
      _ => ApprovalChoice.once,
    };
    // the server decides whether the answer counts (and says why not); the pending list stays in step
    final result = await ref.read(pendingApprovalsProvider.notifier).answer(requestId, choice);
    if (result.code == 'BUSY') return; // a second tap while the first is on its way
    if (!result.ok) {
      const finished = {'EXPIRED': 'Cancelled', 'CANCELLED': 'Cancelled', 'TASK_NOT_WAITING': 'Cancelled', 'POLICY_DENIED': 'Cancelled', 'ALREADY_RESOLVED': 'Running'};
      final status = finished[result.code];
      if (status != null && commandId != null) {
        _upsertTask(commandId, text: result.message, status: status, output: '');
      } else if (result.code == 'ACTION_CHANGED' || result.code == 'INVALIDATED' || result.code == 'SUPERSEDED') {
        // the changed task comes back as a new card to review
        addMessage(ChatMessage(text: result.message, isUser: false, timestamp: t));
      }
      return; // other failures are shown on the card itself, which keeps its buttons
    }
    try {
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
      addMessage(ChatMessage(text: 'Failed to update the task: $e', isUser: false, timestamp: t));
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

  final Map<String, String> _fileCache = {};

  /// Downloads a file the PC sent (once; later calls reuse the copy) and returns where it is on the phone.
  /// Throws a readable message if it fails.
  Future<String> fetchFile(String fileId, String fileName) async {
    final cached = _fileCache[fileId];
    if (cached != null && await File(cached).exists()) return cached;
    final prefs = await SharedPreferences.getInstance();
    final serverUrl = await getServerUrl();
    final token = prefs.getString('access_token') ?? '';
    final safeName = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/received/$fileId');
    await dir.create(recursive: true);
    final target = File('${dir.path}/$safeName');
    try {
      await Dio().download(
        '$serverUrl/files/$fileId',
        target.path,
        options: Options(headers: {if (token.isNotEmpty) 'Authorization': 'Bearer $token'}),
      );
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      throw code == 404
          ? 'This file is no longer available. Ask for it again.'
          : 'Could not download the file. Check your connection and try again.';
    }
    _fileCache[fileId] = target.path;
    return target.path;
  }
}

final chatViewModelProvider = NotifierProvider<ChatViewModel, List<ChatMessage>>(
  ChatViewModel.new,
);

/// A fresh id for one sent message; the server uses it to recognise a resend of the same message.
String newClientMessageId() => '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32).toRadixString(36)}';
