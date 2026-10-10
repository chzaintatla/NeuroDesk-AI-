import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/tools/views/create_task_screen.dart';
import 'package:neurodesk/features/files/pc_files_screen.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/tools/views/apps_screen.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';
import 'package:neurodesk/core/i18n.dart';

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
  'send': Icons.send_rounded,
};

String _errorOf(Object e, String fallback) {
  if (e is DioException) {
    final d = e.response?.data;
    if (d is Map && d['detail'] is String) return d['detail'] as String;
    return 'Cannot reach the server. Check your connection and try again.';
  }
  return fallback;
}

/// One card on the Tools screen.
class _ToolCard {
  final String title;
  final String subtitle;
  final String category; // system | files | web | apps
  final IconData icon;
  final List<Color> colors;
  final Future<void> Function(BuildContext) open;
  const _ToolCard(this.title, this.subtitle, this.category, this.icon, this.colors, this.open);
}

class ToolsScreen extends ConsumerStatefulWidget {
  const ToolsScreen({super.key});

  @override
  ConsumerState<ToolsScreen> createState() => _ToolsScreenState();
}

class _ToolsScreenState extends ConsumerState<ToolsScreen> {
  List<Map<String, dynamic>> _groups = [];
  bool _loading = true;
  String? _error;
  String _filter = 'all';

