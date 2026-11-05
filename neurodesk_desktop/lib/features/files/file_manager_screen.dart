import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'package:flutter/material.dart';
import '../../core/widgets/approval_card.dart';
import 'package:neurodesk_desktop/core/network/task_origin.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme.dart';
import '../../core/i18n.dart';
import '../../core/animations.dart';
import '../chat/viewmodels/chat_viewmodel.dart';
import 'file_ops.dart';

/// File Management: this PC's real drives and folders (read by the NeuroDesk agent, never assumed), with
/// navigation, sorting, search, multi-select and the actions that fit what is selected. Sending and zipping go
/// into the open chat, so the result is saved there.
class FileManagerScreen extends ConsumerStatefulWidget {
  const FileManagerScreen({super.key});

  @override
  ConsumerState<FileManagerScreen> createState() => _FileManagerScreenState();
}

class _FileManagerScreenState extends ConsumerState<FileManagerScreen> with TaskOriginScreen<FileManagerScreen> {
  @override
  String get originSurface => 'file_manager';
  @override
  String get originRoute => '/files';

  List<Map<String, dynamic>> _drives = [];
  List<Map<String, dynamic>> _places = [];
  String? _path; // null = This PC
  List<Map<String, dynamic>> _items = [];
  bool _truncated = false;
  bool _searchResults = false;
  final _back = <String?>[];
  final _forward = <String?>[];
  final _selected = <String>{};
  final _filter = TextEditingController();
  String _sort = 'name';
  bool _desc = false;
  bool _loading = false;
  String? _error;
  String? _busy;

