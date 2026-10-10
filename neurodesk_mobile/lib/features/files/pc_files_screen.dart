import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/files/file_viewer_screen.dart' show iconForFile;
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/core/i18n.dart';

/// One entry from the PC: a usual folder, a drive, a folder or a file.
class PcEntry {
  final String kind; // place | drive | folder | file
  final String name;
  final String path;
  final int? size;
  final int? total; // drives: total bytes (size = free bytes)
  final String modified;
  const PcEntry(this.kind, this.name, this.path, {this.size, this.total, this.modified = ''});

  bool get isDir => kind != 'file';

  /// Lines from the PC look like  kind|name|path|size|modified  (drives: kind|label|root|free|total).
  static List<PcEntry> parse(String output) {
    final out = <PcEntry>[];
    for (final line in output.split('\n')) {
      final p = line.trim().split('|');
      if (p.length < 3 || !const {'place', 'drive', 'folder', 'file'}.contains(p[0])) continue;
      final a = p.length > 3 ? int.tryParse(p[3]) : null;
      final b = p.length > 4 ? p[4] : '';
      out.add(p[0] == 'drive' ? PcEntry('drive', p[1], p[2], size: a, total: int.tryParse(b)) : PcEntry(p[0], p[1], p[2], size: a, modified: b));
    }
    return out;
  }
}

String humanSize(int? bytes) {
  if (bytes == null) return '';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 10 || i == 0 ? 0 : 1)} ${units[i]}';
}

/// The connected PC's folders, like a file manager: open folders, send a file to the chat, or zip a folder and send it.
class PcFilesScreen extends ConsumerStatefulWidget {
  const PcFilesScreen({super.key});

  @override
  ConsumerState<PcFilesScreen> createState() => _PcFilesScreenState();
}

class _PcFilesScreenState extends ConsumerState<PcFilesScreen> {
  final List<String> _stack = []; // '' = This PC
  List<PcEntry> _entries = [];
  bool _loading = false;
  String? _error;
  final _search = TextEditingController();
  bool _searchFolders = false;
  List<PcEntry>? _results;

