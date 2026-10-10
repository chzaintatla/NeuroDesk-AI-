import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/websocket_service.dart';

/// One line in the open chat: something the user said, NeuroDesk's text (a question, an answer), or a
/// task card that follows the task through to its result.
class ChatMessage {
  final int? serverId;
  final String text;
  final bool isUser;
  final DateTime time;
  final bool isTask;
  final String? taskStatus; // the server status: pending | running | completed | failed | ...
  final String? taskOutput;
  final String? progress; // the latest step ("Sent to your PC", "Waiting for your approval")
  final int? commandId;
  final String? fileId;
  final String? fileName;
  final List<String> options; // buttons under a question ("Which browser should I use?")
  final bool answered;

  const ChatMessage({
    this.serverId,
    required this.text,
    required this.isUser,
    required this.time,
    this.isTask = false,
    this.taskStatus,
    this.taskOutput,
    this.progress,
    this.commandId,
    this.fileId,
    this.fileName,
    this.options = const [],
    this.answered = false,
  });

  ChatMessage copyWith({int? serverId, String? text, String? taskStatus, String? taskOutput, String? progress, String? fileId, String? fileName, bool? answered}) => ChatMessage(
        serverId: serverId ?? this.serverId,
        text: text ?? this.text,
        isUser: isUser,
        time: time,
        isTask: isTask,
        taskStatus: taskStatus ?? this.taskStatus,
        taskOutput: taskOutput ?? this.taskOutput,
        progress: progress ?? this.progress,
        commandId: commandId,
        fileId: fileId ?? this.fileId,
        fileName: fileName ?? this.fileName,
        options: options,
        answered: answered ?? this.answered,
      );

  bool get isQuestion => !isUser && !isTask && options.isNotEmpty;
  bool get isImage => fileName != null && RegExp(r'\.(png|jpe?g|gif|bmp|webp)$', caseSensitive: false).hasMatch(fileName!);
}

class ConversationSummary {
  final int id;
  final String title;
  final String preview;
  final DateTime lastMessageAt;
  final bool archived;
  final String? match; // the matching text, in search results
  const ConversationSummary({required this.id, required this.title, required this.preview, required this.lastMessageAt, this.archived = false, this.match});

  factory ConversationSummary.fromJson(Map<String, dynamic> j) => ConversationSummary(
        id: j['id'] as int,
        title: (j['title'] as String?) ?? 'New conversation',
        preview: (j['preview'] as String?) ?? '',
        lastMessageAt: parseServerTime(j['last_message_at'] as String?),
        archived: j['is_archived'] == true,
        match: j['match'] as String?,
      );
}

class ChatState {
  final List<ConversationSummary> conversations;
  final List<ConversationSummary>? searchResults; // null when not searching
  final bool showArchived;
  final int? activeId;
  final String activeTitle;
  final List<ChatMessage> messages;
  final bool loadingList;
  final bool loadingMessages;
  final bool sending;
  final String? error;

  const ChatState({
    this.conversations = const [],
    this.searchResults,
    this.showArchived = false,
    this.activeId,
    this.activeTitle = 'New conversation',
    this.messages = const [],
    this.loadingList = false,
    this.loadingMessages = false,
    this.sending = false,
    this.error,
  });

  ChatState copyWith({
    List<ConversationSummary>? conversations,
    List<ConversationSummary>? searchResults,
    bool clearSearch = false,
    bool? showArchived,
    int? activeId,
    bool clearActive = false,
    String? activeTitle,
    List<ChatMessage>? messages,
    bool? loadingList,
    bool? loadingMessages,
    bool? sending,
    String? error,
    bool clearError = false,
  }) =>
      ChatState(
        conversations: conversations ?? this.conversations,
        searchResults: clearSearch ? null : (searchResults ?? this.searchResults),
        showArchived: showArchived ?? this.showArchived,
        activeId: clearActive ? null : (activeId ?? this.activeId),
        activeTitle: activeTitle ?? this.activeTitle,
        messages: messages ?? this.messages,
        loadingList: loadingList ?? this.loadingList,
        loadingMessages: loadingMessages ?? this.loadingMessages,
        sending: sending ?? this.sending,
        error: clearError ? null : (error ?? this.error),
      );
}

