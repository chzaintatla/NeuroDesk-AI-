import 'package:flutter/material.dart';
import 'package:neurodesk/core/widgets/approval_card.dart';
import 'package:neurodesk/core/network/task_origin.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/files/file_ops.dart';
import 'package:neurodesk/features/files/file_viewer_screen.dart' show iconForFile;
import 'package:neurodesk/core/i18n.dart';

export 'package:neurodesk/features/files/file_ops.dart' show humanSize;

/// The button the server adds to "which folder?" (dev_chat.BROWSE): it opens [PcFilesScreen] as a folder picker.
const kBrowsePcFolder = 'Browse folders on my PC';

/// File Management for the paired PC: its real drives and folders (read by the PC's NeuroDesk agent), search,
/// selecting one or several items, and the actions that fit them. Sending and zipping go into the open chat
/// (or a new one) and the app switches to it, so the result is saved there.
///
/// With [pickFolder] it is a folder picker instead: only folders show, there is no search or file actions, and "Use this folder"
/// closes the screen with the folder's path (the chat uses it to say which project to open).
class PcFilesScreen extends ConsumerStatefulWidget {
  const PcFilesScreen({super.key, this.pickFolder = false});

  final bool pickFolder;

  @override
  ConsumerState<PcFilesScreen> createState() => _PcFilesScreenState();
}

class _PcFilesScreenState extends ConsumerState<PcFilesScreen> with TaskOriginScreen<PcFilesScreen> {
  @override
  String get originSurface => 'file_manager';
  @override
  String get originRoute => 'tools/file_manager';

  final List<String> _stack = []; // empty = This PC
  List<Map<String, dynamic>> _drives = [];
  List<Map<String, dynamic>> _places = [];
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>>? _results;
  bool _complete = true;
  final _selected = <String>{};
  bool _loading = false;
  bool _waitingApproval = false;
  String? _error;
  String? _busy;
  String _sort = 'name';
  final _search = TextEditingController();
  bool _searchFolders = false;

