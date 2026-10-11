import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart';

/// An app installed on the PC, as its NeuroDesk agent found it (Start menu + Windows' installed-programs list).
class PcApp {
  final Map<String, dynamic> raw;
  PcApp(this.raw);
  String get id => raw['app_id'] as String;
  String get name => raw['name'] as String? ?? '';
  String? get version => raw['version'] as String?;
  String? get publisher => raw['publisher'] as String?;
  String get category => raw['category'] as String? ?? 'Other';
  bool get launchable => raw['launchable'] == true;
  bool get duplicate => raw['duplicate_name'] == true;
  String? get lastLaunched => raw['last_launched_at'] as String?;
}

/// One app with open windows on the PC; each window is kept separately (its handle and process id).
class RunningGroup {
  final Map<String, dynamic> raw;
  RunningGroup(this.raw);
  String get name => raw['name'] as String? ?? '';
  String? get appId => raw['app_id'] as String?;
  bool get active => raw['active'] == true;
  List<Map<String, dynamic>> get windows => ((raw['windows'] as List?) ?? []).cast<Map>().map((w) => w.cast<String, dynamic>()).toList();
}

/// The parsed JSON a PC step answered with ({} if it was not JSON).
Map<String, dynamic> resultJson(String output) {
  try {
    final d = jsonDecode(output);
    return d is Map ? d.cast<String, dynamic>() : {};
  } catch (_) {
    return {};
  }
}

/// Runs an app step on the PC through the server (POST that returns a task id), then waits for the PC's answer.
Future<(bool, Map<String, dynamic>, String)> runAppStep(BuildContext context, String path, Map<String, dynamic> body, String label) async {
  try {
    final res = await apiClient.post(path, body: body);
    final id = res.data['command_id'] as int;
    if (!context.mounted) return (false, <String, dynamic>{}, 'Cancelled.');
    final out = await followCommand(context, id, (res.data['status'] as String?) ?? 'pending', label);
    final data = resultJson(out.output);
    final ok = out.ok && data['ok'] != false;
    return (ok, data, ok ? '' : '${data['error'] ?? out.message}');
  } on DioException catch (e) {
    final d = e.response?.data;
    final detail = d is Map ? d['detail'] : null;
    return (false, <String, dynamic>{}, detail is Map ? '${detail['message']}' : errorMessageOf(e));
  }
}

String _ago(String? iso) {
  if (iso == null) return '';
  final t = DateTime.tryParse(iso);
  if (t == null) return '';
  final d = DateTime.now().toUtc().difference(t.toUtc());
  if (d.inMinutes < 1) return tr('just now');
  if (d.inHours < 1) return trf('{n} min ago', {'n': d.inMinutes});
  if (d.inDays < 1) return trf('{n} h ago', {'n': d.inHours});
  return trf('{n} days ago', {'n': d.inDays});
}

class AppsScreen extends ConsumerStatefulWidget {
  const AppsScreen({super.key});

  @override
  ConsumerState<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends ConsumerState<AppsScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  int? _deviceId;
  bool _unpaired = false;

  // Installed
  List<PcApp> _apps = [];
  bool _loading = true;
  bool _online = true;
  String _status = 'never'; // never | ready | refreshing | failed
  String? _refreshedAt;
  bool _stale = false;
  String? _error; // why loading or the last refresh failed
  bool _refreshing = false;
  String _query = '';
  String _filter = 'All';
  String _sort = 'name';