/// The server sends UTC times without a zone marker.
DateTime parseServerTime(String? s) {
  if (s == null || s.isEmpty) return DateTime.now();
  return (DateTime.tryParse(s.endsWith('Z') ? s : '${s}Z') ?? DateTime.now()).toLocal();
}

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
    case 'pending':
      return 'Pending';
    case 'awaiting_permission':
      return 'Waiting for approval';
    case 'waiting_for_device':
      return 'Waiting for PC';
    case 'clarification_needed':
      return 'Needs your answer';
    default:
      return status.isEmpty ? status : status[0].toUpperCase() + status.substring(1);
  }
}

/// A fresh id for one sent message; the server uses it to recognise a resend of the same message.
String newClientMessageId() => '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32).toRadixString(36)}';

const _lastKey = 'last_conversation_id';

const _finished ={'completed', 'failed', 'cancelled', 'denied'};

/// The desktop chat: the same saved conversations as the phone (they are shared), the open one's messages,
/// and live updates from the server (task progress, results, files, questions, new titles).
class ChatViewModel extends Notifier<ChatState> {
  StreamSubscription<Map<String, dynamic>>? _wsSub;
  Timer? _listRefresh;

  @override
  ChatState build() {
    _wsSub = ref.read(desktopWsServiceProvider).messages.listen(_onServerEvent);
    ref.onDispose(() {
      _wsSub?.cancel();
      _listRefresh?.cancel();
    });
    Future.microtask(_start);
    return const ChatState(loadingList: true);
  }

  /// First load: the list, then the chat the user had open when the app last closed.
  Future<void> _start() async {
    await loadConversations();
    final last = (await SharedPreferences.getInstance()).getInt(_lastKey);
    if (last != null && state.activeId == null && state.conversations.any((c) => c.id == last)) await open(last);
  }

  Future<void> _remember(int? id) async {
    final p = await SharedPreferences.getInstance();
    id == null ? await p.remove(_lastKey) : await p.setInt(_lastKey, id);
  }

  // ---------------------------------------------------------------- conversations

  Future<void> loadConversations() async {
    state = state.copyWith(loadingList: true, clearError: true);
    try {
      final res = await apiClient.get('/conversations?archived=${state.showArchived}&limit=100').timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final list = [for (final c in jsonDecode(res.body) as List) ConversationSummary.fromJson(c as Map<String, dynamic>)];
      state = state.copyWith(conversations: list, loadingList: false);
    } catch (e) {
      state = state.copyWith(loadingList: false, error: 'Could not load your conversations ($e).');
    }
  }

  Future<void> toggleArchived() async {
    state = state.copyWith(showArchived: !state.showArchived, clearSearch: true);
    await loadConversations();
  }

  Future<void> search(String q) async {
    if (q.trim().isEmpty) {
      state = state.copyWith(clearSearch: true);
      return;
    }
    try {
      final res = await apiClient.get('/conversations/search?q=${Uri.encodeQueryComponent(q.trim())}');
      if (res.statusCode == 200) {
        state = state.copyWith(searchResults: [for (final c in jsonDecode(res.body) as List) ConversationSummary.fromJson(c as Map<String, dynamic>)]);
      }
    } catch (_) {}
  }

  /// A fresh, empty chat. The conversation itself is created on the server with its first message.
  void newChat() {
    state = state.copyWith(clearActive: true, activeTitle: 'New conversation', messages: const [], clearError: true);
    _remember(null);
  }

  Future<void> open(int id) async {
    final title = [...state.conversations, ...?state.searchResults].where((c) => c.id == id).map((c) => c.title).firstOrNull ?? 'Conversation';
    state = state.copyWith(activeId: id, activeTitle: title, messages: const [], loadingMessages: true, clearError: true);
    _remember(id);
    try {
      final res = await apiClient.get('/conversations/$id/messages?limit=100').timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final msgs = [for (final m in (jsonDecode(res.body)['messages'] as List)) Map<String, dynamic>.from(m as Map)];
      if (state.activeId == id) state = state.copyWith(messages: _fromServer(msgs), loadingMessages: false);
    } catch (e) {
      if (state.activeId == id) state = state.copyWith(loadingMessages: false, error: 'Could not open this conversation ($e).');
    }
  }

