import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/tools/views/apps_screen.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';

/// Everything the desktop app offers in its sidebar, on the phone: System, Browser, Email, Files
/// (from the server catalog, so both apps always match) and Smart Habits.
const Map<String, IconData> _icons = {
  'lock': Icons.lock_outline,
  'bedtime': Icons.bedtime_outlined,
  'restart_alt': Icons.restart_alt,
  'power_settings_new': Icons.power_settings_new,
  'cancel': Icons.cancel_outlined,
  'info': Icons.info_outline,
  'screenshot': Icons.screenshot_monitor,
  'volume_up': Icons.volume_up_outlined,
  'volume_down': Icons.volume_down_outlined,
  'volume_off': Icons.volume_off_outlined,
  'language': Icons.language,
  'search': Icons.search,
  'smart_display': Icons.smart_display_outlined,
  'mail': Icons.mail_outline,
  'code': Icons.code,
  'map': Icons.map_outlined,
  'edit': Icons.edit_outlined,
  'markunread_mailbox': Icons.markunread_mailbox_outlined,
  'folder_open': Icons.folder_open,
  'list': Icons.list_alt,
  'find_in_page': Icons.find_in_page_outlined,
  'settings_power': Icons.settings_power,
  'folder': Icons.folder_outlined,
};

String _errorOf(Object e, String fallback) {
  if (e is DioException) {
    final d = e.response?.data;
    if (d is Map && d['detail'] is String) return d['detail'] as String;
    return 'Cannot reach the server. Check your connection and try again.';
  }
  return fallback;
}

class ToolsScreen extends StatefulWidget {
  const ToolsScreen({super.key});

  @override
  State<ToolsScreen> createState() => _ToolsScreenState();
}

class _ToolsScreenState extends State<ToolsScreen> {
  List<Map<String, dynamic>> _groups = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await apiClient.get('/actions/catalog');
      setState(() {
        _groups = ((res.data['groups']) as List).cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = _errorOf(e, 'Could not load the tools.');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Desktop Tools')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const AnimatedStatusIcon(kind: StatusKind.failed, size: 48),
                      const SizedBox(height: 12),
                      Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.textLight)),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: const Text('Try again')),
                    ]),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: staggerList([
                    const Text('Control your PC with one tap.', style: TextStyle(color: AppTheme.textLight, fontSize: 14)),
                    const SizedBox(height: 16),
                    _row('Applications', 'See what is installed, open apps, close running ones.', Icons.apps_rounded, () {
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AppsScreen()));
                    }),
                    _row('Schedules', 'Make your PC run tasks by itself, on a timetable.', Icons.schedule, () {
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SchedulesScreen()));
                    }),
                    for (final g in _groups) _row(g['label'] as String, g['description'] as String, _icons[g['icon']] ?? Icons.bolt, () {
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => ActionsScreen(group: g)));
                    }),
                    _row('Smart Habits', 'Your most-used commands, one tap to run again.', Icons.auto_awesome, () {
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HabitsScreen()));
                    }),
                  ]),
                ),
    );
  }

  Widget _row(String title, String subtitle, IconData icon, VoidCallback onTap) {
    return PressScale(
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0xFFE2E8F0))),
        child: Material(
          type: MaterialType.transparency,
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            leading: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, color: AppTheme.primaryBlue),
            ),
            title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(subtitle, style: const TextStyle(fontSize: 12.5)),
            trailing: const Icon(Icons.chevron_right),
            onTap: onTap,
          ),
        ),
      ),
    );
  }
}

class ActionsScreen extends StatefulWidget {
  final Map<String, dynamic> group;
  const ActionsScreen({super.key, required this.group});

  @override
  State<ActionsScreen> createState() => _ActionsScreenState();
}

class _ActionsScreenState extends State<ActionsScreen> {
  String? _runningId;

  Future<void> _run(Map<String, dynamic> action) async {
    final params = (action['params'] as List).cast<Map<String, dynamic>>();
    var values = <String, String>{};
    if (params.isNotEmpty) {
      final collected = await _askForValues(action, params);
      if (collected == null) return;
      values = collected;
    }
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('paired_device_id');
    if (!mounted) return;
    if (deviceId == null) {
      showStatusSnackBar(context, 'No PC is paired yet. Pair your desktop first.', kind: StatusKind.failed);
      return;
    }
    setState(() => _runningId = action['id'] as String);
    try {
      final res = await apiClient.post('/actions/run', body: {'device_id': deviceId, 'action': action['id'], 'params': values});
      if (!mounted) return;
      final status = (res.data['status'] as String?) ?? 'pending';
      final label = res.data['label'] as String? ?? action['label'] as String;
      showStatusSnackBar(
        context,
        status == 'awaiting_permission'
            ? '"$label" is waiting for your approval in Chat.'
            : status == 'denied'
                ? '"$label" was blocked by your permission settings.'
                : 'Sent to your PC: $label',
        kind: status == 'denied' ? StatusKind.failed : StatusKind.success,
      );
    } catch (e) {
      if (mounted) showStatusSnackBar(context, _errorOf(e, 'Could not run that action'), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _runningId = null);
    }
  }