  static const _screenIds = {'sys_screenshot', 'sys_vol_up', 'sys_vol_down', 'sys_mute'};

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
      if (!mounted) return;
      setState(() {
        _groups = ((res.data['groups']) as List).cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _errorOf(e, 'Could not load the tools.');
        _loading = false;
      });
    }
  }

  Map<String, dynamic>? _group(String id) {
    for (final g in _groups) {
      if (g['id'] == id) return g;
    }
    return null;
  }

  /// A catalog group, optionally narrowed to some of its actions, shown as its own list.
  Map<String, dynamic>? _view(String id, {required String label, required String description, bool Function(Map<String, dynamic>)? keep}) {
    final g = _group(id);
    if (g == null) return null;
    final actions = (g['actions'] as List).cast<Map<String, dynamic>>().where((a) => keep == null || keep(a)).toList();
    return {...g, 'label': label, 'description': description, 'actions': actions};
  }

  Future<void> _openGroup(BuildContext context, Map<String, dynamic>? group) async {
    if (group == null) {
      showStatusSnackBar(context, _error ?? 'Still loading your tools. Try again in a moment.', kind: StatusKind.failed);
      if (_error != null) _load();
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ActionsScreen(group: group)));
  }

  List<_ToolCard> _cards() => [
        _ToolCard('File Operations', 'Browse your PC, send files', 'files', Icons.folder_rounded, const [Color(0xFF34D399), Color(0xFF059669)],
            (c) async => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const PcFilesScreen()))),
        _ToolCard('App Control', 'Open, close, control apps', 'apps', Icons.apps_rounded, const [Color(0xFFFBBF24), Color(0xFFF97316)],
            (c) async => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const AppsScreen()))),
        _ToolCard('Web Automation', 'Browse, search, extract data', 'web', Icons.language, const [Color(0xFF38BDF8), Color(0xFF2563EB)],
            (c) => _openGroup(c, _view('browser', label: tr('Web Automation'), description: 'Browse, search and open sites'))),
        _ToolCard('System Tasks', 'Control system settings', 'system', Icons.settings_rounded, const [Color(0xFFA78BFA), Color(0xFF7C3AED)],
            (c) => _openGroup(c, _view('system', label: tr('System Tasks'), description: 'Lock, sleep, restart and more', keep: (a) => !_screenIds.contains(a['id'])))),
        _ToolCard('Screen & Input', 'Mouse, keyboard, screenshots', 'system', Icons.desktop_windows_rounded, const [Color(0xFF60A5FA), Color(0xFF2563EB)],
            (c) => _openGroup(c, _view('system', label: tr('Screen & Input'), description: 'Screenshots and volume', keep: (a) => _screenIds.contains(a['id'])))),
        _ToolCard('Automation', 'Create custom workflows', 'apps', Icons.auto_fix_high_rounded, const [Color(0xFFFB923C), Color(0xFFEA580C)],
            (c) async => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const CreateTaskScreen()))),
        _ToolCard('Email', 'Compose and open mail', 'web', Icons.mail_rounded, const [Color(0xFFF472B6), Color(0xFFDB2777)],
            (c) => _openGroup(c, _view('email', label: tr('Email'), description: 'Compose and open mail'))),
        _ToolCard('Smart Habits', 'Your most-used commands', 'apps', Icons.auto_awesome, const [Color(0xFFA78BFA), Color(0xFF6D4AFF)],
            (c) async => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const HabitsScreen()))),
        _ToolCard('Schedules', 'Run tasks on a timetable', 'apps', Icons.schedule_rounded, const [Color(0xFF2DD4BF), Color(0xFF0D9488)],
            (c) async => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const SchedulesScreen()))),
      ];

  static const _chips = [('all', 'All'), ('system', 'System'), ('files', 'Files'), ('web', 'Web'), ('apps', 'Apps')];

  @override
  Widget build(BuildContext context) {
    final cards = _cards().where((c) => _filter == 'all' || c.category == _filter).toList();
    final dark = isDark(context);
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              children: [
                Row(
                  children: [
                    Expanded(child: Text(tr('Tools'), style: TextStyle(fontSize: 34, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                    Container(
                      decoration: BoxDecoration(color: dark ? const Color(0xFF1B1945) : const Color(0xFFEFEBFF), borderRadius: BorderRadius.circular(14)),
                      child: IconButton(
                        tooltip: tr('Profile'),
                        icon: Icon(Icons.person_outline_rounded, color: accentOf(context)),
                        onPressed: () => ref.read(mainTabProvider.notifier).go(MainTab.profile),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 44,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _chips.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (context, i) {
                      final selected = _filter == _chips[i].$1;
                      return GestureDetector(
                        onTap: () => setState(() => _filter = _chips[i].$1),
                        child: AnimatedContainer(
                          duration: kAnimFast,
                          padding: const EdgeInsets.symmetric(horizontal: 22),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            gradient: selected ? AppTheme.brandGradient : null,
                            color: selected ? null : (dark ? const Color(0xFF17153B) : const Color(0xFFEEEAFB)),
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: selected ? [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 4))] : null,
                          ),
                          child: Text(tr(_chips[i].$2), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: selected ? Colors.white : AppTheme.textLight)),
                        ),
                      );
                    },
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
                      child: Row(children: [
                        const Icon(Icons.cloud_off, color: Colors.red, size: 20),
                        const SizedBox(width: 10),
                        Expanded(child: Text(tr(_error!), style: const TextStyle(color: Colors.red, fontSize: 13))),
                        TextButton(onPressed: _load, child: Text(tr('Retry'))),
                      ]),
                    ),
                  ),
                const SizedBox(height: 18),
                AnimatedSwitcher(
                  duration: kAnimMedium,
                  child: GridView.builder(
                    key: ValueKey(_filter),
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 14, crossAxisSpacing: 14, childAspectRatio: MediaQuery.sizeOf(context).width < 360 ? 0.78 : 0.98),
                    itemCount: cards.length,
                    itemBuilder: (context, i) {
                      final c = cards[i];
                      return FadeSlideIn.stagger(
                        index: i,
                        child: PressScale(
                          child: SoftCard(
                            padding: const EdgeInsets.all(16),
                            onTap: () => c.open(context),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                GradientIcon(icon: c.icon, colors: c.colors, size: 54),
                                const Spacer(),
                                Text(tr(c.title), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.textDark, height: 1.2)),
                                const SizedBox(height: 4),
                                Text(tr(c.subtitle), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: AppTheme.textLight, height: 1.3)),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                if (_loading)
                  const Padding(padding: EdgeInsets.only(top: 18), child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)))),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const _choiceLabels = {
  'neurodesk': 'NeuroDesk mail (sends now, no PC needed)',
  'gmail': 'Gmail in my browser (from my own address)',
  'outlook': 'Outlook on my PC (from my own address)',
};

String _choiceLabel(String o) => _choiceLabels[o] ?? (o.isEmpty ? o : o[0].toUpperCase() + o.substring(1));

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
      showStatusSnackBar(context, tr('No PC is paired yet. Pair your desktop first.'), kind: StatusKind.failed);
      return;
    }
    setState(() => _runningId = action['id'] as String);
    // wait for the real outcome (asking for approval right here if needed), then say what happened
    final outcome = await runActionAndWait(context, action['id'] as String, values);
    if (!mounted) return;
    setState(() => _runningId = null);
    final text = outcome.ok ? (outcome.message.isEmpty ? 'Done: ${action['label']}' : outcome.message) : outcome.message;
    showStatusSnackBar(context, text, kind: outcome.ok ? StatusKind.success : StatusKind.failed);
  }

  Future<Map<String, String>?> _askForValues(Map<String, dynamic> action, List<Map<String, dynamic>> params) {
    final controllers = {for (final p in params) p['name'] as String: TextEditingController()};
    final choices = <String, String>{for (final p in params) if (p['type'] == 'choice') p['name'] as String: (p['options'] as List).first as String};
    final missing = <String>{};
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
                  isExpanded: true,
                  initialValue: choices[p['name']],
                  decoration: InputDecoration(labelText: p['label'] as String),
                  items: [for (final o in (p['options'] as List)) DropdownMenuItem(value: o as String, child: Text(_choiceLabel(o)))],
                  onChanged: (v) => setLocal(() => choices[p['name'] as String] = v!),
                )
              else
                TextField(
                  controller: controllers[p['name']],
                  autofocus: p == params.first,
                  minLines: p['multiline'] == true ? 3 : 1,
                  maxLines: p['multiline'] == true ? 6 : 1,
                  keyboardType: p['name'] == 'to' ? TextInputType.emailAddress : null,
                  onChanged: (_) => setLocal(() => missing.remove(p['name'])),
                  decoration: InputDecoration(
                    labelText: '${p['label']}${p['required'] == true ? ' *' : ''}',
                    hintText: p['placeholder'] as String?,
                    errorText: missing.contains(p['name']) ? 'Required' : null,
                  ),
                ),
              const SizedBox(height: 14),
            ],
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () {
                  final empty = {for (final p in params) if (p['required'] == true && p['type'] != 'choice' && controllers[p['name']]!.text.trim().isEmpty) p['name'] as String};
                  if (empty.isNotEmpty) {
                    setLocal(() => missing.addAll(empty));
                    return;
                  }
                  Navigator.pop(ctx, {
                    for (final p in params) p['name'] as String: p['type'] == 'choice' ? choices[p['name']]! : controllers[p['name']]!.text.trim(),
                  });
                },
                child: Text(action['id'] == 'mail_send' ? (choices['via'] == 'neurodesk' ? 'Send email' : 'Send from my PC') : 'Run on my PC', style: const TextStyle(fontWeight: FontWeight.bold)),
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
        color: AppTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: AppTheme.border)),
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
      showStatusSnackBar(context, tr('No PC is paired yet. Pair your desktop first.'), kind: StatusKind.failed);
      return;
    }
    setState(() => _runningIndex = i);
    try {
      await apiClient.post('/commands/send', body: {'command': _habits[i]['habit'], 'device_id': deviceId});
      if (mounted) showStatusSnackBar(context, tr('Sent to your PC. Track it in Chat or History.'));
    } catch (e) {
      if (mounted) showStatusSnackBar(context, _errorOf(e, 'Could not run that habit'), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _runningIndex = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('Smart Habits')), actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(tr(_error!), textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.textLight))))
              : _habits.isEmpty
                  ? Center(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.auto_awesome_outlined, size: 56, color: Color(0xFFCBD5E1)),
                          SizedBox(height: 12),
                          Text(tr('No habits yet'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
                          SizedBox(height: 6),
                          Text(tr('Run a few tasks from Chat. The ones that succeed will show up here.'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
                        ]),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: _habits.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, i) {
                        final h = _habits[i];
                        return FadeSlideIn.stagger(
                          index: i,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppTheme.border)),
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