  String get _current => _stack.isEmpty ? '' : _stack.last;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open(''));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _open(String path, {bool push = true}) async {
    setState(() {
      _loading = true;
      _error = null;
      _results = null;
    });
    final r = await runActionAndWait(context, 'dir_list', {if (path.isNotEmpty) 'path': path});
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r.ok) {
        _entries = PcEntry.parse(r.output);
        if (push && (_stack.isEmpty || _stack.last != path)) {
          if (path.isEmpty) {
            _stack.clear();
          } else {
            _stack.add(path);
          }
        }
      } else {
        _error = r.message;
      }
    });
  }

  Future<void> _runSearch() async {
    final q = _search.text.trim();
    if (q.length < 2) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await runActionAndWait(context, _searchFolders ? 'folder_search' : 'file_search', {'query': q, if (!_searchFolders) 'folder': 'all'},
        timeout: const Duration(minutes: 3));
    if (!mounted) return;
    final found = <PcEntry>[];
    if (r.ok) {
      for (final line in r.output.split('\n')) {
        final p = line.trim().split('|');
        if (p.length < 3) continue;
        final name = p[0].split('\\').where((x) => x.isNotEmpty).last;
        found.add(_searchFolders ? PcEntry('folder', name, p[0], modified: p[2]) : PcEntry('file', name, p[0], size: int.tryParse(p[1]), modified: p[2]));
      }
    }
    setState(() {
      _loading = false;
      _results = found;
      if (!r.ok) _error = r.message;
    });
  }

  void _back() {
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

  void _toChat() {
    ref.read(mainTabProvider.notifier).go(MainTab.chat);
    Navigator.of(context).popUntil((r) => r.isFirst);
  }

  void _actions(PcEntry e) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
            const SizedBox(height: 14),
            Text(tr(e.name), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
            Text(tr(e.path), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
            const SizedBox(height: 8),
            if (e.isDir) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_open),
                title: Text(tr('Open')),
                onTap: () {
                  Navigator.pop(ctx);
                  _open(e.path);
                },
              ),
              if (e.kind == 'folder' || e.kind == 'place')
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_zip_outlined),
                  title: Text(tr('Zip and send to chat')),
                  subtitle: Text(tr('Up to 100 MB once zipped')),
                  onTap: () {
                    Navigator.pop(ctx);
                    ref.read(chatViewModelProvider.notifier).sendPcFolder(e.path);
                    _toChat();
                  },
                ),
            ] else
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.send_rounded),
                title: Text(tr('Send to chat')),
                subtitle: Text(tr('Then open it, or save it to your phone or gallery')),
                onTap: () {
                  Navigator.pop(ctx);
                  ref.read(chatViewModelProvider.notifier).sendPcFile(e.path);
                  _toChat();
                },
              ),
          ]),
        ),
      ),
    );
  }

  Widget _tile(PcEntry e, int i) {
    final IconData icon;
    final List<Color> colors;
    switch (e.kind) {
      case 'drive':
        icon = Icons.storage_rounded;
        colors = const [Color(0xFF94A3B8), Color(0xFF475569)];
        break;
      case 'place':
        icon = const {'Desktop': Icons.desktop_windows_rounded, 'Downloads': Icons.download_rounded, 'Pictures': Icons.image_rounded, 'Music': Icons.music_note_rounded, 'Videos': Icons.movie_rounded}[e.name] ?? Icons.description_rounded;
        colors = const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)];
        break;
      case 'folder':
        icon = Icons.folder_rounded;
        colors = const [Color(0xFFFBBF24), Color(0xFFF59E0B)];
        break;
      default:
        icon = iconForFile(e.name);
        colors = const [Color(0xFF60A5FA), Color(0xFF3B82F6)];
    }
    final sub = e.kind == 'drive'
        ? (e.total != null && e.size != null ? '${humanSize(e.size)} free of ${humanSize(e.total)}' : 'Drive')
        : e.kind == 'file'
            ? [humanSize(e.size), e.modified].where((x) => x.isNotEmpty).join(' · ')
            : (_results != null ? e.path : e.modified);
    return FadeSlideIn.stagger(
      key: ValueKey(e.path),
      index: i,
      offset: const Offset(0, 10),
      child: InkWell(
        onTap: () => e.isDir ? _open(e.path) : _actions(e),
        onLongPress: () => _actions(e),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Row(children: [
            GradientIcon(icon: icon, colors: colors, size: 42),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(e.name), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: AppTheme.textDark)),
                if (sub.isNotEmpty) Text(tr(sub), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
              ]),
            ),
            IconButton(icon: Icon(e.isDir ? Icons.more_vert : Icons.send_rounded, color: accentOf(context)), tooltip: e.isDir ? 'More' : 'Send to chat', onPressed: () => _actions(e)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _results ?? _entries;
    final crumbs = <(String, String)>[('This PC', ''), for (final p in _stack) (p.split('\\').where((x) => x.isNotEmpty).last, p)];
    return PopScope(
      canPop: _stack.isEmpty && _results == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        body: PageBackground(
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 6, 16, 0),
                  child: Row(children: [
                    IconButton(icon: const Icon(Icons.arrow_back), onPressed: _back),
                    Expanded(child: Text(tr('PC Files'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                    IconButton(tooltip: tr('Refresh'), icon: const Icon(Icons.refresh), onPressed: _loading ? null : () => _open(_current, push: false)),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
                  child: TextField(
                    controller: _search,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _runSearch(),
                    style: TextStyle(color: AppTheme.textDark),
                    decoration: InputDecoration(
                      hintText: _searchFolders ? 'Find a folder on your PC' : 'Find a file on your PC',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), onPressed: _runSearch),
                      isDense: true,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Row(children: [
                    ChoiceChip(label: Text(tr('Files')), selected: !_searchFolders, onSelected: (_) => setState(() => _searchFolders = false)),
                    const SizedBox(width: 8),
                    ChoiceChip(label: Text(tr('Folders')), selected: _searchFolders, onSelected: (_) => setState(() => _searchFolders = true)),
                    const Spacer(),
                    if (_results != null) TextButton(onPressed: () => setState(() => _results = null), child: Text(tr('Back to folders'))),
                  ]),
                ),
                if (_results == null)
                  SizedBox(
                    height: 40,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      itemCount: crumbs.length,
                      separatorBuilder: (_, _) => Icon(Icons.chevron_right, size: 18, color: AppTheme.textLight),
                      itemBuilder: (_, i) => TextButton(
                        onPressed: i == crumbs.length - 1 || _loading
                            ? null
                            : () {
                                setState(() => _stack.removeRange(i, _stack.length));
                                _open(crumbs[i].$2, push: false);
                              },
                        child: Text(tr(crumbs[i].$1), style: TextStyle(fontWeight: i == crumbs.length - 1 ? FontWeight.w800 : FontWeight.w500)),
                      ),
                    ),
                  ),
                Expanded(
                  child: _loading
                      ? Center(
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            const CircularProgressIndicator(),
                            const SizedBox(height: 12),
                            Text(tr(_results == null && _search.text.isEmpty ? 'Asking your PC...' : 'Searching your PC...'), style: TextStyle(color: AppTheme.textLight)),
                          ]),
                        )
                      : _error != null
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(28),
                                child: Column(mainAxisSize: MainAxisSize.min, children: [
                                  Icon(Icons.cloud_off, size: 46, color: AppTheme.textLight),
                                  const SizedBox(height: 10),
                                  Text(tr(_error!), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
                                  const SizedBox(height: 10),
                                  OutlinedButton(onPressed: () => _open(_current, push: false), child: Text(tr('Try again'))),
                                ]),
                              ),
                            )
                          : list.isEmpty
                              ? Center(child: Text(tr(_results != null ? 'Nothing found.' : 'This folder is empty.'), style: TextStyle(color: AppTheme.textLight)))
                              : RefreshIndicator(
                                  onRefresh: () => _open(_current, push: false),
                                  child: ListView.separated(
                                    padding: const EdgeInsets.fromLTRB(16, 4, 12, 24),
                                    itemCount: list.length,
                                    separatorBuilder: (_, _) => Divider(height: 1, color: AppTheme.border.withValues(alpha: 0.5)),
                                    itemBuilder: (_, i) => _tile(list[i], i),
                                  ),
                                ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
