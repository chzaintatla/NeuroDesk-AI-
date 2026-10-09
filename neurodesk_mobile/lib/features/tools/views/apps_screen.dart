import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/core/i18n.dart';

/// One window the PC reported as open.
class RunningApp {
  final String process;
  final String title;
  final String pid;
  const RunningApp(this.process, this.title, this.pid);
}

const _hiddenTitles = {'Program Manager', 'Windows Input Experience', 'Microsoft Text Input Application', 'Settings'};

/// Parses the PC's "process|window title|pid" lines (the title itself may contain "|").
List<RunningApp> parseRunningApps(String output) {
  final apps = <RunningApp>[];
  for (final line in output.split('\n')) {
    final parts = line.trim().split('|');
    if (parts.length < 3) continue;
    final pid = parts.last.trim();
    final process = parts.first.trim();
    final title = parts.sublist(1, parts.length - 1).join('|').trim();
    if (int.tryParse(pid) == null || title.isEmpty || _hiddenTitles.contains(title)) continue;
    apps.add(RunningApp(process, title, pid));
  }
  return apps;
}

class AppsScreen extends StatefulWidget {
  const AppsScreen({super.key});

  @override
  State<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends State<AppsScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);

  // Installed
  List<String> _installed = [];
  bool _loadingInstalled = true;
  String? _installedError;
  String _query = '';
  String? _openingName;

  // Running
  List<RunningApp> _running = [];
  bool _loadingRunning = false;
  bool _runningLoadedOnce = false;
  String? _runningError;
  String? _closingPid;

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (_tabs.index == 1 && !_runningLoadedOnce && !_loadingRunning) _loadRunning();
    });
    _loadInstalled();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _loadInstalled() async {
    setState(() {
      _loadingInstalled = true;
      _installedError = null;
    });
    try {
      final id = await pairedDeviceId();
      if (id == null) throw StateError('unpaired');
      final res = await apiClient.get('/devices/$id/inventory');
      final names = ((res.data['installed_applications'] as List?) ?? []).cast<String>().toSet().toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      setState(() {
        _installed = names;
        _loadingInstalled = false;
      });
    } on DioException catch (e) {
      setState(() {
        _installedError = e.response?.statusCode == 404
            ? 'Your PC has not sent its app list yet. Open the NeuroDesk desktop app once and it will appear here.'
            : errorMessageOf(e);
        _loadingInstalled = false;
      });
    } catch (_) {
      setState(() {
        _installedError = 'No PC is paired yet. Pair your desktop first.';
        _loadingInstalled = false;
      });
    }
  }

  Future<void> _loadRunning() async {
    setState(() {
      _loadingRunning = true;
      _runningError = null;
    });
    final outcome = await runActionAndWait(context, 'apps_running', const {});
    if (!mounted) return;
    setState(() {
      _loadingRunning = false;
      _runningLoadedOnce = true;
      if (outcome.ok) {
        _running = parseRunningApps(outcome.output);
      } else {
        _runningError = outcome.message;
      }
    });
  }

  Future<void> _open(String name) async {
    setState(() => _openingName = name);
    final outcome = await runActionAndWait(context, 'app_open', {'name': name});
    if (!mounted) return;
    setState(() => _openingName = null);
    showStatusSnackBar(context, outcome.ok ? 'Opened $name on your PC' : outcome.message, kind: outcome.ok ? StatusKind.success : StatusKind.failed);
    if (outcome.ok) _runningLoadedOnce = false; // the running list is now out of date
  }

  Future<void> _close(RunningApp app) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Close this app?')),
        content: Text('"${app.title}" will be closed on your PC. Unsaved work in it may be lost.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Close app'), style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _closingPid = app.pid);
    final outcome = await runActionAndWait(context, 'app_close', {'pid': app.pid});
    if (!mounted) return;
    setState(() => _closingPid = null);
    showStatusSnackBar(context, outcome.ok ? 'Closed ${app.title}' : outcome.message, kind: outcome.ok ? StatusKind.success : StatusKind.failed);
    if (outcome.ok) _loadRunning();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Applications')),
        bottom: TabBar(controller: _tabs, tabs: [Tab(text: tr('Installed')), Tab(text: tr('Running now'))]),
      ),
      body: TabBarView(controller: _tabs, children: [_installedTab(), _runningTab()]),
    );
  }

  Widget _message(String text, {IconData icon = Icons.info_outline, VoidCallback? retry}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 48, color: const Color(0xFFCBD5E1)),
          const SizedBox(height: 12),
          Text(tr(text), textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.textLight, height: 1.4)),
          if (retry != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(onPressed: retry, icon: const Icon(Icons.refresh), label: Text(tr('Try again'))),
          ],
        ]),
      ),
    );
  }

  Widget _installedTab() {
    if (_loadingInstalled) return const Center(child: CircularProgressIndicator());
    if (_installedError != null) return _message(_installedError!, retry: _loadInstalled);
    final shown = _installed.where((n) => n.toLowerCase().contains(_query.toLowerCase())).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: TextField(
          onChanged: (v) => setState(() => _query = v.trim()),
          decoration: InputDecoration(
            hintText: 'Search ${_installed.length} apps',
            prefixIcon: const Icon(Icons.search),
            isDense: true,
          ),
        ),
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _loadInstalled,
          child: shown.isEmpty
              ? ListView(children: [SizedBox(height: 240, child: _message(_installed.isEmpty ? 'No apps were reported by your PC.' : 'No apps match "$_query".'))])
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: shown.length,
                  separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
                  itemBuilder: (context, i) {
                    final name = shown[i];
                    final busy = _openingName == name;
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.1),
                        child: Text(name.isEmpty ? '?' : name[0].toUpperCase(), style: const TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.w800)),
                      ),
                      title: Text(tr(name), maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: busy
                          ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                          : FilledButton.tonal(onPressed: _openingName != null ? null : () => _open(name), child: Text(tr('Open'))),
                    );
                  },
                ),
        ),
      ),
    ]);
  }

  Widget _runningTab() {
    if (_loadingRunning) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [CircularProgressIndicator(), SizedBox(height: 12), Text(tr('Asking your PC...'), style: TextStyle(color: AppTheme.textLight))]));
    }
    if (_runningError != null) return _message(_runningError!, icon: Icons.desktop_access_disabled_outlined, retry: _loadRunning);
    if (!_runningLoadedOnce) return const SizedBox.shrink();
    return RefreshIndicator(
      onRefresh: _loadRunning,
      child: _running.isEmpty
          ? ListView(children: [SizedBox(height: 240, child: _message('No app windows are open on your PC.'))])
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: _running.length,
              separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
              itemBuilder: (context, i) {
                final app = _running[i];
                final closing = _closingPid == app.pid;
                return FadeSlideIn.stagger(
                  index: i,
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: AppTheme.successGreen.withValues(alpha: 0.12),
                      child: const Icon(Icons.window_outlined, color: AppTheme.successGreen, size: 20),
                    ),
                    title: Text(tr(app.title), maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(tr(app.process)),
                    trailing: closing
                        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                        : IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close_rounded, color: Colors.red), onPressed: _closingPid != null ? null : () => _close(app)),
                  ),
                );
              },
            ),
    );
  }
}