  Future<Map<String, String>?> _askForValues(Map<String, dynamic> action, List<Map<String, dynamic>> params) {
    final controllers = {for (final p in params) p['name'] as String: TextEditingController()};
    final choices = <String, String>{for (final p in params) if (p['type'] == 'choice') p['name'] as String: (p['options'] as List).first as String};
    return showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(action['label'] as String, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 16),
            for (final p in params) ...[
              if (p['type'] == 'choice')
                DropdownButtonFormField<String>(
                  value: choices[p['name']],
                  decoration: InputDecoration(labelText: p['label'] as String),
                  items: [for (final o in (p['options'] as List)) DropdownMenuItem(value: o as String, child: Text(o[0].toUpperCase() + o.substring(1)))],
                  onChanged: (v) => setLocal(() => choices[p['name'] as String] = v!),
                )
              else
                TextField(
                  controller: controllers[p['name']],
                  autofocus: p == params.first,
                  minLines: p['multiline'] == true ? 3 : 1,
                  maxLines: p['multiline'] == true ? 6 : 1,
                  decoration: InputDecoration(labelText: p['label'] as String, hintText: p['placeholder'] as String?),
                ),
              const SizedBox(height: 14),
            ],
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(ctx, {
                  for (final p in params) p['name'] as String: p['type'] == 'choice' ? choices[p['name']]! : controllers[p['name']]!.text.trim(),
                }),
                child: const Text('Run on my PC', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final actions = (widget.group['actions'] as List).cast<Map<String, dynamic>>();
    return Scaffold(
      appBar: AppBar(title: Text(widget.group['label'] as String)),
      body: GridView.count(
        padding: const EdgeInsets.all(16),
        crossAxisCount: 2,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.25,
        children: [
          for (var i = 0; i < actions.length; i++) FadeSlideIn.stagger(index: i, child: _tile(actions[i])),
        ],
      ),
    );
  }

  Widget _tile(Map<String, dynamic> a) {
    final busy = _runningId == a['id'];
    return PressScale(
      child: Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: Color(0xFFE2E8F0))),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _runningId != null ? null : () => _run(a),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              busy
                  ? const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : Icon(_icons[a['icon']] ?? Icons.bolt, color: AppTheme.primaryBlue, size: 28),
              Text(a['label'] as String, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
            ]),
          ),
        ),
      ),
    );
  }
}

class HabitsScreen extends StatefulWidget {
  const HabitsScreen({super.key});

  @override
  State<HabitsScreen> createState() => _HabitsScreenState();
}

class _HabitsScreenState extends State<HabitsScreen> {
  List<Map<String, dynamic>> _habits = [];
  bool _loading = true;
  String? _error;
  int? _runningIndex;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await apiClient.get('/habits/');
      setState(() {
        _habits = (res.data as List).cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = _errorOf(e, 'Could not load your habits.');
        _loading = false;
      });
    }
  }

  Future<void> _run(int i) async {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('paired_device_id');
    if (!mounted) return;
    if (deviceId == null) {
      showStatusSnackBar(context, 'No PC is paired yet. Pair your desktop first.', kind: StatusKind.failed);
      return;
    }
    setState(() => _runningIndex = i);
    try {
      await apiClient.post('/commands/send', body: {'command': _habits[i]['habit'], 'device_id': deviceId});
      if (mounted) showStatusSnackBar(context, 'Sent to your PC. Track it in Chat or History.');
    } catch (e) {
      if (mounted) showStatusSnackBar(context, _errorOf(e, 'Could not run that habit'), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _runningIndex = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Smart Habits'), actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.textLight))))
              : _habits.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.auto_awesome_outlined, size: 56, color: Color(0xFFCBD5E1)),
                          SizedBox(height: 12),
                          Text('No habits yet', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
                          SizedBox(height: 6),
                          Text('Run a few tasks from Chat. The ones that succeed will show up here.', textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
                        ]),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: _habits.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, i) {
                        final h = _habits[i];
                        return FadeSlideIn.stagger(
                          index: i,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFE2E8F0))),
                            child: Row(children: [
                              Container(
                                width: 38,
                                height: 38,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                                child: Text('${h['frequency']}×', style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.primaryBlue)),
                              ),
                              const SizedBox(width: 12),
                              Expanded(child: Text(h['habit'] as String, style: const TextStyle(fontWeight: FontWeight.w600))),
                              _runningIndex == i
                                  ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                                  : IconButton.filled(
                                      onPressed: _runningIndex != null ? null : () => _run(i),
                                      icon: const Icon(Icons.play_arrow_rounded),
                                    ),
                            ]),
                          ),
                        );
                      },
                    ),
    );
  }
}
