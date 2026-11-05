import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'package:flutter/material.dart';
import '../../../core/widgets/approval_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/dictation.dart';
import '../../../core/task_files.dart';
import '../../../core/widgets/chat_markdown.dart';
import 'package:flutter/services.dart';
import '../viewmodels/chat_viewmodel.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _input = TextEditingController();
  final _search = TextEditingController();
  final _scroll = ScrollController();
  bool _listening = false;
  int _lastCount = 0;

  @override
  void dispose() {
    _input.dispose();
    _search.dispose();
    _scroll.dispose();
    Dictation.cancel();
    super.dispose();
  }

  void _send([String? text]) {
    final t = (text ?? _input.text).trim();
    if (t.isEmpty || ref.read(chatViewModelProvider).sending) return; // keep the text while the last one is still sending
    if (text == null) _input.clear();
    ref.read(chatViewModelProvider.notifier).sendCommand(t);
  }

  Future<void> _dictate() async {
    if (_listening) {
      Dictation.cancel();
      return;
    }
    setState(() => _listening = true);
    try {
      final text = await Dictation.listenOnce();
      _input.text = _input.text.isEmpty ? text : '${_input.text} $text';
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr(e.toString()))));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  void _scrollToEndIfNew(int count) {
    if (count == _lastCount) return;
    _lastCount = count;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: kAnimFast, curve: Curves.easeOut);
    });
  }

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(screenWidth: MediaQuery.of(context).size.width, screenHeight: MediaQuery.of(context).size.height);
    final s = ref.watch(chatViewModelProvider);
    final vm = ref.read(chatViewModelProvider.notifier);
    final wide = responsive.screenWidth > 1000;
    _scrollToEndIfNew(s.messages.length);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Row(
        children: [
          if (wide) SizedBox(width: 300, child: _history(s, vm)),
          Expanded(
            child: Column(
              children: [
                _header(s, vm, wide),
                PendingApprovalsBanner(surface: 'chat', conversationId: s.activeId), // only this conversation's questions
                if (s.error != null)
                  MaterialBanner(
                    backgroundColor: AppTheme.errorRed.withValues(alpha: 0.1),
                    content: Text(tr(s.error!), style: TextStyle(color: AppTheme.textDark)),
                    actions: [TextButton(onPressed: vm.clearError, child: Text(tr('Dismiss')))],
                  ),
                Expanded(
                  child: s.loadingMessages
                      ? const SkeletonList()
                      : s.messages.isEmpty
                      ? _empty()
                      : ListView.builder(controller: _scroll, padding: EdgeInsets.all(responsive.paddingMargin30), itemCount: s.messages.length, itemBuilder: (context, i) => _message(s.messages[i])),
                ),
                _composer(s),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- header + history

  Widget _header(ChatState s, ChatViewModel vm, bool wide) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
    decoration: BoxDecoration(
      color: AppTheme.backgroundWhite,
      border: Border(bottom: BorderSide(color: AppTheme.borderGrey)),
    ),
    child: Row(
      children: [
        if (!wide)
          IconButton(
            tooltip: tr('Conversations'),
            icon: Icon(Icons.forum_outlined, color: AppTheme.textDark),
            onPressed: () => showModalBottomSheet(
              context: context,
              isScrollControlled: true,
              backgroundColor: AppTheme.backgroundWhite,
              builder: (_) => SizedBox(
                height: MediaQuery.of(context).size.height * 0.8,
                child: Consumer(builder: (c, r, _) => _history(r.watch(chatViewModelProvider), vm, popOnOpen: true)),
              ),
            ),
          ),
        Expanded(
          child: Text(
            tr(s.activeTitle),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textDark),
          ),
        ),
        if (s.activeId != null) _convMenu(s.activeId!, s.activeTitle, vm),
        const SizedBox(width: 4),
        OutlinedButton.icon(onPressed: vm.newChat, icon: const Icon(Icons.add, size: 18), label: Text(tr('New Chat'))),
      ],
    ),
  );

  Widget _history(ChatState s, ChatViewModel vm, {bool popOnOpen = false}) {
    final items = s.searchResults ?? s.conversations;
    final groups = <String, List<ConversationSummary>>{};
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (final c in items) {
      final d = DateTime(c.lastMessageAt.year, c.lastMessageAt.month, c.lastMessageAt.day);
      final days = today.difference(d).inDays;
      final g = s.searchResults != null
          ? 'Results'
          : days <= 0
          ? 'Today'
          : days == 1
          ? 'Yesterday'
          : days < 7
          ? 'Previous 7 Days'
          : days < 30
          ? 'Previous 30 Days'
          : 'Older';
      groups.putIfAbsent(g, () => []).add(c);
    }
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        border: BorderDirectional(end: BorderSide(color: AppTheme.borderGrey)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: TextField(
              controller: _search,
              onChanged: (v) {
                setState(() {});
                vm.search(v);
              },
              decoration: InputDecoration(
                isDense: true,
                hintText: tr('Search conversations'),
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _search.clear();
                          setState(() {});
                          vm.search('');
                        },
                      ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton.icon(
              onPressed: () {
                vm.newChat();
                if (popOnOpen) Navigator.pop(context);
              },
              icon: Icon(Icons.add, color: AppTheme.accent),
              label: Text(tr('New conversation'), style: TextStyle(color: AppTheme.accent)),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: AppTheme.borderGrey),
                alignment: AlignmentDirectional.centerStart,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: s.loadingList && items.isEmpty
                ? const SkeletonList()
                : items.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      tr(
                        s.searchResults != null
                            ? 'Nothing matches that.'
                            : s.showArchived
                            ? 'No archived conversations.'
                            : 'No conversations yet. Ask something to start one.',
                      ),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppTheme.textLight),
                    ),
                  )
                : ListView(
                    children: [
                      for (final g in ['Results', 'Today', 'Yesterday', 'Previous 7 Days', 'Older'])
                        if (groups[g] != null) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
                            child: Text(
                              tr(g).toUpperCase(),
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: AppTheme.textLight),
                            ),
                          ),
                          for (final c in groups[g]!) _historyItem(c, c.id == s.activeId, vm, popOnOpen),
                        ],
                    ],
                  ),
          ),
          Divider(height: 1, color: AppTheme.borderGrey),
          TextButton.icon(
            onPressed: vm.toggleArchived,
            icon: Icon(s.showArchived ? Icons.chat_bubble_outline : Icons.archive_outlined, size: 18),
            label: Text(tr(s.showArchived ? 'Back to conversations' : 'Archived conversations')),
          ),
        ],
      ),
    );
  }

  Widget _historyItem(ConversationSummary c, bool selected, ChatViewModel vm, bool popOnOpen) => Material(
    color: selected ? AppTheme.secondaryBlue : Colors.transparent,
    child: InkWell(
      onTap: () {
        vm.open(c.id);
        if (popOnOpen) Navigator.pop(context);
      },
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: selected ? FontWeight.bold : FontWeight.w600, color: AppTheme.textDark, fontSize: 14),
                  ),
                  if ((c.match ?? c.preview).isNotEmpty)
                    Text(
                      c.match ?? c.preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: AppTheme.textLight),
                    ),
                ],
              ),
            ),
            _convMenu(c.id, c.title, vm, archived: c.archived),
          ],
        ),
      ),
    ),
  );

  Widget _convMenu(int id, String title, ChatViewModel vm, {bool archived = false}) => PopupMenuButton<String>(
    tooltip: tr('More'),
    icon: Icon(Icons.more_vert, size: 18, color: AppTheme.textLight),
    onSelected: (v) async {
      if (v == 'rename') {
        final name = await _askText(tr('Rename conversation'), title);
        if (name != null && name.trim().isNotEmpty) {
          final err = await vm.rename(id, name.trim());
          if (err != null && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
        }
      } else if (v == 'archive') {
        await vm.setArchived(id, !archived);
      } else if (v == 'delete') {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('Delete conversation?')),
            content: Text(tr('It disappears from this PC and your phone.')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('Delete'), style: const TextStyle(color: Colors.red)),
              ),
            ],
          ),
        );
        if (ok == true) await vm.delete(id);
      }
    },
    itemBuilder: (_) => [
      PopupMenuItem(value: 'rename', child: Text(tr('Rename'))),
      PopupMenuItem(value: 'archive', child: Text(tr(archived ? 'Unarchive' : 'Archive'))),
      PopupMenuItem(
        value: 'delete',
        child: Text(tr('Delete'), style: const TextStyle(color: Colors.red)),
      ),
    ],
  );

  Future<String?> _askText(String title, String initial) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, maxLength: 80, onSubmitted: (v) => Navigator.pop(ctx, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(tr('Save'))),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- messages

  /// Example requests on an empty chat. They are sent in English: the planner understands English best.
  static const _suggestions = ['Open VS Code', 'Open YouTube', 'Take a screenshot', 'Show system info', 'Find my CV'];

  Widget _empty() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(30),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Image.asset('assets/images/applogo.png', width: 56, height: 56, errorBuilder: (c, e, s) => const Icon(Icons.memory, color: AppTheme.primaryBlue, size: 56)),
          const SizedBox(height: 16),
          Text(
            tr('What should I do on this PC?'),
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppTheme.textDark),
          ),
          const SizedBox(height: 8),
          Text(
            tr('Ask in your own words. Follow-ups like "open it" or "run it again" work too.'),
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textLight),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [for (final q in _suggestions) ActionChip(label: Text(tr(q)), onPressed: () => _send(q))],
          ),
        ],
      ),
    ),
  );

  String _clock(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  Widget _message(ChatMessage m) {
    if (m.isUser) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: AppTheme.secondaryBlue, borderRadius: BorderRadius.circular(12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SelectableText(m.text, style: TextStyle(color: AppTheme.textDark)),
                  const SizedBox(height: 4),
                  Text(_clock(m.time), style: TextStyle(fontSize: 10, color: AppTheme.textLight)),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Image.asset('assets/images/applogo.png', width: 28, height: 28, errorBuilder: (c, e, s) => const Icon(Icons.memory, color: AppTheme.primaryBlue, size: 28)),
          const SizedBox(width: 10),
          Flexible(
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 620), child: m.isTask ? _taskCard(m) : _textBubble(m)),
          ),
        ],
      ),
    );
  }

  Widget _textBubble(ChatMessage m) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppTheme.backgroundWhite,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppTheme.borderGrey),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ChatMarkdown(m.text, color: AppTheme.textDark, copyLabel: tr('Copy'), copiedLabel: tr('Copied')),
        if (m.options.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final o in m.options)
                OutlinedButton(
                  onPressed: m.answered ? null : () => _send(o),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10)),
                  child: Text(o, style: const TextStyle(fontSize: 13)),
                ),
            ],
          ),
          if (!m.answered) ...[const SizedBox(height: 6), Text(tr('Tip: say "always ..." to make it the default.'), style: TextStyle(fontSize: 11, color: AppTheme.textLight))],
        ],
        const SizedBox(height: 4),
        Text(_clock(m.time), style: TextStyle(fontSize: 10, color: AppTheme.textLight)),
      ],
    ),
  );

  Widget _taskCard(ChatMessage m) {
    final status = (m.taskStatus ?? 'pending').toLowerCase();
    final color = switch (status) {
      'completed' => AppTheme.successGreen,
      'failed' || 'denied' || 'cancelled' => AppTheme.errorRed,
      'awaiting_permission' || 'waiting_for_device' => Colors.orange,
      _ => AppTheme.accent,
    };
    final done = {'completed', 'failed', 'denied', 'cancelled'}.contains(status);
    final output = (m.taskOutput ?? '').trim();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AnimatedStatusIcon(kind: statusKindOf(status), size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  m.text,
                  style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
                child: Text(
                  tr(taskStatusLabel(status)),
                  style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          if (!done && (m.progress ?? '').isNotEmpty) ...[const SizedBox(height: 6), Text(tr(m.progress!), style: TextStyle(fontSize: 12, color: AppTheme.textLight))],
          if (status == 'awaiting_permission') ...[const SizedBox(height: 6), Text(tr('Approve or deny it in the window that opened.'), style: TextStyle(fontSize: 12, color: AppTheme.textLight))],
          if (done && output.isNotEmpty && output != 'Done.') ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: AppTheme.canvas, borderRadius: BorderRadius.circular(8)),
              constraints: const BoxConstraints(maxHeight: 220),
              child: SingleChildScrollView(
                child: SelectableText(
                  output,
                  style: TextStyle(fontSize: 12.5, color: AppTheme.textDark, fontFamily: 'Consolas'),
                ),
              ),
            ),
          ],
          if (m.fileId != null) ...[const SizedBox(height: 10), _file(m.fileId!, m.fileName ?? 'file', m.isImage)],
          const SizedBox(height: 6),
          Text(_clock(m.time), style: TextStyle(fontSize: 10, color: AppTheme.textLight)),
        ],
      ),
    );
  }

  Widget _file(String id, String name, bool image) {
    Future<void> open() async {
      try {
        await TaskFiles.saveAndOpen(id, name);
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr(e.toString()))));
      }
    }

    final button = OutlinedButton.icon(onPressed: open, icon: const Icon(Icons.open_in_new, size: 16), label: Text(trf('Open {name}', {'name': name})));
    if (!image) return button;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FutureBuilder<Uint8List?>(
          future: TaskFiles.bytes(id),
          builder: (_, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
            }
            if (snap.data == null) return Text(tr('The screenshot is no longer on the server.'), style: TextStyle(color: AppTheme.textLight, fontSize: 12));
            return InkWell(
              onTap: open,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(snap.data!, height: 260, fit: BoxFit.contain),
              ),
            );
          },
        ),
        const SizedBox(height: 6),
        button,
      ],
    );
  }

  // ---------------------------------------------------------------- composer

  Widget _composer(ChatState s) {
    final running = ref.read(chatViewModelProvider.notifier).runningTask;
    return Container(
      padding: const EdgeInsets.all(16),
      color: AppTheme.backgroundWhite,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            // Enter sends; Shift+Enter starts a new line
            child: CallbackShortcuts(
              bindings: {const SingleActivator(LogicalKeyboardKey.enter): _send, const SingleActivator(LogicalKeyboardKey.numpadEnter): _send},
              child: TextField(
                controller: _input,
                minLines: 1,
                maxLines: 8,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  helperText: tr('Enter to send · Shift+Enter for a new line'),
                  helperStyle: TextStyle(fontSize: 10, color: AppTheme.textLight),
                  hintText: tr(_listening ? 'Listening… speak now' : 'Ask NeuroDesk to do something on this PC…'),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide(color: AppTheme.borderGrey),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide(color: AppTheme.borderGrey),
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (running != null)
            IconButton(
              tooltip: tr('Stop the running task'),
              icon: Icon(Icons.stop_circle_outlined, color: AppTheme.errorRed),
              onPressed: () => ref.read(chatViewModelProvider.notifier).cancelTask(running.commandId!),
            ),
          IconButton(
            tooltip: tr(_listening ? 'Stop listening' : 'Speak instead of typing'),
            icon: Icon(_listening ? Icons.mic : Icons.mic_none, color: _listening ? AppTheme.errorRed : AppTheme.textLight),
            onPressed: _dictate,
          ),
          Shimmer(
            active: s.sending,
            child: Container(
            decoration: BoxDecoration(gradient: AppTheme.brandGradient, shape: BoxShape.circle, boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.35), blurRadius: 12, offset: const Offset(0, 4))]),
            child: IconButton(
              tooltip: tr('Send'),
              icon: s.sending ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2)) : const Icon(Icons.send, color: Colors.white, size: 18),
              onPressed: s.sending ? null : _send,
            ),
          )),
        ],
      ),
    );
  }
}