  Future<String?> rename(int id, String title) async {
    final res = await apiClient.patch('/conversations/$id', body: {'title': title});
    if (res.statusCode != 200) return _detail(res.body) ?? 'Could not rename it.';
    if (state.activeId == id) state = state.copyWith(activeTitle: title);
    await loadConversations();
    return null;
  }

  Future<void> setArchived(int id, bool archived) async {
    await apiClient.patch('/conversations/$id', body: {'is_archived': archived});
    if (state.activeId == id) newChat();
    await loadConversations();
  }

  Future<void> delete(int id) async {
    await apiClient.delete('/conversations/$id');
    if (state.activeId == id) newChat();
    await loadConversations();
  }

  /// Saved messages -> what the chat shows. A task's result is a separate saved message; it is merged into
  /// the task's card.
  List<ChatMessage> _fromServer(List<Map<String, dynamic>> msgs) {
    final results = <int, Map<String, dynamic>>{};
    for (final m in msgs) {
      if (m['message_type'] == 'result' && m['command_id'] is int) results[m['command_id'] as int] = m;
    }
    final out = <ChatMessage>[];
    for (final m in msgs) {
      final type = m['message_type'] as String? ?? 'text';
      final meta = (m['meta'] as Map?)?.cast<String, dynamic>() ?? const {};
      final time = parseServerTime(m['created_at'] as String?);
      final content = (m['content'] as String?) ?? '';
      if (m['role'] == 'user') {
        out.add(ChatMessage(serverId: m['id'] as int?, text: content, isUser: true, time: time));
      } else if (type == 'result') {
        if (m['command_id'] is int && msgs.any((x) => x['message_type'] == 'task' && x['command_id'] == m['command_id'])) continue;
        out.add(ChatMessage(serverId: m['id'] as int?, text: content, isUser: false, time: time));
      } else if (type == 'task' && m['command_id'] is int) {
        final id = m['command_id'] as int;
        final r = results[id];
        final rmeta = (r?['meta'] as Map?)?.cast<String, dynamic>() ?? const {};
        out.add(ChatMessage(
          serverId: m['id'] as int?,
          text: (meta['command'] as String?) ?? content.replaceFirst('On it: ', ''),
          isUser: false,
          time: time,
          isTask: true,
          taskStatus: (m['command_status'] as String?) ?? (rmeta['status'] as String?) ?? 'pending',
          taskOutput: r?['content'] as String?,
          commandId: id,
          fileId: rmeta['file_id'] as String?,
          fileName: rmeta['file_name'] as String?,
        ));
      } else {
        final options = ((meta['options'] as List?) ?? const []).map((e) => e.toString()).toList();
        out.add(ChatMessage(
          serverId: m['id'] as int?,
          text: content,
          isUser: false,
          time: time,
          commandId: m['command_id'] as int?,
          options: options,
          answered: options.isNotEmpty && (m['command_status'] as String?) != 'clarification_needed',
        ));
      }
    }
    return out;
  }

  // ---------------------------------------------------------------- sending