  String? get _current => _stack.isEmpty ? null : _stack.last;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open(null));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _open(String? path, {bool push = true}) async {
    setState(() {
      _loading = true;
      _error = null;
      _results = null;
      _selected.clear();
      _waitingApproval = false;
    });
    try {
      if (path == null) {
        final r = await FileOps.run('list_drives', {}, onWaitingForApproval: _approval);
        _drives = (r['drives'] as List).cast<Map<String, dynamic>>();
        _places = (r['places'] as List).cast<Map<String, dynamic>>();
        _stack.clear();
      } else {
        final r = await FileOps.run('list_directory', {'path': path, 'sort': _sort, 'descending': _sort != 'name'}, onWaitingForApproval: _approval);
        _items = (r['items'] as List).cast<Map<String, dynamic>>();
        final real = r['path'] as String? ?? path;
        if (push && (_stack.isEmpty || _stack.last != real)) _stack.add(real);
      }
    } on FileOpError catch (e) {
      _error = e.message;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _approval() {
    if (mounted && !_waitingApproval) setState(() => _waitingApproval = true);
  }

  Future<void> _runSearch() async {
    final q = _search.text.trim();
    if (q.length < 2) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _selected.clear();
    });
    try {
      final r = await FileOps.run(_searchFolders ? 'search_folders' : 'search', {'root': _current ?? '~', 'name': q, 'max': 100},
          timeout: const Duration(minutes: 2), onWaitingForApproval: _approval);
      _results = (r['results'] as List).cast<Map<String, dynamic>>();
      _complete = r['complete'] == true;
    } on FileOpError catch (e) {
      _error = e.message;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _back() {
    if (_selected.isNotEmpty) {
      setState(_selected.clear);
      return;
    }
    if (_results != null) {
      setState(() => _results = null);
      return;
    }
    if (_stack.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    _stack.removeLast();
    _open(_current, push: false);
  }

  // ---------------------------------------------------------------- actions

  Future<void> _do(String busy, Future<void> Function() body) async {
    setState(() => _busy = busy);
    try {
      await body();
    } on FileOpError catch (e) {
      if (mounted) showStatusSnackBar(context, tr(e.message), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// Sends files (or folders, as ZIPs) into the open chat and shows that chat.
  Future<void> _send(List<Map<String, dynamic>> items) => _do(tr('Sending to the chat…'), () async {
        final convs = ref.read(conversationControllerProvider.notifier);
        final conv = await convs.ensureActive();
        for (final it in items) {
          await FileOps.run('send', {'path': it['path']}, conversationId: conv, timeout: const Duration(minutes: 20), onWaitingForApproval: _approval);
        }
        if (!mounted) return;
        await ref.read(chatViewModelProvider.notifier).loadConversation(conv);
        if (!mounted) return;
        ref.read(mainTabProvider.notifier).go(MainTab.chat);
        Navigator.of(context).popUntil((r) => r.isFirst);
      });

  Future<void> _change(String op, Map<String, dynamic> args, String busy, String done) => _do(busy, () async {
        await FileOps.run(op, args, timeout: const Duration(minutes: 20), onWaitingForApproval: _approval);
        if (mounted) showStatusSnackBar(context, tr(done));
        await _open(_current, push: false);
      });

  Future<String?> _ask(String title, String initial) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(tr('OK'))),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(List<Map<String, dynamic>> items) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(items.length == 1 ? 'Delete this item?' : 'Delete these items?')),
        content: Text([for (final i in items.take(5)) '• ${i['name']}', if (items.length > 5) '…', '',
          tr('They go to the Recycle Bin on your PC, so they can be restored there. Folders go with everything inside them.')].join('\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white), onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Delete'))),
        ],
      ),
    );
    if (ok != true) return;
    await _do(tr('Deleting…'), () async {
      for (final it in items) {
        await FileOps.run('delete', {'path': it['path']}, onWaitingForApproval: _approval);
      }
      await _open(_current, push: false);
    });
  }

  void _actions(List<Map<String, dynamic>> items, {bool allowSelect = false}) {
    final one = items.length == 1 ? items.first : null;
    final folder = one?['kind'] == 'folder';
    final allFiles = items.every((i) => i['kind'] == 'file');
    Widget tile(IconData icon, String label, VoidCallback onTap, {String? sub, bool danger = false}) => ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(icon, color: danger ? Colors.red : null),
          title: Text(tr(label), style: danger ? const TextStyle(color: Colors.red) : null),
          subtitle: sub == null ? null : Text(tr(sub)),
          onTap: () {
            Navigator.pop(context);
            onTap();
          },
        );
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
            const SizedBox(height: 14),
            Text(one != null ? '${one['name']}' : trf('{n} selected', {'n': '${items.length}'}), maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
            if (one != null) Text('${one['path']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
            const SizedBox(height: 8),
            if (one != null && folder) tile(Icons.folder_open, 'Open', () => _open(one['path'] as String)),
            if (one != null && folder) tile(Icons.folder_zip_outlined, 'Send as ZIP', () => _send([one]), sub: 'Zipped on the PC, checked, then sent to the chat'),
            if (allFiles) tile(Icons.send_rounded, items.length == 1 ? 'Send in chat' : 'Send all in chat', () => _send(items), sub: 'Up to 100 MB each'),
            if (one != null && folder) tile(Icons.archive_outlined, 'Zip on the PC', () async {
              final name = await _ask(tr('ZIP name'), '${one['name']}.zip');
              if (name != null) await _change('zip', {'path': one['path'], 'destination': _current, 'name': name}, tr('Making the ZIP…'), 'ZIP made and checked.');
            }),
            if (one != null && !folder && '${one['ext']}' == '.zip') tile(Icons.unarchive_outlined, 'Extract', () => _change('extract', {'path': one['path']}, tr('Extracting…'), 'Extracted.')),
            if (one != null) tile(Icons.launch, 'Open on the PC', () => _do(tr('Opening…'), () => FileOps.run('open', {'path': one['path']}, onWaitingForApproval: _approval))),
            if (one != null) tile(Icons.drive_file_rename_outline, 'Rename', () async {
              final name = await _ask(tr('New name'), '${one['name']}');
              if (name != null && name.trim().isNotEmpty && name != one['name']) await _change('rename', {'path': one['path'], 'name': name.trim()}, tr('Renaming…'), 'Renamed.');
            }),
            if (one != null) tile(Icons.file_copy_outlined, 'Copy to…', () async {
              final dest = await _ask(tr('Copy to folder (full path)'), _current ?? '');
              if (dest != null && dest.trim().isNotEmpty) await _change('copy', {'source': one['path'], 'destination': dest.trim()}, tr('Copying…'), 'Copied.');
            }),
            if (one != null) tile(Icons.drive_file_move_outline, 'Move to…', () async {
              final dest = await _ask(tr('Move to folder (full path)'), _current ?? '');
              if (dest != null && dest.trim().isNotEmpty) await _change('move', {'source': one['path'], 'destination': dest.trim()}, tr('Moving…'), 'Moved.');
            }),
            tile(Icons.copy, items.length == 1 ? 'Copy path' : 'Copy paths', () {
              Clipboard.setData(ClipboardData(text: items.map((i) => i['path']).join('\n')));
              showStatusSnackBar(context, tr('Copied.'));
            }),
            if (allowSelect && one != null) tile(Icons.checklist_rounded, 'Select', () => setState(() => _selected.add(one['path'] as String)), sub: 'Pick more items to act on together'),
            tile(Icons.delete_outline, 'Delete', () => _confirmDelete(items), danger: true),
          ]),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- building

  Widget _driveTile(Map<String, dynamic> d, int i) {
    final available = d['available'] == true;
    final total = d['total'] as num?;
    final free = d['free'] as num?;
    final used = total == null || free == null || total == 0 ? null : ((total - free) / total).clamp(0.0, 1.0).toDouble();
    final label = '${(d['label'] as String?)?.isNotEmpty == true ? d['label'] : tr('Local Disk')} (${d['letter']})';
    // the bar turns amber above 80% and red above 90%
    final bar = used == null
        ? kBrandGradient
        : used > 0.9
            ? const LinearGradient(colors: NeuroColors.danger)
            : used > 0.8
                ? const LinearGradient(colors: NeuroColors.amber)
                : const LinearGradient(colors: [Color(0xFF22D3EE), Color(0xFF7C3AED)]);
    return FadeSlideIn.stagger(
      key: ValueKey('drive${d['path']}'),
      index: i,
      step: const Duration(milliseconds: 40),
      offset: const Offset(0, 12),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: GlassCard(
          blur: false,
          onTap: available ? () => _open(d['path'] as String) : null,
          child: Row(children: [
            IconTile(icon: d['type'] == 'removable' ? Icons.usb_rounded : Icons.storage_rounded, colors: d['type'] == 'removable' ? NeuroColors.apps : NeuroColors.files, size: 44),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5, color: NeuroColors.title(context)))),
                  if (used != null) Text('${(used * 100).round()}%', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: used > 0.9 ? const Color(0xFFDC2626) : (used > 0.8 ? const Color(0xFFD97706) : NeuroColors.accent(context)))),
                ]),
                const SizedBox(height: 8),
                if (used != null) ...[
                  Container(
                    height: 6,
                    decoration: BoxDecoration(color: NeuroColors.border(context), borderRadius: BorderRadius.circular(3)),
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: used,
                      child: Container(decoration: BoxDecoration(gradient: bar, borderRadius: BorderRadius.circular(3))),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(trf('{free} free of {total}', {'free': humanSize(free), 'total': humanSize(total)}), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
                ] else
                  Text(tr('Not available'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  /// Coloured tile per file type.
  static List<Color> _typeColors(String name, bool folder) {
    if (folder) return NeuroColors.amber;
    final n = name.toLowerCase();
    if (RegExp(r'\.(png|jpe?g|gif|webp|bmp|heic|svg)$').hasMatch(n)) return const [Color(0xFFF472B6), Color(0xFFDB2777)];
    if (RegExp(r'\.(mp4|mkv|mov|avi|webm|mp3|wav|flac|m4a)$').hasMatch(n)) return const [Color(0xFFA78BFA), Color(0xFF7C3AED)];
    if (RegExp(r'\.pdf$').hasMatch(n)) return NeuroColors.danger;
    if (RegExp(r'\.(xlsx?|csv)$').hasMatch(n)) return NeuroColors.files;
    if (RegExp(r'\.(zip|rar|7z|tar|gz)$').hasMatch(n)) return const [Color(0xFF94A3B8), Color(0xFF475569)];
    if (RegExp(r'\.(dart|py|js|ts|java|cs|cpp|c|html|css|json)$').hasMatch(n)) return NeuroColors.screen;
    return NeuroColors.web;
  }

  Widget _itemTile(Map<String, dynamic> e, int i) {
    final folder = e['kind'] == 'folder';
    final path = e['path'] as String;
    final selected = _selected.contains(path);
    final sub = folder
        ? (_results != null ? path : '${e['modified'] ?? ''}'.replaceFirst('T', ' '))
        : [humanSize(e['size'] as num?), '${e['modified'] ?? ''}'.replaceFirst('T', ' '), if (_results != null) path].where((x) => x.isNotEmpty).join(' · ');
    return Padding(
      key: ValueKey(path),
      padding: const EdgeInsets.only(bottom: 8),
      child: GlassCard(
        blur: false,
        radius: 16,
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        color: selected ? NeuroColors.accent(context).withValues(alpha: 0.14) : null,
        borderColor: selected ? NeuroColors.accent(context).withValues(alpha: 0.5) : null,
        onTap: () {
          if (_selected.isNotEmpty) {
            setState(() => selected ? _selected.remove(path) : _selected.add(path));
          } else if (folder) {
            _open(path);
          } else {
            _actions([e]);
          }
        },
        // long-press: the actions for this item (select more from the sheet's "Select" or the checkboxes)
        onLongPress: widget.pickFolder ? null : () => _selected.isNotEmpty ? setState(() => selected ? _selected.remove(path) : _selected.add(path)) : _actions([e], allowSelect: true),
        child: Row(children: [
          if (_selected.isNotEmpty)
            Checkbox(value: selected, onChanged: (v) => setState(() => v == true ? _selected.add(path) : _selected.remove(path)))
          else
            IconTile(icon: folder ? Icons.folder_rounded : iconForFile('${e['name']}'), colors: _typeColors('${e['name']}', folder), size: 42),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${e['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: NeuroColors.title(context))),
              if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
            ]),
          ),
          if (_selected.isEmpty)
            folder
                ? Padding(padding: const EdgeInsets.only(right: 8), child: Icon(Icons.chevron_right_rounded, color: NeuroColors.muted(context)))
                : IconButton(icon: Icon(Icons.more_vert, color: NeuroColors.accent(context)), tooltip: tr('Actions'), onPressed: () => _actions([e])),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.pickFolder ? _items.where((i) => i['kind'] == 'folder').toList() : (_results ?? _items);
    final crumbs = <(String, int)>[(tr('This PC'), -1), for (var i = 0; i < _stack.length; i++) (_stack[i].split('\\').where((x) => x.isNotEmpty).last, i)];
    final selectedItems = list.where((i) => _selected.contains(i['path'])).toList();
    final iconColor = NeuroColors.title(context);
    return PopScope(
      canPop: _stack.isEmpty && _results == null && _selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: NeuroScaffold(
        title: widget.pickFolder ? tr('Choose a folder') : (_selected.isEmpty ? tr('File Management') : trf('{n} selected', {'n': '${_selected.length}'})),
        backIcon: _selected.isEmpty ? Icons.arrow_back_rounded : Icons.close_rounded,
        onBack: _back,
        leadingTile: _selected.isEmpty ? const IconTile(icon: Icons.folder_rounded, colors: NeuroColors.files) : null,
        actions: [
          if (_selected.isNotEmpty) ...[
            IconButton(tooltip: tr('Select all'), icon: Icon(Icons.select_all, color: iconColor), onPressed: () => setState(() => _selected.addAll(list.map((i) => i['path'] as String)))),
            IconButton(tooltip: tr('Actions'), icon: Icon(Icons.more_horiz, color: iconColor), onPressed: () => _actions(selectedItems)),
          ] else ...[
            if (_current != null)
              PopupMenuButton<String>(
                tooltip: tr('Sort'),
                icon: Icon(Icons.sort_rounded, color: iconColor),
                onSelected: (v) {
                  setState(() => _sort = v);
                  _open(_current, push: false);
                },
                itemBuilder: (_) => [for (final s in const ['name', 'type', 'size', 'modified']) CheckedPopupMenuItem(value: s, checked: _sort == s, child: Text(tr('Sort: $s')))],
              ),
            IconButton(tooltip: tr('Refresh'), icon: Icon(Icons.refresh_rounded, color: iconColor), onPressed: _loading ? null : () => _open(_current, push: false)),
          ],
        ],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const PendingApprovalsBanner(surface: 'file_manager'), // questions for tasks started on this screen
          if (!widget.pickFolder) Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
            child: GlassSearchField(
              controller: _search,
              onSubmitted: (_) => _runSearch(),
              hint: tr(_current == null ? (_searchFolders ? 'Search folders on your PC' : 'Search files on your PC') : (_searchFolders ? 'Search folders in this folder' : 'Search files in this folder')),
              trailing: IconButton(tooltip: tr('Search'), icon: Icon(Icons.arrow_forward_rounded, color: NeuroColors.accent(context)), onPressed: _runSearch),
            ),
          ),
          if (!widget.pickFolder) Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(children: [
              SizedBox(
                width: 220,
                child: SegmentedPill<bool>(height: 40, options: const [(false, 'Files'), (true, 'Folders')], selected: _searchFolders, onChanged: (v) => setState(() => _searchFolders = v)),
              ),
              const Spacer(),
              if (_results != null) TextButton(onPressed: () => setState(() => _results = null), child: Text(tr('Back to folders'))),
            ]),
          ),
          if (_results == null && _stack.isNotEmpty)
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
                itemCount: crumbs.length,
                separatorBuilder: (_, _) => Icon(Icons.chevron_right_rounded, size: 18, color: NeuroColors.muted(context)),
                itemBuilder: (_, i) => TextButton(
                  onPressed: i == crumbs.length - 1 || _loading
                      ? null
                      : () {
                          final keep = crumbs[i].$2;
                          setState(() => _stack.removeRange(keep + 1, _stack.length));
                          _open(_current, push: false);
                        },
                  child: Text(crumbs[i].$1, style: TextStyle(fontWeight: i == crumbs.length - 1 ? FontWeight.w700 : FontWeight.w500, color: i == crumbs.length - 1 ? NeuroColors.title(context) : null)),
                ),
              ),
            ),
          if (_busy != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Row(children: [
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 10),
                Expanded(child: Text(_waitingApproval ? tr('Waiting for your approval…') : _busy!, style: TextStyle(color: NeuroColors.muted(context)))),
              ]),
            ),
          const SizedBox(height: 8),
          Expanded(child: _body(list)),
          if (widget.pickFolder && _current != null)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: ElevatedButton.icon(
                  key: const Key('useThisFolder'),
                  icon: const Icon(Icons.check_rounded),
                  label: Text(trf('Use {name}', {'name': _current!.split('\\').where((x) => x.isNotEmpty).last})),
                  onPressed: () => Navigator.of(context).pop(_current),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _body(List<Map<String, dynamic>> list) {
    if (_loading) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 12),
          Text(tr(_waitingApproval ? 'Waiting for your approval…' : 'Asking your PC...'), style: TextStyle(color: NeuroColors.muted(context))),
        ]),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const IconTile(icon: Icons.cloud_off_rounded, colors: NeuroColors.danger, size: 56),
            const SizedBox(height: 14),
            Text(tr(_error!), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context))),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: () => _open(_current, push: false), child: Text(tr('Try again'))),
          ]),
        ),
      );
    }
    if (_current == null && _results == null) {
      return ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 24), children: [
        if (_drives.isNotEmpty) const SectionTitle('Drives'),
        for (var i = 0; i < _drives.length; i++) _driveTile(_drives[i], i),
        if (_places.isNotEmpty) ...[
          const SizedBox(height: 12),
          const SectionTitle('Folders'),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            crossAxisCount: 2,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 2.3,
            children: [
              for (final (i, p) in _places.indexed)
                FadeSlideIn.stagger(
                  index: i + _drives.length,
                  step: const Duration(milliseconds: 40),
                  offset: const Offset(0, 12),
                  child: GlassCard(
                    blur: false,
                    radius: 16,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    onTap: () => _open(p['path'] as String),
                    child: Row(children: [
                      IconTile(icon: _placeIcon('${p['name']}'), colors: NeuroColors.amber, size: 38),
                      const SizedBox(width: 10),
                      Expanded(child: Text(tr('${p['name']}'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: NeuroColors.title(context)))),
                    ]),
                  ),
                ),
            ],
          ),
        ],
      ]);
    }
    if (list.isEmpty) {
      return Center(child: Text(tr(_results != null ? 'Nothing found.' : 'This folder is empty.'), style: TextStyle(color: NeuroColors.muted(context))));
    }
    return RefreshIndicator(
      onRefresh: () => _open(_current, push: false),
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        itemCount: list.length + (_results != null && !_complete ? 1 : 0),
        itemBuilder: (_, i) => i == list.length
            ? Padding(padding: const EdgeInsets.all(12), child: Text(tr('The search stopped at its limit; there may be more. Search inside a smaller folder.'), style: TextStyle(color: NeuroColors.muted(context))))
            : _itemTile(list[i], i),
      ),
    );
  }

  static IconData _placeIcon(String name) => switch (name.toLowerCase()) {
        'desktop' => Icons.desktop_windows_rounded,
        'documents' => Icons.description_rounded,
        'downloads' => Icons.download_rounded,
        'pictures' => Icons.image_rounded,
        'music' => Icons.music_note_rounded,
        'videos' => Icons.movie_rounded,
        _ => Icons.folder_special_rounded,
      };
}