  // Running
  List<RunningGroup> _running = [];
  String? _runningAt;
  bool _loadingRunning = false;
  String? _runningError;
  String? _busyHwnd;

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (_tabs.index == 1 && _runningAt == null && !_loadingRunning) _refreshRunning();
    });
    _load(autoRefresh: true);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load({bool autoRefresh = false}) async {
    setState(() {
      _loading = _apps.isEmpty;
      _error = null;
    });
    _deviceId = await pairedDeviceId();
    if (_deviceId == null) {
      setState(() {
        _unpaired = true;
        _loading = false;
      });
      return;
    }
    try {
      final r = await apiClient.get('/devices/$_deviceId/applications');
      final d = (r.data as Map).cast<String, dynamic>();
      if (!mounted) return;
      setState(() {
        _apps = ((d['applications'] as List?) ?? []).cast<Map>().map((a) => PcApp(a.cast<String, dynamic>())).toList();
        _online = d['device_online'] == true;
        _status = d['status'] as String? ?? 'never';
        _refreshedAt = d['refreshed_at'] as String?;
        _stale = d['stale'] == true;
        _error = _status == 'failed' ? d['error'] as String? : null;
        _loading = false;
      });
      final cached = await apiClient.get('/devices/$_deviceId/applications/running');
      if (mounted && cached.data['observed_at'] != null) {
        setState(() {
          _running = ((cached.data['running'] as List?) ?? []).cast<Map>().map((g) => RunningGroup(g.cast<String, dynamic>())).toList();
          _runningAt = cached.data['observed_at'] as String?;
        });
      }
      // nothing yet, or older than a day: find the apps again (only when the PC can answer)
      if (autoRefresh && _online && (_status == 'never' || _stale || _status == 'refreshing')) await _refresh();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorMessageOf(e);
      });
    }
  }

  Future<void> _refresh() async {
    if (_refreshing || _deviceId == null) return; // one at a time
    setState(() {
      _refreshing = true;
      _error = null;
    });
    final (ok, data, err) = await runAppStep(context, '/devices/$_deviceId/applications/discover', {}, tr('Find the apps installed on your PC'));
    if (!mounted) return;
    setState(() => _refreshing = false);
    if (!ok) {
      setState(() => _error = err);
    }
    await _load();
    if (ok && data['warning'] != null && mounted) showStatusSnackBar(context, '${data['warning']}', kind: StatusKind.failed);
  }

  Future<void> _refreshRunning() async {
    if (_deviceId == null) return;
    setState(() {
      _loadingRunning = true;
      _runningError = null;
    });
    final (ok, data, err) = await runAppStep(context, '/devices/$_deviceId/applications/running', {}, tr('See which apps are open on your PC'));
    if (!mounted) return;
    setState(() {
      _loadingRunning = false;
      if (ok) {
        _running = ((data['running'] as List?) ?? []).cast<Map>().map((g) => RunningGroup(g.cast<String, dynamic>())).toList();
        _runningAt = data['observed_at'] as String?;
      } else {
        _runningError = err;
      }
    });
  }

  Future<void> _windowAction(Map<String, dynamic> w, String action) async {
    if (action == 'close') {
      final sure = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Close this window?')),
          content: Text(trf('"{t}" will be asked to close on your PC. If it has unsaved work it will ask you there; nothing is discarded.', {'t': w['title']})),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Close window'), style: const TextStyle(color: Colors.red))),
          ],
        ),
      );
      if (sure != true || !mounted) return;
    }
    setState(() => _busyHwnd = '${w['hwnd']}');
    final (ok, data, err) = await runAppStep(context, '/devices/$_deviceId/applications/windows/action',
        {'hwnd': w['hwnd'], 'pid': w['pid'], 'action': action, 'title': w['title']}, '$action ${w['title']}');
    if (!mounted) return;
    setState(() => _busyHwnd = null);
    final verified = data['verified'] == true;
    showStatusSnackBar(context, ok ? (verified ? tr('Done (checked on the PC).') : '${data['message'] ?? tr('Sent, but the PC could not confirm it.')}') : err,
        kind: ok && verified ? StatusKind.success : StatusKind.failed);
    await _refreshRunning();
  }

  Map<String, int> get _runningCount {
    final m = <String, int>{};
    for (final g in _running) {
      if (g.appId != null) m[g.appId!] = (m[g.appId!] ?? 0) + g.windows.length;
    }
    return m;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Applications')),
        actions: [
          if (!_unpaired)
            IconButton(
              tooltip: tr('Refresh'),
              onPressed: _refreshing ? null : () => _tabs.index == 0 ? _refresh() : _refreshRunning(),
              icon: _refreshing ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
            ),
        ],
        bottom: TabBar(controller: _tabs, tabs: [Tab(text: tr('Installed')), Tab(text: tr('Running now'))]),
      ),
      body: _unpaired
          ? _message(tr('No PC is paired yet. Pair your desktop from the Home screen first.'), icon: Icons.link_off)
          : TabBarView(controller: _tabs, children: [_installedTab(), _runningTab()]),
    );
  }

  Widget _message(String text, {IconData icon = Icons.info_outline, VoidCallback? retry, String retryLabel = 'Try again'}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 48, color: const Color(0xFFCBD5E1)),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.textLight, height: 1.4)),
          if (retry != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(onPressed: retry, icon: const Icon(Icons.refresh), label: Text(tr(retryLabel))),
          ],
        ]),
      ),
    );
  }

  /// The line under the search box: where the list came from and how fresh it is.
  Widget _statusLine() {
    String text;
    Color color = AppTheme.textLight;
    if (_refreshing) {
      text = tr('Finding the apps on your PC…');
    } else if (!_online) {
      text = _apps.isEmpty ? tr('Your PC is offline.') : trf('Your PC is offline — showing the list from {t}.', {'t': _ago(_refreshedAt)});
      color = Colors.orange;
    } else if (_error != null) {
      text = trf('Refresh failed: {e}', {'e': _error}) + (_apps.isNotEmpty ? ' ${tr('Showing the previous list.')}' : '');
      color = Colors.red;
    } else {
      text = trf('{n} apps · updated {t}', {'n': _apps.length, 't': _ago(_refreshedAt)}) + (_stale ? ' · ${tr('may be out of date')}' : '');
    }
    return Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Text(text, key: const Key('apps_status'), style: TextStyle(color: color, fontSize: 12)));
  }

  Widget _installedTab() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_apps.isEmpty) {
      if (_refreshing) {
        return _message(tr('Finding the apps installed on your PC… This takes a few seconds.'), icon: Icons.manage_search);
      }
      if (!_online) {
        return _message(tr('Your PC is offline, and its app list has not been loaded before. Turn on the PC and open NeuroDesk on it.'),
            icon: Icons.desktop_access_disabled_outlined, retry: () => _load(autoRefresh: true));
      }
      if (_error != null) return _message(trf('The app list could not be loaded: {e}', {'e': _error}), icon: Icons.error_outline, retry: _refresh);
      return _message(tr('No apps were found on your PC yet.'), retry: _refresh, retryLabel: 'Find apps');
    }
    final running = _runningCount;
    final categories = ({for (final a in _apps) a.category}.toList()..sort());
    final q = _query.toLowerCase();
    var shown = _apps.where((a) {
      if (q.isNotEmpty && !('${a.name} ${a.publisher ?? ''} ${a.category}'.toLowerCase().contains(q))) return false;
      if (_filter == 'Running') return running.containsKey(a.id);
      if (_filter == 'Not running') return !running.containsKey(a.id);
      if (_filter != 'All') return a.category == _filter;
      return true;
    }).toList();
    if (_sort == 'recent') {
      shown.sort((a, b) => (b.lastLaunched ?? '').compareTo(a.lastLaunched ?? ''));
    } else if (_sort == 'running') {
      shown.sort((a, b) => (running.containsKey(b.id) ? 1 : 0) - (running.containsKey(a.id) ? 1 : 0));
    }
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Row(children: [
          Expanded(
            child: TextField(
              onChanged: (v) => setState(() => _query = v.trim()),
              decoration: InputDecoration(hintText: trf('Search {n} apps', {'n': _apps.length}), prefixIcon: const Icon(Icons.search), isDense: true),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: tr('Sort'),
            icon: const Icon(Icons.sort),
            initialValue: _sort,
            onSelected: (v) => setState(() => _sort = v),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'name', child: Text(tr('Name'))),
              PopupMenuItem(value: 'recent', child: Text(tr('Recently opened'))),
              PopupMenuItem(value: 'running', child: Text(tr('Running first'))),
            ],
          ),
        ]),
      ),
      _statusLine(),
      SizedBox(
        height: 44,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          children: [
            for (final f in ['All', 'Running', 'Not running', ...categories])
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: ChoiceChip(label: Text(tr(f)), selected: _filter == f, onSelected: (_) => setState(() => _filter = f)),
              ),
          ],
        ),
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: shown.isEmpty
              ? ListView(children: [SizedBox(height: 240, child: _message(q.isNotEmpty ? trf('No apps match "{q}".', {'q': _query}) : tr('No apps in this group.')))])
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
                  itemBuilder: (context, i) {
                    final a = shown[i];
                    final n = running[a.id] ?? 0;
                    final sub = [if (a.version != null) a.version!, if (a.publisher != null) a.publisher!, tr(a.category)].join(' · ');
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.1),
                        child: Text(a.name.isEmpty ? '?' : a.name[0].toUpperCase(), style: const TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.w800)),
                      ),
                      title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: n > 0
                          ? Chip(label: Text(trf('{n} open', {'n': n})), backgroundColor: AppTheme.successGreen.withValues(alpha: 0.12), visualDensity: VisualDensity.compact)
                          : const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => AppDetailsScreen(deviceId: _deviceId!, app: a)))
                          .then((_) => _load()),
                    );
                  },
                ),
        ),
      ),
    ]);
  }

  Widget _runningTab() {
    if (_loadingRunning && _running.isEmpty) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [const CircularProgressIndicator(), const SizedBox(height: 12), Text(tr('Asking your PC...'), style: const TextStyle(color: AppTheme.textLight))]));
    }
    if (_runningError != null && _running.isEmpty) {
      return _message(_runningError!, icon: Icons.desktop_access_disabled_outlined, retry: _refreshRunning);
    }
    if (_runningAt == null) return _message(tr('See which apps are open on your PC.'), retry: _refreshRunning, retryLabel: 'Check now');
    return RefreshIndicator(
      onRefresh: _refreshRunning,
      child: ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            (_runningError != null ? '${tr('Refresh failed')}: $_runningError · ' : '') +
                trf('{n} apps with open windows · checked {t}. Apps running only in the background are not shown.', {'n': _running.length, 't': _ago(_runningAt)}),
            style: TextStyle(color: _runningError != null ? Colors.red : AppTheme.textLight, fontSize: 12),
          ),
        ),
        if (_running.isEmpty) SizedBox(height: 200, child: _message(tr('No app windows are open on your PC.'))),
        for (final (i, g) in _running.indexed)
          FadeSlideIn.stagger(index: i, child: _runningCard(g)),
      ]),
    );
  }

  Widget _runningCard(RunningGroup g) => Card(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ListTile(
            leading: CircleAvatar(
              backgroundColor: AppTheme.successGreen.withValues(alpha: 0.12),
              child: const Icon(Icons.window_outlined, color: AppTheme.successGreen, size: 20),
            ),
            title: Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(trf('{n} window(s)', {'n': g.windows.length}) + (g.active ? ' · ${tr('in front')}' : '')),
          ),
          for (final w in g.windows) _windowRow(w),
        ]),
      );

  Widget _windowRow(Map<String, dynamic> w) {
    final busy = _busyHwnd == '${w['hwnd']}';
    final state = '${w['state']}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 4, 6),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${w['title']}', maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(tr(state), style: const TextStyle(color: AppTheme.textLight, fontSize: 12)),
          ]),
        ),
        if (busy)
          const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
        else ...[
          IconButton(tooltip: tr('Bring to front'), icon: const Icon(Icons.open_in_new, size: 20), onPressed: _busyHwnd != null ? null : () => _windowAction(w, 'focus')),
          IconButton(tooltip: tr('Minimize'), icon: const Icon(Icons.minimize, size: 20), onPressed: _busyHwnd != null || state == 'minimized' ? null : () => _windowAction(w, 'minimize')),
          state == 'maximized'
              ? IconButton(tooltip: tr('Restore'), icon: const Icon(Icons.filter_none, size: 18), onPressed: _busyHwnd != null ? null : () => _windowAction(w, 'restore'))
              : IconButton(tooltip: tr('Maximize'), icon: const Icon(Icons.crop_square, size: 20), onPressed: _busyHwnd != null ? null : () => _windowAction(w, 'maximize')),
          IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close_rounded, color: Colors.red, size: 20), onPressed: _busyHwnd != null ? null : () => _windowAction(w, 'close')),
        ],
      ]),
    );
  }
}