  /// Sends a request to this PC in the open chat (creating the chat first if it is new).
  Future<void> sendCommand(String prompt) async {
    final text = prompt.trim();
    if (text.isEmpty || state.sending) return;
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('device_id');
    if (deviceId == null) {
      state = state.copyWith(error: 'This PC is not registered yet. Open the Connection screen and pair it first.');
      return;
    }
    // the question being answered (if any) gets its buttons switched off
    final answered = [for (final m in state.messages) m.isQuestion && !m.answered ? m.copyWith(answered: true) : m];
    state = state.copyWith(messages: [...answered, ChatMessage(text: text, isUser: true, time: DateTime.now())], sending: true, clearError: true);
    try {
      var convId = state.activeId;
      if (convId == null) {
        final c = await apiClient.post('/conversations', body: {});
        if (c.statusCode != 201 && c.statusCode != 200) throw _detail(c.body) ?? 'could not start a conversation';
        convId = (jsonDecode(c.body) as Map)['id'] as int;
        state = state.copyWith(activeId: convId);
        _remember(convId);
      }
      // the same id on a retry: if the first try did reach the server, it is recognised and not run twice
      final body = {'command': text, 'device_id': deviceId, 'source': 'desktop', 'conversation_id': convId, 'client_message_id': newClientMessageId(),
          'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes};
      http.Response res;
      try {
        res = await apiClient.post('/commands/send', body: body).timeout(const Duration(seconds: 90));
      } on Object catch (e) {
        if (e is! TimeoutException && e is! http.ClientException && e is! SocketException) rethrow;
        res = await apiClient.post('/commands/send', body: body).timeout(const Duration(seconds: 90));
      }
      if (res.statusCode == 409) return; // the first try is still being handled; its result arrives over the socket
      if (res.statusCode != 200) throw _detail(res.body) ?? 'HTTP ${res.statusCode}';
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final commandId = data['id'] as int?;
      final status = (data['status'] as String? ?? 'pending').toLowerCase();
      // a question (which browser / profile / PC) arrives as its own message; everything else is a task card
      if (commandId != null && status != 'clarification_needed') _ensureCard(commandId, text, status);
      _scheduleListRefresh();
    } catch (e) {
      state = state.copyWith(error: 'Could not send: $e');
    } finally {
      state = state.copyWith(sending: false);
    }
  }

  /// The open chat's id, creating the chat if none is open (tool actions join the open chat).
  Future<int> ensureActive() async {
    final id = state.activeId;
    if (id != null) return id;
    final c = await apiClient.post('/conversations', body: {});
    if (c.statusCode != 201 && c.statusCode != 200) throw _detail(c.body) ?? 'could not start a conversation';
    final newId = (jsonDecode(c.body) as Map)['id'] as int;
    state = state.copyWith(activeId: newId);
    _remember(newId);
    return newId;
  }

  /// A tool action (from the Actions screens) run as part of the open chat: the server saves the request and
  /// its task card there, and the chat then follows it live. Returns an error to show, or null.
  Future<String?> runActionInChat(int deviceId, String action, Map<String, String> params, String prompt) async {
    try {
      final convId = await ensureActive();
      final res = await apiClient.post('/actions/run', body: {'device_id': deviceId, 'action': action, 'params': params, 'conversation_id': convId, 'prompt': prompt});
      if (res.statusCode != 200) return _detail(res.body) ?? 'Could not run that action';
      await open(convId);
      _scheduleListRefresh();
      return null;
    } catch (e) {
      return 'Could not reach the server. Try again.';
    }
  }

  /// The task in this chat that is still running, if any (the composer's Stop button cancels it).
  ChatMessage? get runningTask {
    for (final m in state.messages.reversed) {
      if (m.isTask && m.commandId != null && !_finished.contains((m.taskStatus ?? 'pending').toLowerCase())) return m;
    }
    return null;
  }

  /// Asks the server to stop a task. The card turns "cancelled" when the server confirms it.
  Future<void> cancelTask(int commandId) async {
    try {
      final res = await apiClient.post('/commands/$commandId/cancel', body: {});
      if (res.statusCode != 200) throw _detail(res.body) ?? 'HTTP ${res.statusCode}';
      if ((jsonDecode(res.body) as Map)['message'] != 'Command cancelled') return; // it had already finished
      state = state.copyWith(messages: [
        for (final m in state.messages) m.commandId == commandId && m.isTask ? m.copyWith(taskStatus: 'cancelled') : m,
      ]);
    } catch (e) {
      state = state.copyWith(error: 'Could not stop the task: $e');
    }
  }

  void _ensureCard(int commandId, String text, String status) {
    if (state.messages.any((m) => m.isTask && m.commandId == commandId)) return;
    state = state.copyWith(messages: [
      ...state.messages,
      ChatMessage(text: text, isUser: false, time: DateTime.now(), isTask: true, taskStatus: status, commandId: commandId),
    ]);
  }

  void _updateCard(int commandId, ChatMessage Function(ChatMessage) change) {
    final i = state.messages.indexWhere((m) => m.isTask && m.commandId == commandId);
    if (i == -1) return;
    final next = [...state.messages];
    next[i] = change(next[i]);
    state = state.copyWith(messages: next);
  }

  // ---------------------------------------------------------------- live updates

  void _onServerEvent(Map<String, dynamic> msg) {
    final type = msg['type'] as String? ?? msg['event'] as String? ?? '';
    final p = (msg['payload'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    switch (type) {
      case 'ws.reconnected':
        // back online: the server's saved chat is the truth (results may have arrived while we were away)
        loadConversations();
        final active = state.activeId;
        if (active != null && !state.sending) open(active);
        return;
      case 'task.result':
      case 'command_result':
        final id = p['command_id'];
        if (id is! int) return;
        final status = (p['status'] as String? ?? '').toLowerCase();
        _updateCard(id, (m) => m.copyWith(
              taskStatus: status.isEmpty ? m.taskStatus : status,
              taskOutput: status == 'running' || status == 'queued' ? null : (p['output'] as String?),
              fileId: p['file_id'] as String?,
              fileName: p['file_name'] as String?,
            ));
        if (_finished.contains(status)) _scheduleListRefresh();
        break;
      case 'execution.event':
        final id = p['command_id'];
        if (id is int && p['message'] is String) _updateCard(id, (m) => m.copyWith(progress: p['message'] as String));
        break;
      case 'chat.message':
        _scheduleListRefresh();
        if (p['conversation_id'] != state.activeId) return;
        final m = (p['message'] as Map?)?.cast<String, dynamic>();
        if (m == null) return;
        _addLive(m);
        break;
      case 'clarification':
        // a suggestion after a failure ("Install the project dependencies"): buttons under that task
        final id = p['command_id'];
        final options = ((p['options'] as List?) ?? const []).map((e) => e.toString()).toList();
        if (id is! int || options.isEmpty || state.messages.any((m) => m.isQuestion && m.commandId == id)) return;
        if (!state.messages.any((m) => m.commandId == id)) return; // not this chat
        state = state.copyWith(messages: [
          ...state.messages,
          ChatMessage(text: (p['question'] as String?) ?? 'What should I do?', isUser: false, time: DateTime.now(), commandId: id, options: options),
        ]);
        break;
      case 'conversation.updated':
        final id = p['conversation_id'];
        final title = p['title'] as String?;
        if (title != null && id == state.activeId) state = state.copyWith(activeTitle: title);
        _scheduleListRefresh();
        break;
      case 'permission.response':
        final id = p['command_id'];
        if (id is int && p['decision'] == 'denied') _updateCard(id, (m) => m.copyWith(taskStatus: 'denied'));
        break;
    }
  }

  /// A message the server added to the open chat (from the phone, or by itself: the next step, a screenshot,
  /// a question).
  void _addLive(Map<String, dynamic> m) {
    final sid = m['id'] as int?;
    if (sid != null && state.messages.any((x) => x.serverId == sid)) return;
    final converted = _fromServer([m]);
    if (converted.isEmpty) return;
    final c = converted.first;
    if (c.isUser) {
      // our own message coming back: just remember its id
      final i = state.messages.lastIndexWhere((x) => x.isUser && x.serverId == null && x.text == c.text);
      if (i != -1) {
        final next = [...state.messages];
        next[i] = next[i].copyWith(serverId: sid);
        state = state.copyWith(messages: next);
        return;
      }
    }
    if (c.isTask) {
      final i = state.messages.indexWhere((x) => x.isTask && x.commandId == c.commandId);
      if (i != -1) {
        _updateCard(c.commandId!, (x) => x.copyWith(serverId: sid, text: c.text));
        return;
      }
    }
    if (m['message_type'] == 'result') {
      final id = m['command_id'];
      final meta = (m['meta'] as Map?)?.cast<String, dynamic>() ?? const {};
      if (id is int && state.messages.any((x) => x.isTask && x.commandId == id)) {
        _updateCard(id, (x) => x.copyWith(taskOutput: m['content'] as String?, taskStatus: meta['status'] as String?));
        return;
      }
    }
    state = state.copyWith(messages: [...state.messages, c]);
  }

  void _scheduleListRefresh() {
    _listRefresh?.cancel();
    _listRefresh = Timer(const Duration(seconds: 1), loadConversations);
  }

  void clearError() => state = state.copyWith(clearError: true);

  static String? _detail(String body) {
    try {
      final d = jsonDecode(body);
      if (d is Map && d['detail'] != null) return d['detail'].toString();
    } catch (_) {}
    return null;
  }
}

final chatViewModelProvider = NotifierProvider<ChatViewModel, ChatState>(ChatViewModel.new);