  @override
  void initState() {
    super.initState();
    _go(null, record: false);
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _go(String? path, {bool record = true}) async {
    if (record && path != _path) {
      _back.add(_path);
      _forward.clear();
    }
    setState(() {
      _loading = true;
      _error = null;
      _selected.clear();
      _searchResults = false;
    });
    try {
      if (path == null) {
        final r = await FileOps.run('list_drives', {});
        _drives = (r['drives'] as List).cast<Map<String, dynamic>>();
        _places = (r['places'] as List).cast<Map<String, dynamic>>();
        _items = [];
      } else {
        final r = await FileOps.run('list_directory', {'path': path, 'sort': _sort, 'descending': _desc});
        _items = (r['items'] as List).cast<Map<String, dynamic>>();
        _truncated = r['truncated'] == true;
        path = r['path'] as String? ?? path;
      }
      if (mounted) setState(() => _path = path);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _searchBelow() async {
    final q = _filter.text.trim();
    if (q.isEmpty || _path == null) return;
    setState(() {
      _loading = true;
      _error = null;
      _selected.clear();
    });
    try {
      final r = await FileOps.run('search', {'root': _path, 'name': q, 'max': 200}, timeout: const Duration(seconds: 120));
      final results = (r['results'] as List).cast<Map<String, dynamic>>();
      if (mounted) {
        setState(() {
          _items = results;
          _searchResults = true;
          _truncated = r['complete'] != true;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> get _visible {
    final q = _filter.text.trim().toLowerCase();
    if (q.isEmpty || _searchResults) return _items;
    return _items.where((i) => '${i['name']}'.toLowerCase().contains(q)).toList();
  }

  List<Map<String, dynamic>> get _selectedItems => _items.where((i) => _selected.contains(i['path'])).toList();

  // ---------------------------------------------------------------- actions

  Future<void> _act(String label, Future<void> Function() body) async {
    setState(() => _busy = label);
    try {
      await body();
    } on FileOpError catch (e) {
      if (mounted) showStatusSnackBar(context, tr(e.message), kind: StatusKind.failed);
    } catch (e) {
      if (mounted) showStatusSnackBar(context, '$e', kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _sendToChat(List<Map<String, dynamic>> items) => _act(tr('Sending to the chat…'), () async {
        final chat = ref.read(chatViewModelProvider.notifier);
        final conv = await chat.ensureActive();
        for (final it in items) {
          await FileOps.run('send', {'path': it['path']}, conversationId: conv, timeout: const Duration(minutes: 20));
        }
        if (!mounted) return;
        await chat.open(conv);
        if (mounted) context.go('/chat');
      });

  Future<void> _zipHere(Map<String, dynamic> it) => _act(tr('Making the ZIP…'), () async {
        final name = await _ask(tr('ZIP name'), '${it['name']}.zip');
        if (name == null) return;
        final chat = ref.read(chatViewModelProvider.notifier);
        final conv = await chat.ensureActive();
        final r = await FileOps.run('zip', {'path': it['path'], 'destination': _path, 'name': name}, conversationId: conv, timeout: const Duration(minutes: 20));
        if (!mounted) return;
        final skipped = (r['skipped_count'] as int?) ?? 0;
        showStatusSnackBar(context, trf('Made {zip} ({size}, checked).', {'zip': '${r['zip']}', 'size': formatSize(r['size'] as num?)}) +
            (skipped > 0 ? ' ${trf('{n} file(s) could not be read and were left out.', {'n': '$skipped'})}' : ''));
        await _go(_path, record: false);
      });

  Future<void> _copyOrMove(String op, Map<String, dynamic> it) => _act(tr(op == 'copy' ? 'Copying…' : 'Moving…'), () async {
        final dest = await _ask(tr(op == 'copy' ? 'Copy to folder' : 'Move to folder'), _path ?? '');
        if (dest == null || dest.trim().isEmpty) return;
        await FileOps.run(op, {'source': it['path'], 'destination': dest.trim()}, timeout: const Duration(minutes: 20));
        if (mounted) showStatusSnackBar(context, tr(op == 'copy' ? 'Copied.' : 'Moved.'));
        await _go(_path, record: false);
      });

  Future<void> _rename(Map<String, dynamic> it) => _act(tr('Renaming…'), () async {
        final name = await _ask(tr('New name'), '${it['name']}');
        if (name == null || name.trim().isEmpty || name == it['name']) return;
        await FileOps.run('rename', {'path': it['path'], 'name': name.trim()});
        await _go(_path, record: false);
      });

  Future<void> _delete(List<Map<String, dynamic>> items) async {
    final folders = items.where((i) => i['kind'] == 'folder').length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(items.length == 1 ? 'Delete this item?' : 'Delete these items?')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final i in items.take(8)) Text('• ${i['path']}', style: TextStyle(fontSize: 13, color: AppTheme.textDark)),
          if (items.length > 8) Text(trf('… and {n} more', {'n': '${items.length - 8}'})),
          const SizedBox(height: 12),
          Text(tr(folders > 0
              ? 'Folders are deleted with everything inside them. They go to the Recycle Bin, so they can be restored there.'
              : 'They go to the Recycle Bin, so they can be restored there.')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Delete')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _act(tr('Deleting…'), () async {
      for (final it in items) {
        await FileOps.run('delete', {'path': it['path']});
      }
      await _go(_path, record: false);
    });
  }

  Future<void> _newFolder() => _act(tr('Creating…'), () async {
        final name = await _ask(tr('New folder name'), tr('New folder'));
        if (name == null || name.trim().isEmpty || _path == null) return;
        await FileOps.run('create_folder', {'parent': _path, 'name': name.trim()});
        await _go(_path, record: false);
      });

  Future<void> _details(Map<String, dynamic> it) => _act(tr('Reading details…'), () async {
        final d = await FileOps.run('details', {'path': it['path'], 'folder_size': it['kind'] == 'folder'}, timeout: const Duration(seconds: 60));
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('${d['name']}'),
            content: SelectableText([
              '${tr('Path')}: ${d['path']}',
              if (d['size'] != null) '${tr('Size')}: ${formatSize(d['size'] as num)}',
              if (d['files'] != null) '${tr('Files')}: ${d['files']}',
              if (d['modified'] != null) '${tr('Modified')}: ${'${d['modified']}'.replaceFirst('T', ' ')}',
              if (d['sha256'] != null) 'SHA-256: ${d['sha256']}',
            ].join('\n')),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Close')))],
          ),
        );
      });

  Future<String?> _ask(String title, String initial) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(width: 420, child: TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(tr('OK'))),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- building

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width > 900;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const PendingApprovalsBanner(surface: 'file_manager'),
          Text(tr('File Management'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: AppTheme.textDark)),
          const SizedBox(height: 4),
          Text(tr('The drives and folders on this PC. Select items to send them to the chat, zip, copy, move, rename or delete them.'),
              style: TextStyle(color: AppTheme.textLight)),
          const SizedBox(height: 16),
          _toolbar(),
          const SizedBox(height: 8),
          _breadcrumbs(),
          const SizedBox(height: 8),
          if (_selected.isNotEmpty) _selectionBar(),
          if (_busy != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Row(children: [
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Text(_busy!, style: TextStyle(color: AppTheme.textLight)),
          ])),
          Expanded(
            child: Container(
              decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (wide && _drives.isNotEmpty) SizedBox(width: 230, child: _sidebar()),
                if (wide && _drives.isNotEmpty) VerticalDivider(width: 1, color: AppTheme.borderGrey),
                Expanded(child: _body()),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _toolbar() => Row(children: [
        IconButton(tooltip: tr('Back'), icon: const Icon(Icons.arrow_back), onPressed: _back.isEmpty || _loading ? null : () {
          _forward.add(_path);
          _go(_back.removeLast(), record: false);
        }),
        IconButton(tooltip: tr('Forward'), icon: const Icon(Icons.arrow_forward), onPressed: _forward.isEmpty || _loading ? null : () {
          _back.add(_path);
          _go(_forward.removeLast(), record: false);
        }),
        IconButton(tooltip: tr('Up one level'), icon: const Icon(Icons.arrow_upward), onPressed: _path == null || _loading ? null : () => _go(_parentOf(_path!))),
        IconButton(tooltip: tr('Refresh'), icon: const Icon(Icons.refresh), onPressed: _loading ? null : () => _go(_path, record: false)),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(
            controller: _filter,
            enabled: _path != null,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _searchBelow(),
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: tr(_path == null ? 'Open a drive to search it' : 'Filter this folder · Enter searches inside it'),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ),
        const SizedBox(width: 8),
        if (_path != null) ...[
          DropdownButton<String>(
            value: _sort,
            underline: const SizedBox.shrink(),
            items: [for (final s in const ['name', 'type', 'size', 'modified']) DropdownMenuItem(value: s, child: Text(tr('Sort: $s')))],
            onChanged: (v) {
              setState(() => _sort = v ?? 'name');
              _go(_path, record: false);
            },
          ),
          IconButton(tooltip: tr(_desc ? 'Descending' : 'Ascending'), icon: Icon(_desc ? Icons.arrow_downward : Icons.arrow_upward, size: 18), onPressed: () {
            setState(() => _desc = !_desc);
            _go(_path, record: false);
          }),
          IconButton(tooltip: tr('New folder'), icon: const Icon(Icons.create_new_folder_outlined), onPressed: _busy == null ? _newFolder : null),
        ],
      ]);

  String? _parentOf(String path) {
    final trimmed = path.endsWith('\\') ? path.substring(0, path.length - 1) : path;
    final i = trimmed.lastIndexOf('\\');
    if (i <= 0) return null; // a drive's parent is This PC
    final p = trimmed.substring(0, i);
    return p.length == 2 ? '$p\\' : p;
  }

  Widget _breadcrumbs() {
    final crumbs = <(String, String?)>[(tr('This PC'), null)];
    if (_path != null) {
      final parts = _path!.split('\\').where((p) => p.isNotEmpty).toList();
      var acc = '';
      for (final p in parts) {
        acc = acc.isEmpty ? '$p\\' : (acc.endsWith('\\') ? '$acc$p' : '$acc\\$p');
        crumbs.add((p, acc));
      }
    }
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
      for (var i = 0; i < crumbs.length; i++) ...[
        if (i > 0) Icon(Icons.chevron_right, size: 16, color: AppTheme.textLight),
        TextButton(
          onPressed: i == crumbs.length - 1 && !_searchResults ? null : () => _go(crumbs[i].$2),
          child: Text(crumbs[i].$1, style: TextStyle(fontWeight: i == crumbs.length - 1 ? FontWeight.w700 : FontWeight.w400)),
        ),
      ],
      if (_searchResults) Text('  ${trf('Search results for "{q}"', {'q': _filter.text})}', style: TextStyle(color: AppTheme.textLight)),
    ]);
  }

  Widget _sidebar() => ListView(padding: const EdgeInsets.all(10), children: [
        for (final d in _drives) _driveTile(d, compact: true),
        if (_places.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(8, 14, 8, 6), child: Text(tr('Folders'), style: TextStyle(color: AppTheme.textLight, fontSize: 12))),
        for (final p in _places)
          ListTile(dense: true, leading: const Icon(Icons.folder, color: Color(0xFFF59E0B)), title: Text(tr('${p['name']}')), onTap: () => _go(p['path'] as String)),
      ]);

  Widget _driveTile(Map<String, dynamic> d, {bool compact = false}) {
    final total = (d['total'] as num?)?.toDouble();
    final free = (d['free'] as num?)?.toDouble();
    final available = d['available'] == true;
    final label = '${(d['label'] as String?)?.isNotEmpty == true ? d['label'] : tr('Local Disk')} (${d['letter']})';
    return Card(
      elevation: 0,
      color: AppTheme.canvas,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: available ? () => _go(d['path'] as String) : null,
        child: Padding(
          padding: EdgeInsets.all(compact ? 10 : 16),
          child: Row(children: [
            Icon(d['type'] == 'removable' ? Icons.usb : (d['type'] == 'network' ? Icons.lan : Icons.storage), color: available ? AppTheme.primaryBlue : AppTheme.textLight),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark), maxLines: 1, overflow: TextOverflow.ellipsis),
                if (total != null && free != null) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: total == 0 ? 0 : (total - free) / total, minHeight: 5, borderRadius: BorderRadius.circular(4)),
                  const SizedBox(height: 4),
                  Text(trf('{free} free of {total}', {'free': formatSize(free), 'total': formatSize(total)}), style: TextStyle(fontSize: 11, color: AppTheme.textLight)),
                ] else
                  Text(tr('Not available'), style: TextStyle(fontSize: 11, color: AppTheme.textLight)),
              ]),
            ),
            if (!compact) Icon(Icons.chevron_right, color: AppTheme.textLight),
          ]),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) return const SkeletonList();
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.folder_off_outlined, size: 40, color: AppTheme.textLight),
            const SizedBox(height: 10),
            Text(tr(_error!), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textDark)),
            const SizedBox(height: 10),
            OutlinedButton(onPressed: () => _go(_path, record: false), child: Text(tr('Try again'))),
          ]),
        ),
      );
    }
    if (_path == null) {
      return ListView(padding: const EdgeInsets.all(16), children: [
        Text(tr('This PC'), style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.textDark)),
        const SizedBox(height: 8),
        for (final d in _drives) _driveTile(d),
        if (_places.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(tr('Folders'), style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.textDark)),
          for (final p in _places)
            ListTile(leading: const Icon(Icons.folder, color: Color(0xFFF59E0B)), title: Text(tr('${p['name']}')), subtitle: Text('${p['path']}'), onTap: () => _go(p['path'] as String)),
        ],
      ]);
    }
    final items = _visible;
    if (items.isEmpty) {
      return Center(child: Text(tr(_searchResults ? 'Nothing found.' : (_filter.text.isEmpty ? 'This folder is empty.' : 'Nothing here matches.')), style: TextStyle(color: AppTheme.textLight)));
    }
    final allSelected = items.every((i) => _selected.contains(i['path']));
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 16, 0),
        child: Row(children: [
          Checkbox(
            value: allSelected,
            onChanged: (v) => setState(() => v == true ? _selected.addAll(items.map((i) => i['path'] as String)) : _selected.clear()),
          ),
          Expanded(child: Text(tr('Name'), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textLight))),
          SizedBox(width: 90, child: Text(tr('Size'), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textLight))),
          SizedBox(width: 140, child: Text(tr('Modified'), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textLight))),
        ]),
      ),
      Divider(height: 1, color: AppTheme.borderGrey),
      Expanded(
        child: ListView.builder(
          itemCount: items.length + (_truncated ? 1 : 0),
          itemBuilder: (context, i) {
            if (i == items.length) {
              return Padding(padding: const EdgeInsets.all(12), child: Text(tr('Not everything is shown. Narrow it down with the filter or a search.'), style: TextStyle(color: AppTheme.textLight)));
            }
            return _row(items[i]);
          },
        ),
      ),
    ]);
  }

  Widget _row(Map<String, dynamic> it) {
    final path = it['path'] as String;
    final folder = it['kind'] == 'folder';
    final selected = _selected.contains(path);
    return Material(
      color: selected ? AppTheme.secondaryBlue : Colors.transparent,
      child: InkWell(
        onTap: () => setState(() => selected ? _selected.remove(path) : _selected.add(path)),
        onDoubleTap: folder ? () => _go(path) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 2, 16, 2),
          child: Row(children: [
            Checkbox(value: selected, onChanged: (v) => setState(() => v == true ? _selected.add(path) : _selected.remove(path))),
            Icon(folder ? Icons.folder : _iconFor('${it['ext'] ?? ''}'), color: folder ? const Color(0xFFF59E0B) : AppTheme.textLight, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                folder
                    ? InkWell(onTap: () => _go(path), child: Text('${it['name']}', style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w500)))
                    : Text('${it['name']}', style: TextStyle(color: AppTheme.textDark)),
                if (_searchResults) Text(path, style: TextStyle(fontSize: 11, color: AppTheme.textLight), maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            ),
            SizedBox(width: 90, child: Text(folder ? '' : formatSize(it['size'] as num?), style: TextStyle(color: AppTheme.textLight, fontSize: 13))),
            SizedBox(width: 140, child: Text('${it['modified'] ?? ''}'.replaceFirst('T', ' ').padRight(16).substring(0, 16), style: TextStyle(color: AppTheme.textLight, fontSize: 13))),
          ]),
        ),
      ),
    );
  }

  IconData _iconFor(String ext) => switch (ext) {
        '.pdf' => Icons.picture_as_pdf,
        '.zip' || '.rar' || '.7z' => Icons.archive_outlined,
        '.png' || '.jpg' || '.jpeg' || '.gif' || '.webp' || '.bmp' => Icons.image_outlined,
        '.mp4' || '.mkv' || '.mov' || '.avi' => Icons.movie_outlined,
        '.mp3' || '.wav' => Icons.audiotrack,
        '.doc' || '.docx' || '.txt' || '.md' || '.rtf' => Icons.description_outlined,
        '.xls' || '.xlsx' || '.csv' => Icons.table_chart_outlined,
        _ => Icons.insert_drive_file_outlined,
      };

  Widget _selectionBar() {
    final items = _selectedItems;
    final one = items.length == 1 ? items.first : null;
    final isFolder = one?['kind'] == 'folder';
    final allFiles = items.every((i) => i['kind'] == 'file');
    final idle = _busy == null;
    Widget b(IconData icon, String label, VoidCallback onTap, {bool danger = false}) => Padding(
          padding: const EdgeInsets.only(right: 6, bottom: 6),
          child: OutlinedButton.icon(
            style: danger ? OutlinedButton.styleFrom(foregroundColor: AppTheme.errorRed) : null,
            onPressed: idle ? onTap : null,
            icon: Icon(icon, size: 16),
            label: Text(tr(label)),
          ),
        );
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
      decoration: BoxDecoration(color: AppTheme.secondaryBlue, borderRadius: BorderRadius.circular(10)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 8, right: 12), child: Text(trf('{n} selected', {'n': '${items.length}'}), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
        Expanded(
          child: Wrap(children: [
            if (one != null && isFolder) b(Icons.folder_open, 'Open', () => _go(one['path'] as String)),
            if (one != null && isFolder) b(Icons.send, 'Send as ZIP', () => _sendToChat([one])),
            if (one != null && isFolder) b(Icons.archive_outlined, 'Zip here', () => _zipHere(one)),
            if (one != null && !isFolder) b(Icons.open_in_new, 'Open', () => _act(tr('Opening…'), () => FileOps.run('open', {'path': one['path']}))),
            if (allFiles) b(Icons.send, 'Send in chat', () => _sendToChat(items)),
            if (one != null && !isFolder && '${one['ext']}' == '.zip') b(Icons.unarchive_outlined, 'Extract', () => _act(tr('Extracting…'), () async {
              await FileOps.run('extract', {'path': one['path']}, timeout: const Duration(minutes: 20));
              await _go(_path, record: false);
            })),
            if (one != null && !isFolder && '${one['ext']}' != '.zip') b(Icons.archive_outlined, 'Zip', () => _zipHere(one)),
            if (one != null && isFolder) b(Icons.launch, 'Show in Explorer', () => _act(tr('Opening…'), () => FileOps.run('open', {'path': one['path']}))),
            b(Icons.copy, items.length == 1 ? 'Copy path' : 'Copy paths', () {
              Clipboard.setData(ClipboardData(text: items.map((i) => i['path']).join('\n')));
              showStatusSnackBar(context, tr('Copied.'));
            }),
            if (one != null) b(Icons.file_copy_outlined, 'Copy to…', () => _copyOrMove('copy', one)),
            if (one != null) b(Icons.drive_file_move_outline, 'Move to…', () => _copyOrMove('move', one)),
            if (one != null) b(Icons.drive_file_rename_outline, 'Rename', () => _rename(one)),
            if (one != null) b(Icons.info_outline, 'Details', () => _details(one)),
            b(Icons.delete_outline, 'Delete', () => _delete(items), danger: true),
          ]),
        ),
        IconButton(tooltip: tr('Clear selection'), icon: const Icon(Icons.close), onPressed: () => setState(_selected.clear)),
      ]),
    );
  }
}