/// One app: what is known about it, its open windows, and what NeuroDesk can do with it.
class AppDetailsScreen extends ConsumerStatefulWidget {
  final int deviceId;
  final PcApp app;
  const AppDetailsScreen({super.key, required this.deviceId, required this.app});

  @override
  ConsumerState<AppDetailsScreen> createState() => _AppDetailsScreenState();
}

class _AppDetailsScreenState extends ConsumerState<AppDetailsScreen> {
  Map<String, dynamic>? _d;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await apiClient.get('/devices/${widget.deviceId}/applications/${widget.app.id}');
      if (mounted) setState(() => _d = (r.data as Map).cast<String, dynamic>());
    } on DioException catch (e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    }
  }

  Future<void> _open({bool newInstance = false}) async {
    setState(() => _busy = true);
    final (ok, data, err) = await runAppStep(context, '/devices/${widget.deviceId}/applications/${widget.app.id}/launch', {'new_instance': newInstance},
        trf('Open {n}', {'n': widget.app.name}));
    if (!mounted) return;
    setState(() => _busy = false);
    String msg;
    if (!ok) {
      msg = err;
    } else if (data['already_running'] == true) {
      msg = trf('{n} is already open.', {'n': widget.app.name});
    } else if (data['verified'] == true) {
      msg = trf('Opened {n} (checked on the PC).', {'n': widget.app.name});
    } else {
      msg = '${data['message'] ?? tr('Asked the PC to open it, but it could not be confirmed.')}';
    }
    showStatusSnackBar(context, msg, kind: ok && data['verified'] == true ? StatusKind.success : StatusKind.failed);
    if (ok && data['already_running'] == true && mounted) {
      final again = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(trf('{n} is already open', {'n': widget.app.name})),
          content: Text(tr('Open another window of it?')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('No'))),
            TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Open another'))),
          ],
        ),
      );
      if (again == true) return _open(newInstance: true);
    }
    await _refreshRunning();
  }

  Future<void> _refreshRunning() async {
    await runAppStep(context, '/devices/${widget.deviceId}/applications/running', {}, tr('See which apps are open on your PC'));
    await _load();
  }

  Future<void> _task() async {
    final ctl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(trf('Task in {n}', {'n': widget.app.name})),
        content: TextField(controller: ctl, autofocus: true, maxLines: 3,
            decoration: InputDecoration(hintText: tr('e.g. open F:\\Projects\\my_app and run the tests'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: Text(tr('Send to chat'))),
        ],
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    // tasks go through the chat, so they are planned, approved and saved like every other task
    ref.read(mainTabProvider.notifier).go(MainTab.chat);
    ref.read(chatViewModelProvider.notifier).sendToDesktop('$text (in ${widget.app.name})');
    Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final a = widget.app;
    final running = ((d?['running'] as List?) ?? []).cast<Map>().map((g) => RunningGroup(g.cast<String, dynamic>())).toList();
    final windows = [for (final g in running) ...g.windows];
    final adapter = (d?['adapter'] as Map?)?.cast<String, dynamic>();
    final limitations = ((d?['limitations'] as List?) ?? []).cast<String>();
    Widget row(String k, String? v) => v == null || v.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 110, child: Text(tr(k), style: const TextStyle(color: AppTheme.textLight))),
              Expanded(child: SelectableText(v)),
            ]));
    return Scaffold(
      appBar: AppBar(title: Text(a.name, overflow: TextOverflow.ellipsis)),
      body: _error != null
          ? Center(child: Text(_error!))
          : ListView(padding: const EdgeInsets.all(16), children: [
              Row(children: [
                CircleAvatar(radius: 28, backgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.1),
                    child: Text(a.name.isEmpty ? '?' : a.name[0].toUpperCase(), style: const TextStyle(fontSize: 22, color: AppTheme.primaryBlue, fontWeight: FontWeight.w800))),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    Text(windows.isEmpty ? tr('Not open') : trf('Open — {n} window(s)', {'n': windows.length}),
                        style: TextStyle(color: windows.isEmpty ? AppTheme.textLight : AppTheme.successGreen)),
                  ]),
                ),
              ]),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(
                  onPressed: _busy || !a.launchable ? null : () => _open(),
                  icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_arrow),
                  label: Text(windows.isEmpty ? tr('Open') : tr('Open / focus')),
                ),
                OutlinedButton.icon(onPressed: _busy ? null : _task, icon: const Icon(Icons.chat_outlined), label: Text(tr('Run a task'))),
                OutlinedButton.icon(onPressed: _busy ? null : _refreshRunning, icon: const Icon(Icons.refresh), label: Text(tr('Refresh status'))),
              ]),
              if (!a.launchable)
                Padding(padding: const EdgeInsets.only(top: 8), child: Text(tr('This app has no registered way to be opened (it is not in the Start menu).'),
                    style: const TextStyle(color: AppTheme.textLight))),
              const Divider(height: 32),
              row('Version', a.version),
              row('Publisher', a.publisher),
              row('Category', tr(a.category)),
              row('Type', d?['type'] == 'packaged' ? tr('Microsoft Store app') : tr('Desktop app')),
              row('Installed for', d?['scope'] == 'user' ? tr('This user') : d?['scope'] == 'machine' ? tr('All users') : null),
              row('Installed on', d?['install_date'] as String?),
              row('Location', d?['install_location'] as String?),
              row('Last opened', a.lastLaunched == null ? null : _ago(a.lastLaunched)),
              row('Found in', '${d?['source'] ?? ''}'.replaceAll('start_menu', tr('Start menu')).replaceAll('registry', tr('installed programs')).replaceAll('+', ' + ')),
              if (a.duplicate) row('Note', tr('Another app on this PC has the same name; check the version and location.')),
              const Divider(height: 32),
              Text(tr('What NeuroDesk can do'), style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text('• ${a.launchable ? tr('Open it') : tr('Cannot open it')}\n• ${tr('Bring its windows to the front, minimize, maximize, restore and close them')}'
                  '${adapter != null ? '\n• ${adapter['description']}' : ''}'),
              for (final l in limitations) Padding(padding: const EdgeInsets.only(top: 4), child: Text(l, style: const TextStyle(color: AppTheme.textLight, fontSize: 12))),
              if (windows.isNotEmpty) ...[
                const Divider(height: 32),
                Text(trf('Open windows (checked {t})', {'t': _ago(d?['running_observed_at'] as String?)}), style: const TextStyle(fontWeight: FontWeight.w700)),
                for (final w in windows) ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.window_outlined),
                    title: Text('${w['title']}', maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(tr('${w['state']}'))),
              ],
            ]),
    );
  }
}
