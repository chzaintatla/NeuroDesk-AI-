import 'dart:async';
import 'package:flutter/material.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/profile/views/settings_screens.dart';
import 'package:neurodesk/core/i18n.dart';

/// The chat history: search, new conversation, and every saved conversation grouped by day.
class ConversationDrawer extends ConsumerStatefulWidget {
  const ConversationDrawer({super.key});

  @override
  ConsumerState<ConversationDrawer> createState() => _ConversationDrawerState();
}

class _ConversationDrawerState extends ConsumerState<ConversationDrawer> {
  final _search = TextEditingController();
  Timer? _debounce;
  List<Conversation>? _results; // null = not searching
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(conversationControllerProvider.notifier).refreshList());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearch(String q) {
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() {
        _results = null;
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      try {
        final r = await ref.read(conversationControllerProvider.notifier).search(q);
        if (mounted && _search.text.trim() == q.trim()) setState(() => _results = r);
      } catch (_) {
        if (mounted) setState(() => _results = const []);
      } finally {
        if (mounted) setState(() => _searching = false);
      }
    });
  }

  void _open(Conversation c) {
    Navigator.of(context).pop();
    ref.read(conversationControllerProvider.notifier).open(c.id);
  }

  Future<void> _rename(Conversation c) async {
    final controller = TextEditingController(text: c.title);
    final title = await AppSheet.dialog<String>(context, builder: (ctx) => AlertDialog(
        title: Text(tr('Rename conversation')),
        content: TextField(controller: controller, autofocus: true, maxLength: 80, textCapitalization: TextCapitalization.sentences, onSubmitted: (v) => Navigator.pop(ctx, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, controller.text), child: Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text(tr('Save')))),
        ],
      ),
    );
    if (title == null || title.trim().isEmpty || title.trim() == c.title || !mounted) return;
    final ok = await ref.read(conversationControllerProvider.notifier).rename(c.id, title.trim());
    if (mounted && !ok) showStatusSnackBar(context, tr('Could not rename it. Check your connection.'), kind: StatusKind.failed);
  }

  Future<void> _delete(Conversation c) async {
    final sure = await AppSheet.dialog<bool>(context, builder: (ctx) => AlertDialog(
        title: Text(tr('Delete conversation?')),
        content: Text('"${c.title}" will be removed from your history.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text(tr('Delete')))),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final ok = await ref.read(conversationControllerProvider.notifier).delete(c.id);
    if (!mounted) return;
    if (!ok) showStatusSnackBar(context, tr('Could not delete it. Check your connection.'), kind: StatusKind.failed);
    if (ok && _results != null) setState(() => _results = _results!.where((x) => x.id != c.id).toList());
  }

  void _menu(Conversation c) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
            const SizedBox(height: 14),
            Text(tr(c.title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
            const SizedBox(height: 6),
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.edit_outlined), title: Text(tr('Rename')), onTap: () { Navigator.pop(ctx); _rename(c); }),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(c.isArchived ? Icons.unarchive_outlined : Icons.archive_outlined),
              title: Text(tr(c.isArchived ? 'Unarchive' : 'Archive')),
              onTap: () async {
                Navigator.pop(ctx);
                final ok = await ref.read(conversationControllerProvider.notifier).setArchived(c.id, !c.isArchived);
                if (mounted && !ok) showStatusSnackBar(context, tr('Could not do that. Check your connection.'), kind: StatusKind.failed);
              },
            ),
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.delete_outline, color: Colors.red), title: Text(tr('Delete'), style: TextStyle(color: Colors.red)), onTap: () { Navigator.pop(ctx); _delete(c); }),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final cs = ref.watch(conversationControllerProvider);
    final width = MediaQuery.of(context).size.width;

    final items = _results ?? cs.items;
    final groups = <String, List<Conversation>>{};
    if (_results == null) {
      for (final c in items) {
        groups.putIfAbsent(groupOf(c.lastMessageAt), () => []).add(c);
      }
    }

    Widget tile(Conversation c) {
      final active = c.id == cs.activeId;
      final sub = c.match ?? c.preview;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: active ? AppTheme.primaryBlue.withValues(alpha: dark ? 0.28 : 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _open(c),
            onLongPress: () => _menu(c),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
              child: Row(children: [
                Icon(active ? Icons.chat_bubble : Icons.chat_bubble_outline, size: 20, color: active ? accentOf(context) : AppTheme.textLight),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(tr(c.title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15.5, fontWeight: active ? FontWeight.w800 : FontWeight.w600, color: active ? accentOf(context) : AppTheme.textDark)),
                    if (sub.isNotEmpty) Text(tr(sub), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
                  ]),
                ),
                IconButton(icon: Icon(Icons.more_horiz, color: AppTheme.textLight, size: 20), tooltip: tr('More'), onPressed: () => _menu(c)),
              ]),
            ),
          ),
        ),
      );
    }

    // A solid surface of the app's own colour: with a transparent one the chat showed through and only the shadow of the drawer was left.
    return Drawer(
      width: width * 0.86 > 360 ? 360 : width * 0.86,
      backgroundColor: dark ? const Color(0xFF14123A) : Colors.white,
      elevation: 16,
      shadowColor: Colors.black54,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(28))),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 10, 6),
              child: Row(children: [
                const RobotAvatar(size: 34),
                const SizedBox(width: 10),
                Expanded(child: Text(tr('Conversations'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                IconButton(
                  tooltip: tr('New conversation'),
                  icon: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(12)),
                    child: const Icon(Icons.add, color: Colors.white, size: 22),
                  ),
                  onPressed: () {
                    Navigator.of(context).pop();
                    ref.read(conversationControllerProvider.notifier).startNew();
                  },
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
              child: TextField(
                controller: _search,
                onChanged: _onSearch,
                style: TextStyle(color: AppTheme.textDark),
                decoration: InputDecoration(
                  hintText: tr('Search conversations'),
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _search.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () { _search.clear(); _onSearch(''); }),
                  fillColor: AppTheme.fill,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                ),
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => ref.read(conversationControllerProvider.notifier).refreshList(),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
                  children: [
                    if (_searching) const Padding(padding: EdgeInsets.all(16), child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)))),
                    if (!_searching && _results != null && _results!.isEmpty)
                      Padding(padding: const EdgeInsets.all(24), child: Center(child: Text(tr('Nothing found'), style: TextStyle(color: AppTheme.textLight)))),
                    if (_results != null) ...[for (final c in _results!) tile(c)] else ...[
                      if (cs.loadingList && items.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
                      if (cs.error != null && items.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(children: [
                            Text(tr(cs.error!), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
                            TextButton(onPressed: () => ref.read(conversationControllerProvider.notifier).refreshList(), child: Text(tr('Try again'))),
                          ]),
                        ),
                      if (!cs.loadingList && cs.error == null && items.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(children: [
                            Icon(Icons.forum_outlined, size: 42, color: AppTheme.textLight),
                            const SizedBox(height: 10),
                            Text(tr(cs.showArchived ? 'No archived conversations.' : 'No conversations yet.\nSend a message to start one.'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight, height: 1.4)),
                          ]),
                        ),
                      for (final g in groups.entries) ...[
                        Padding(padding: const EdgeInsets.fromLTRB(14, 14, 14, 6), child: Text(g.key.toUpperCase(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: AppTheme.textLight))),
                        for (final c in g.value) tile(c),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            Divider(height: 1, color: AppTheme.border),
            SwitchListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              title: Text(tr('Show archived'), style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w600)),
              value: cs.showArchived,
              onChanged: (v) => ref.read(conversationControllerProvider.notifier).setShowArchived(v),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Row(children: [
                Expanded(
                  child: TextButton.icon(
                    icon: const Icon(Icons.settings_outlined),
                    label: Text(tr('Settings')),
                    onPressed: () {
                      Navigator.of(context).pop();
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
                    },
                  ),
                ),
                Expanded(
                  child: TextButton.icon(
                    icon: const Icon(Icons.person_outline),
                    label: Text(tr('Profile')),
                    onPressed: () {
                      Navigator.of(context).pop();
                      ref.read(mainTabProvider.notifier).go(MainTab.profile);
                    },
                  ),
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}
