import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';

DateTime? _parseUtc(Object? v) {
  if (v is! String || v.isEmpty) return null;
  return DateTime.tryParse(v.endsWith('Z') || RegExp(r'[+-]\d\d:?\d\d$').hasMatch(v) ? v : '${v}Z')?.toLocal();
}

/// One chat thread in the history list.
class Conversation {
  final int id;
  final String title;
  final String preview;
  final DateTime? lastMessageAt;
  final bool isArchived;
  final String? match; // the matching text when this came from a search

  const Conversation({required this.id, required this.title, this.preview = '', this.lastMessageAt, this.isArchived = false, this.match});

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
        id: (j['id'] as num).toInt(),
        title: (j['title'] as String?)?.trim().isNotEmpty == true ? j['title'] as String : 'New conversation',
        preview: (j['preview'] as String?) ?? '',
        lastMessageAt: _parseUtc(j['last_message_at']),
        isArchived: j['is_archived'] == true,
        match: j['match'] as String?,
      );

  Conversation copyWith({String? title, bool? isArchived}) =>
      Conversation(id: id, title: title ?? this.title, preview: preview, lastMessageAt: lastMessageAt, isArchived: isArchived ?? this.isArchived, match: match);
}

/// "Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Earlier": the headings of the history list.
String groupOf(DateTime? when, {DateTime? now}) {
  if (when == null) return 'Earlier';
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(when.year, when.month, when.day);
  final diff = today.difference(day).inDays;
  if (diff <= 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (diff < 7) return 'Previous 7 days';
  if (diff < 30) return 'Previous 30 days';
  return 'Earlier';
}

class ConversationState {
  final int? activeId;
  final String activeTitle;
  final List<Conversation> items;
  final bool loadingList;
  final bool showArchived;
  final String? error;

  const ConversationState({this.activeId, this.activeTitle = 'NeuroDesk Ai', this.items = const [], this.loadingList = false, this.showArchived = false, this.error});

  ConversationState copyWith({int? activeId, bool clearActive = false, String? activeTitle, List<Conversation>? items, bool? loadingList, bool? showArchived, String? error, bool clearError = false}) =>
      ConversationState(
        activeId: clearActive ? null : (activeId ?? this.activeId),
        activeTitle: activeTitle ?? this.activeTitle,
        items: items ?? this.items,
        loadingList: loadingList ?? this.loadingList,
        showArchived: showArchived ?? this.showArchived,
        error: clearError ? null : (error ?? this.error),
      );
}

/// The chat history: which conversation is open, the list in the drawer, and the actions on them.
class ConversationController extends Notifier<ConversationState> {
  static const _lastKey = 'last_conversation_id';

  @override
  ConversationState build() => const ConversationState();

  Future<void> refreshList() async {
    state = state.copyWith(loadingList: true, clearError: true);
    try {
      final r = await apiClient.get('/conversations${state.showArchived ? '?archived=true' : ''}');
      state = state.copyWith(items: [for (final j in (r.data as List)) Conversation.fromJson(Map<String, dynamic>.from(j as Map))], loadingList: false);
    } catch (_) {
      state = state.copyWith(loadingList: false, error: 'Could not load your conversations.');
    }
  }

  Future<void> setShowArchived(bool v) async {
    state = state.copyWith(showArchived: v);
    await refreshList();
  }

  /// Search by title or by anything said in a conversation.
  Future<List<Conversation>> search(String q) async {
    if (q.trim().isEmpty) return const [];
    final r = await apiClient.get('/conversations/search?q=${Uri.encodeQueryComponent(q.trim())}');
    return [for (final j in (r.data as List)) Conversation.fromJson(Map<String, dynamic>.from(j as Map))];
  }

  /// The chat the user is in. Created on the first message, so opening "new chat" never leaves empty ones behind.
  Future<int> ensureActive() async {
    final id = state.activeId;
    if (id != null) return id;
    final r = await apiClient.post('/conversations', body: {});
    final conv = Conversation.fromJson(Map<String, dynamic>.from(r.data as Map));
    state = state.copyWith(activeId: conv.id, activeTitle: conv.title);
    await _remember(conv.id);
    refreshList();
    return conv.id;
  }

  Future<void> _remember(int? id) async {
    final p = await SharedPreferences.getInstance();
    id == null ? await p.remove(_lastKey) : await p.setInt(_lastKey, id);
  }

  /// With "Save chat history" off (Privacy Settings), the chat being left is deleted from the account.
  Future<void> _forgetIfPrivate(int? leaving) async {
    if (leaving == null) return;
    final p = await SharedPreferences.getInstance();
    if (p.getBool('privacy_save_chats') ?? true) return;
    try {
      await apiClient.delete('/conversations/$leaving');
      state = state.copyWith(items: state.items.where((c) => c.id != leaving).toList());
    } catch (_) {}
  }

  /// A fresh, empty chat (it is saved only once something is sent).
  void startNew({bool forget = true}) {
    if (forget) _forgetIfPrivate(state.activeId);
    state = state.copyWith(clearActive: true, activeTitle: 'NeuroDesk Ai');
    _remember(null);
    ref.read(chatViewModelProvider.notifier).resetLocal();
  }

  Future<void> open(int id) async {
    if (state.activeId == id) return;
    _forgetIfPrivate(state.activeId);
    final title = state.items.where((c) => c.id == id).map((c) => c.title).firstOrNull ?? state.activeTitle;
    state = state.copyWith(activeId: id, activeTitle: title);
    await _remember(id);
    final ok = await ref.read(chatViewModelProvider.notifier).loadConversation(id);
    if (!ok) {
      // gone (deleted elsewhere) or unreachable: leave the user in a clean chat
      state = state.copyWith(clearActive: true, activeTitle: 'NeuroDesk Ai');
      await _remember(null);
      ref.read(chatViewModelProvider.notifier).resetLocal();
    }
  }

  /// On opening the chat tab for the first time: go back to where the user left off.
  Future<void> restoreLast() async {
    if (state.activeId != null || ref.read(chatViewModelProvider).isNotEmpty) return;
    final p = await SharedPreferences.getInstance();
    if (!(p.getBool('privacy_save_chats') ?? true)) return; // nothing is kept between visits
    final id = p.getInt(_lastKey);
    if (id != null) await open(id);
  }

  void onServerTitle(int id, String title) {
    state = state.copyWith(
      items: [for (final c in state.items) c.id == id ? c.copyWith(title: title) : c],
      activeTitle: state.activeId == id ? title : null,
    );
  }

  Future<bool> rename(int id, String title) async {
    try {
      final r = await apiClient.patch('/conversations/$id', body: {'title': title});
      onServerTitle(id, (r.data['title'] as String?) ?? title);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> setArchived(int id, bool archived) async {
    try {
      await apiClient.patch('/conversations/$id', body: {'is_archived': archived});
      if (archived && state.activeId == id) startNew(forget: false);
      await refreshList();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> delete(int id) async {
    try {
      await apiClient.delete('/conversations/$id');
      if (state.activeId == id) startNew(forget: false);
      state = state.copyWith(items: state.items.where((c) => c.id != id).toList());
      return true;
    } catch (_) {
      return false;
    }
  }
}

final conversationControllerProvider = NotifierProvider<ConversationController, ConversationState>(ConversationController.new);
