import 'dart:async';
import 'package:neurodesk/features/tools/views/form_fill_screen.dart';
import 'package:dio/dio.dart';
import 'package:neurodesk/core/network/task_origin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/tools/views/create_task_screen.dart';
import 'package:neurodesk/features/files/pc_files_screen.dart';
import 'package:neurodesk/features/remote_desktop/presentation/screens/remote_desktop_screen.dart';
import 'package:neurodesk/features/remote_view/remote_view_screen.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/tools/views/apps_screen.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/chat/run_in_chat.dart';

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
  final String category; // system | files | web | screen | email | apps | automation
  final IconData icon;
  final List<Color> colors;
  final Future<void> Function(BuildContext) open;
  final int? count; // actions in its catalog group
  final String? badge; // shown instead of a count
  const _ToolCard(this.title, this.subtitle, this.category, this.icon, this.colors, this.open, {this.count, this.badge});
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
  bool _searching = false;
  String _query = '';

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

  int _count(String id, {bool Function(Map<String, dynamic>)? keep}) {
    final g = _group(id);
    if (g == null) return 0;
    return (g['actions'] as List).cast<Map<String, dynamic>>().where((a) => keep == null || keep(a)).length;
  }

  List<_ToolCard> _cards() => [
        _ToolCard('File Operations', 'Browse your PC, send files', 'files', Icons.folder_rounded, NeuroColors.files,
            (c) async => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const PcFilesScreen())), badge: 'Browse'),
        _ToolCard('Remote Desktop', 'See and control your whole PC', 'screen', Icons.screen_share_rounded, NeuroColors.screen, (c) async {
          final id = (await SharedPreferences.getInstance()).getInt('paired_device_id');
          if (!c.mounted) return;
          if (id == null) {
            showStatusSnackBar(c, 'Pair a PC first (scan its QR code).', kind: StatusKind.failed);
            return;
          }
          await Navigator.of(c).push(MaterialPageRoute(builder: (_) => RemoteDesktopScreen(deviceId: id)));
        }, badge: 'Live'),
        _ToolCard('Remote View', 'See and use your PC browser', 'screen', Icons.cast_connected_rounded, NeuroColors.screen, (c) async {
          final id = (await SharedPreferences.getInstance()).getInt('paired_device_id');
          if (!c.mounted) return;
          if (id == null) {
            showStatusSnackBar(c, 'Pair a PC first (scan its QR code).', kind: StatusKind.failed);
            return;
          }
          await Navigator.of(c).push(MaterialPageRoute(builder: (_) => RemoteViewScreen(deviceId: id)));
        }, badge: 'Live'),
        _ToolCard('App Control', 'Open, close and arrange apps', 'apps', Icons.apps_rounded, NeuroColors.apps,
            (c) async => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const AppsScreen())), badge: 'Apps'),
        _ToolCard('Web Automation', 'Browse, search, open sites', 'web', Icons.language, NeuroColors.web,
            (c) => _openGroup(c, _view('browser', label: tr('Web Automation'), description: 'Browse, search and open sites')), count: _count('browser')),
        _ToolCard('System Tasks', 'Lock, sleep, restart and more', 'system', Icons.settings_rounded, NeuroColors.system,
            (c) => _openGroup(c, _view('system', label: tr('System Tasks'), description: 'Lock, sleep, restart and more', keep: (a) => !_screenIds.contains(a['id']))),
            count: _count('system', keep: (a) => !_screenIds.contains(a['id']))),
        _ToolCard('Screen & Input', 'Screenshots and volume', 'screen', Icons.desktop_windows_rounded, NeuroColors.screen,
            (c) => _openGroup(c, _view('system', label: tr('Screen & Input'), description: 'Screenshots and volume', keep: (a) => _screenIds.contains(a['id']))),
            count: _count('system', keep: (a) => _screenIds.contains(a['id']))),
        _ToolCard('Automation', 'Create custom tasks', 'automation', Icons.auto_fix_high_rounded, NeuroColors.automation,
            (c) async => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const CreateTaskScreen())), badge: 'New'),
        _ToolCard('Email', 'Compose and open mail', 'email', Icons.mail_rounded, NeuroColors.email,
            (c) => _openGroup(c, _view('email', label: tr('Email'), description: 'Compose and open mail')), count: _count('email')),
      ];

  static const _chips = [('all', 'All'), ('system', 'System'), ('files', 'Files'), ('web', 'Web'), ('screen', 'Screen'), ('email', 'Email'), ('apps', 'Apps'), ('automation', 'Automation')];

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final cards = _cards()
        .where((c) => _filter == 'all' || c.category == _filter)
        .where((c) => q.isEmpty || '${tr(c.title)} ${tr(c.subtitle)} ${c.title} ${c.subtitle}'.toLowerCase().contains(q))
        .toList();
    final narrow = MediaQuery.sizeOf(context).width < 360;
    return Scaffold(
      backgroundColor: Colors.transparent,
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
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(tr('Tools'), style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: NeuroColors.title(context))),
                        Text(tr('Control your PC from here'), style: TextStyle(fontSize: 14, color: NeuroColors.muted(context))),
                      ]),
                    ),
                    Tooltip(
                      message: tr('Search tools'),
                      child: GlassCard(
                        radius: 14,
                        padding: const EdgeInsets.all(10),
                        onTap: () => setState(() {
                          _searching = !_searching;
                          if (!_searching) _query = '';
                        }),
                        child: Icon(_searching ? Icons.close_rounded : Icons.search_rounded, color: NeuroColors.accent(context)),
                      ),
                    ),
                  ],
                ),
                AnimatedSize(
                  duration: kAnimFast,
                  child: _searching
                      ? Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: GlassSearchField(hint: tr('Search tools'), onChanged: (v) => setState(() => _query = v)),
                        )
                      : const SizedBox(width: double.infinity),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    itemCount: _chips.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, i) => NeuroChip(label: _chips[i].$2, selected: _filter == _chips[i].$1, onTap: () => setState(() => _filter = _chips[i].$1)),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: GlassCard(
                      borderColor: Colors.red.withValues(alpha: 0.35),
                      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                      child: Row(children: [
                        const Icon(Icons.cloud_off, color: Color(0xFFDC2626), size: 20),
                        const SizedBox(width: 10),
                        Expanded(child: Text(tr(_error!), style: const TextStyle(color: Color(0xFFDC2626), fontSize: 13))),
                        TextButton(onPressed: _load, child: Text(tr('Retry'))),
                      ]),
                    ),
                  ),
                if (_filter == 'all' && q.isEmpty) ...[
                  const SizedBox(height: 24),
                  const SectionTitle('Pinned'),
                  Row(children: [
                    Expanded(child: FadeSlideIn.stagger(index: 0, step: const Duration(milliseconds: 40), offset: const Offset(0, 12), child: _pinned('Smart Habits', 'Your most-used commands', Icons.auto_awesome, NeuroColors.habits, const HabitsScreen()))),
                    const SizedBox(width: 12),
                    Expanded(child: FadeSlideIn.stagger(index: 1, step: const Duration(milliseconds: 40), offset: const Offset(0, 12), child: _pinned('Schedules', 'Run tasks on a timetable', Icons.schedule_rounded, NeuroColors.schedules, const SchedulesScreen()))),
                  ]),
                ],
                const SizedBox(height: 24),
                SectionTitle(_filter == 'all' ? 'All tools' : _chips.firstWhere((c) => c.$1 == _filter).$2),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: cards.isEmpty
                      ? Padding(
                          key: const ValueKey('none'),
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Center(child: Text(tr('No tools match.'), style: TextStyle(color: NeuroColors.muted(context)))),
                        )
                      : GridView.builder(
                          key: ValueKey('$_filter$q'),
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 12, crossAxisSpacing: 12, mainAxisExtent: narrow ? 168 : 158),
                          itemCount: cards.length,
                          itemBuilder: (context, i) => FadeSlideIn.stagger(index: i, step: const Duration(milliseconds: 40), offset: const Offset(0, 12), child: _toolCard(cards[i])),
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

  Widget _toolCard(_ToolCard c) {
    final badge = c.count != null ? (c.count == 0 ? null : trf('{n} actions', {'n': c.count})) : (c.badge == null ? null : tr(c.badge!));
    return GlassCard(
      onTap: () => c.open(context),
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconTile(icon: c.icon, colors: c.colors, size: 48),
          const Spacer(),
          if (badge != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: c.colors.last.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
              child: Text(badge, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: isDark(context) ? c.colors.first : c.colors.last)),
            ),
        ]),
        const Spacer(),
        Text(tr(c.title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
        const SizedBox(height: 2),
        Text(tr(c.subtitle), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: NeuroColors.muted(context), height: 1.3)),
      ]),
    );
  }

  /// Wide gradient card for the pinned tools.
  Widget _pinned(String title, String sub, IconData icon, List<Color> colors, Widget screen) => SizedBox(
        height: 108,
        child: GlassCard(
          gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
          padding: const EdgeInsets.all(14),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.22), borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: Colors.white, size: 20),
            ),
            const Spacer(),
            Text(tr(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
            Text(tr(sub), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 12)),
          ]),
        ),
      );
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

class _ActionsScreenState extends State<ActionsScreen> with TaskOriginScreen<ActionsScreen> {
  @override
  String get originSurface => 'other_tool';
  @override
  String get originRoute => 'tools/actions';

  String? _runningId;

  /// One-line hints and colours per catalog action (falls back to the group's colour).
  static const _hints = {
    'sys_lock': 'Locks the screen right away',
    'sys_sleep': 'Puts the PC to sleep',
    'sys_info': 'CPU, RAM, storage',
    'sys_restart': 'Restarts the PC',
    'sys_shutdown': 'Turns the PC off',
    'sys_cancel': 'Stops a pending shutdown',
    'sys_screenshot': 'Capture the PC screen into the chat',
    'web_open': 'Opens in your default browser',
    'web_search': 'Searches Google on your PC',
    'web_youtube': 'Search videos on YouTube',
    'mail_send': 'Write and send an email',
    'mail_compose': 'Opens a Gmail draft on your PC',
    'mail_gmail': 'Opens Gmail in the browser',
    'mail_outlook': 'Opens Outlook mail',
  };
  static const _colors = <String, List<Color>>{
    'sys_restart': NeuroColors.amber,
    'sys_shutdown': NeuroColors.danger,
    'sys_cancel': NeuroColors.habits,
    'sys_info': NeuroColors.screen,
    'mail_gmail': [Color(0xFFF87171), Color(0xFFDC2626)],
    'mail_outlook': [Color(0xFF60A5FA), Color(0xFF2563EB)],
    'web_youtube': [Color(0xFFF87171), Color(0xFFDC2626)],
    'web_gmail': [Color(0xFFFB923C), Color(0xFFEA4335)],
    'web_github': [Color(0xFF6B7280), Color(0xFF111827)],
    'web_maps': [Color(0xFF34D399), Color(0xFF16A34A)],
  };
  static const _power = {'sys_restart', 'sys_shutdown', 'sys_cancel'};
  static const _favorites = ['web_youtube', 'web_gmail', 'web_github', 'web_maps'];
  static const _volume = {'sys_vol_up', 'sys_vol_down', 'sys_mute'};

  List<Color> get _groupColors => switch (widget.group['id']) {
        'browser' => NeuroColors.web,
        'email' => NeuroColors.email,
        _ => (widget.group['label'] as String).contains('Screen') ? NeuroColors.screen : NeuroColors.system,
      };

  IconData get _groupIcon => switch (widget.group['id']) {
        'browser' => Icons.language,
        'email' => Icons.mail_rounded,
        _ => (widget.group['label'] as String).contains('Screen') ? Icons.desktop_windows_rounded : Icons.settings_rounded,
      };

  Future<void> _run(Map<String, dynamic> action) async {
    if (_runningId != null) return;
    final params = (action['params'] as List).cast<Map<String, dynamic>>();
    var values = <String, String>{};
    if (params.isNotEmpty) {
      final collected = await _askForValues(action, params);
      if (collected == null) return;
      values = collected;
    }
    if (const {'sys_restart', 'sys_shutdown'}.contains(action['id'])) {
      if (!mounted || await _confirmPower(action) != true) return;
    }
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('paired_device_id');
    if (!mounted) return;
    if (deviceId == null) {
      showActionResult(context, tr('No PC is paired yet. Pair your desktop first.'), ok: false);
      return;
    }
    setState(() => _runningId = action['id'] as String);
    // run it in the chat: the request, its progress, any approval and the result are saved there
    final details = values.entries.where((e) => e.value.trim().isNotEmpty).map((e) => e.value.trim()).join(' · ');
    final prompt = details.isEmpty ? action['label'] as String : '${action['label']}: $details';
    final error = await runActionInChat(context, deviceId: deviceId, action: action['id'] as String, params: values, prompt: prompt);
    if (!mounted) return;
    setState(() => _runningId = null);
    if (error != null) {
      showActionResult(context, error, ok: false, retry: () => _run(action));
    } else {
      showActionResult(context, trf('{a} sent to your PC', {'a': tr(action['label'] as String)}));
    }
  }

  /// Restart / shut down: a sheet that counts down 10 seconds, then goes ahead unless cancelled.
  Future<bool?> _confirmPower(Map<String, dynamic> action) {
    final shutdown = action['id'] == 'sys_shutdown';
    return showModalBottomSheet<bool>(
      context: context,
      isDismissible: true,
      builder: (ctx) => _PowerCountdown(label: tr(action['label'] as String), shutdown: shutdown),
    );
  }

  Future<List<String>> _recents(String id) async {
    try {
      return (await SharedPreferences.getInstance()).getStringList('recent_$id') ?? [];
    } catch (_) {
      return [];
    }
  }

  Future<void> _remember(String id, String v) async {
    if (v.trim().isEmpty) return;
    try {
      final p = await SharedPreferences.getInstance();
      final list = [v.trim(), ...(p.getStringList('recent_$id') ?? []).where((x) => x != v.trim())].take(5).toList();
      await p.setStringList('recent_$id', list);
    } catch (_) {}
  }

  Future<Map<String, String>?> _askForValues(Map<String, dynamic> action, List<Map<String, dynamic>> params) async {
    final id = action['id'] as String;
    final recents = await _recents(id);
    if (!mounted) return null;
    final controllers = {for (final p in params) p['name'] as String: TextEditingController()};
    final choices = <String, String>{for (final p in params) if (p['type'] == 'choice') p['name'] as String: (p['options'] as List).first as String};
    final missing = <String>{};
    final single = params.length == 1 && params.first['type'] != 'choice' ? params.first['name'] as String : null;
    final isMail = id.startsWith('mail_');
    final result = await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                IconTile(icon: _icons[action['icon']] ?? Icons.bolt, colors: _colors[id] ?? _groupColors, size: 40),
                const SizedBox(width: 12),
                Expanded(child: Text(tr(action['label'] as String), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx)))),
              ]),
              const SizedBox(height: 16),
              for (final p in params) ...[
                if (p['type'] == 'choice')
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: choices[p['name']],
                    decoration: InputDecoration(labelText: tr(p['label'] as String)),
                    items: [for (final o in (p['options'] as List)) DropdownMenuItem(value: o as String, child: Text(tr(_choiceLabel(o))))],
                    onChanged: (v) => setLocal(() => choices[p['name'] as String] = v!),
                  )
                else
                  TextField(
                    controller: controllers[p['name']],
                    autofocus: p == params.first,
                    minLines: p['multiline'] == true ? 4 : 1,
                    maxLines: p['multiline'] == true ? 8 : 1,
                    keyboardType: p['name'] == 'to' ? TextInputType.emailAddress : (p['name'] == 'url' ? TextInputType.url : null),
                    textCapitalization: p['multiline'] == true || p['name'] == 'subject' ? TextCapitalization.sentences : TextCapitalization.none,
                    onChanged: (_) => setLocal(() => missing.remove(p['name'])),
                    decoration: InputDecoration(
                      labelText: '${tr(p['label'] as String)}${p['required'] == true ? ' *' : ''}',
                      hintText: p['placeholder'] == null ? null : tr(p['placeholder'] as String),
                      errorText: missing.contains(p['name']) ? tr('Required') : null,
                    ),
                  ),
                const SizedBox(height: 14),
              ],
              if (isMail && controllers.containsKey('body'))
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: NeuroChip(
                      label: 'Let AI write it',
                      icon: Icons.auto_awesome,
                      selected: false,
                      onTap: () {
                        // the chat's AI writes the email from the subject and sends it the same way
                        final to = controllers['to']?.text.trim() ?? '';
                        final subject = controllers['subject']?.text.trim() ?? '';
                        Navigator.pop(ctx, {'__ai__': 'Write an email${to.isEmpty ? '' : ' to $to'}${subject.isEmpty ? '' : ' about "$subject"'} and send it'});
                      },
                    ),
                  ),
                ),
              if (single != null && recents.isNotEmpty) ...[
                Text(tr('Recent'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: NeuroColors.muted(ctx))),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final r in recents)
                    NeuroChip(
                      label: r,
                      icon: Icons.history_rounded,
                      selected: false,
                      onTap: () => setLocal(() {
                        controllers[single]!.text = r;
                        missing.remove(single);
                      }),
                    ),
                ]),
                const SizedBox(height: 16),
              ],
              GradientPillButton(
                expand: true,
                label: id == 'mail_send' ? (choices['via'] == 'neurodesk' ? 'Send email' : 'Send from my PC') : 'Run on my PC',
                onTap: () {
                  final empty = {for (final p in params) if (p['required'] == true && p['type'] != 'choice' && controllers[p['name']]!.text.trim().isEmpty) p['name'] as String};
                  if (empty.isNotEmpty) {
                    setLocal(() => missing.addAll(empty));
                    return;
                  }
                  Navigator.pop(ctx, {
                    for (final p in params) p['name'] as String: p['type'] == 'choice' ? choices[p['name']]! : controllers[p['name']]!.text.trim(),
                  });
                },
              ),
            ]),
          ),
        ),
      ),
    );
    if (result == null) return null;
    if (result.containsKey('__ai__')) {
      if (mounted) runCommandInChat(context, result['__ai__']!);
      return null;
    }
    if (single != null) _remember(id, result[single] ?? '');
    return result;
  }

  /// "Need something else?" → describe it, and it runs in the chat.
  Future<void> _askAi() async {
    final c = TextEditingController();
    final text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Describe what you need'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx))),
          const SizedBox(height: 4),
          Text(trf('NeuroDesk AI will do it on your PC ({g}).', {'g': tr(widget.group['label'] as String)}), style: TextStyle(fontSize: 13, color: NeuroColors.muted(ctx))),
          const SizedBox(height: 14),
          TextField(controller: c, autofocus: true, minLines: 2, maxLines: 5, textCapitalization: TextCapitalization.sentences, decoration: InputDecoration(hintText: tr('e.g. open my downloads and sort by date'))),
          const SizedBox(height: 14),
          GradientPillButton(expand: true, label: 'Ask NeuroDesk', icon: Icons.auto_awesome, onTap: () => Navigator.pop(ctx, c.text.trim())),
        ]),
      ),
    );
    if (text != null && text.isNotEmpty && mounted) await runCommandInChat(context, text);
  }

  @override
  Widget build(BuildContext context) {
    final actions = (widget.group['actions'] as List).cast<Map<String, dynamic>>();
    final screen = actions.isNotEmpty && actions.every((a) => a['id'] == 'sys_screenshot' || _volume.contains(a['id']));
    final favorites = actions.where((a) => _favorites.contains(a['id'])).toList();
    final volume = actions.where((a) => _volume.contains(a['id'])).toList();
    final shot = actions.where((a) => a['id'] == 'sys_screenshot').toList();
    final power = actions.where((a) => _power.contains(a['id'])).toList();
    final rest = actions.where((a) => !_favorites.contains(a['id']) && !_volume.contains(a['id']) && a['id'] != 'sys_screenshot' && !_power.contains(a['id'])).toList();
    var i = 0;
    Widget enter(Widget w) => FadeSlideIn.stagger(index: i++, step: const Duration(milliseconds: 40), offset: const Offset(0, 12), child: w);
    Widget grid(List<Map<String, dynamic>> list) => GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          crossAxisCount: 2,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.45,
          children: [for (final a in list) enter(_tile(a))],
        );

    return NeuroScaffold(
      title: tr(widget.group['label'] as String),
      subtitle: widget.group['description'] == null ? null : tr(widget.group['description'] as String),
      leadingTile: IconTile(icon: _groupIcon, colors: _groupColors, size: 44),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          // Web Automation: filling a web form is part of it (NeuroDesk fills, you review and approve in the chat)
          if (widget.group['id'] == 'browser') ...[enter(_formCard()), const SizedBox(height: 16)],
          if (shot.isNotEmpty) ...[enter(_screenshotCard(shot.first)), const SizedBox(height: 12)],
          if (volume.isNotEmpty) ...[enter(_volumeCard(volume)), const SizedBox(height: 24)],
          if (favorites.isNotEmpty) ...[
            const SectionTitle('Favorites'),
            enter(SizedBox(
              height: 92,
              child: Row(children: [
                for (final (k, a) in favorites.indexed) ...[
                  if (k > 0) const SizedBox(width: 10),
                  Expanded(child: _favorite(a)),
                ],
              ]),
            )),
            const SizedBox(height: 24),
          ],
          if (rest.isNotEmpty) ...[
            if (power.isNotEmpty || favorites.isNotEmpty) SectionTitle(power.isNotEmpty ? 'Safe' : 'Actions'),
            grid(rest),
            const SizedBox(height: 24),
          ],
          if (power.isNotEmpty) ...[
            SectionTitle('Power', trailing: Icon(Icons.warning_amber_rounded, size: 18, color: NeuroColors.amber.last)),
            grid(power),
            const SizedBox(height: 24),
          ],
          if (!screen || actions.isEmpty) enter(AskAiCard(onTap: _askAi)) else enter(AskAiCard(onTap: _askAi, text: 'Mouse, keyboard or anything else? Describe it')),
        ],
      ),
    );
  }

  Widget _formCard() => SizedBox(
        height: 96,
        child: GlassCard(
          key: const ValueKey('fill-a-web-form'),
          gradient: const LinearGradient(colors: NeuroColors.web, begin: Alignment.topLeft, end: Alignment.bottomRight),
          padding: const EdgeInsets.all(14),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FormFillScreen())),
          child: Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.22), borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.assignment_rounded, color: Colors.white, size: 26),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr('Fill a web form'), style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
                Text(tr('NeuroDesk fills it, you review and approve'), maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.92), fontSize: 12.5, height: 1.3)),
              ]),
            ),
            const Icon(Icons.chevron_right, color: Colors.white),
          ]),
        ),
      );

  Widget _tile(Map<String, dynamic> a) => ActionCard(
        icon: _icons[a['icon']] ?? Icons.bolt,
        colors: _colors[a['id']] ?? _groupColors,
        title: a['label'] as String,
        hint: _hints[a['id']],
        busy: _runningId == a['id'],
        onTap: _runningId != null ? null : () => _run(a),
      );

  Widget _favorite(Map<String, dynamic> a) {
    final label = (a['label'] as String).replaceFirst(RegExp(r'^(Open|Search) '), '').replaceFirst('Google ', '');
    return GlassCard(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      onTap: _runningId != null ? null : () => _run(a),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        IconTile(icon: _icons[a['icon']] ?? Icons.public, colors: _colors[a['id']] ?? _groupColors, size: 40, busy: _runningId == a['id']),
        const SizedBox(height: 6),
        Text(tr(label), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
      ]),
    );
  }

  /// Full-width screenshot card. The picture itself arrives in the chat, where it can be saved or shared.
  Widget _screenshotCard(Map<String, dynamic> a) => GlassCard(
        onTap: _runningId != null ? null : () => _run(a),
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Container(
            width: 92,
            height: 64,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [NeuroColors.screen.first.withValues(alpha: 0.25), NeuroColors.screen.last.withValues(alpha: 0.18)]),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: NeuroColors.border(context)),
            ),
            child: Center(child: IconTile(icon: Icons.screenshot_monitor_rounded, colors: NeuroColors.screen, size: 40, busy: _runningId == a['id'])),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Take a screenshot'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
              const SizedBox(height: 2),
              Text(tr('Captures the PC screen and sends it to the chat, where you can save or share it'), maxLines: 3, style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context), height: 1.3)),
            ]),
          ),
        ]),
      );

  /// One card for volume: down, mute, up (the PC is told to step its volume; it does not report the level back).
  Widget _volumeCard(List<Map<String, dynamic>> v) {
    Map<String, dynamic>? by(String id) => v.where((a) => a['id'] == id).firstOrNull;
    Widget btn(String id, IconData icon, String label) {
      final a = by(id);
      if (a == null) return const SizedBox.shrink();
      final busy = _runningId == id;
      return Expanded(
        child: GlassCard(
          blur: false,
          radius: 14,
          padding: const EdgeInsets.symmetric(vertical: 12),
          onTap: _runningId != null ? null : () => _run(a),
          child: Column(children: [
            busy ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.2)) : Icon(icon, color: NeuroColors.accent(context), semanticLabel: tr(label)),
            const SizedBox(height: 4),
            Text(tr(label), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: NeuroColors.muted(context))),
          ]),
        ),
      );
    }

    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const IconTile(icon: Icons.volume_up_rounded, colors: NeuroColors.screen, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Volume'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
              Text(tr('Each tap changes the PC volume by one step'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        Row(children: [
          btn('sys_vol_down', Icons.volume_down_rounded, 'Lower'),
          const SizedBox(width: 10),
          btn('sys_mute', Icons.volume_off_rounded, 'Mute'),
          const SizedBox(width: 10),
          btn('sys_vol_up', Icons.volume_up_rounded, 'Louder'),
        ]),
      ]),
    );
  }
}

/// Restart / shut down confirmation: counts down from 10, then confirms by itself unless cancelled.
class _PowerCountdown extends StatefulWidget {
  const _PowerCountdown({required this.label, required this.shutdown});
  final String label;
  final bool shutdown;

  @override
  State<_PowerCountdown> createState() => _PowerCountdownState();
}

class _PowerCountdownState extends State<_PowerCountdown> {
  int _left = 10;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_left <= 1) {
        _t?.cancel();
        Navigator.pop(context, true);
      } else {
        setState(() => _left--);
      }
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.shutdown ? NeuroColors.danger : NeuroColors.amber;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: 96,
            height: 96,
            child: Stack(alignment: Alignment.center, children: [
              SizedBox.expand(
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 1, end: (_left - 1) / 10),
                  duration: const Duration(seconds: 1),
                  builder: (_, v, _) => CircularProgressIndicator(value: v, strokeWidth: 6, color: colors.last, backgroundColor: colors.last.withValues(alpha: 0.15)),
                ),
              ),
              Text('$_left', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: colors.last)),
            ]),
          ),
          const SizedBox(height: 16),
          Text(trf('{a} in {n} seconds', {'a': widget.label, 'n': _left}), textAlign: TextAlign.center, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
          const SizedBox(height: 6),
          Text(tr('Save your work on the PC first. Unsaved work may be lost.'), textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: NeuroColors.muted(context))),
          const SizedBox(height: 20),
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context, false), style: OutlinedButton.styleFrom(minimumSize: const Size(0, 50)), child: Text(tr('Cancel')))),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(backgroundColor: colors.last, minimumSize: const Size(0, 50)),
                child: Text(tr('Do it now'), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
          ]),
        ]),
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
  int? _doneIndex;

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
      if (!mounted) return;
      setState(() {
        _habits = (res.data as List).cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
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
      showActionResult(context, tr('No PC is paired yet. Pair your desktop first.'), ok: false);
      return;
    }
    setState(() => _runningIndex = i);
    try {
      await runCommandInChat(context, _habits[i]['habit'] as String);
      if (mounted) setState(() => _doneIndex = i);
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted && _doneIndex == i) setState(() => _doneIndex = null);
      });
    } catch (e) {
      if (mounted) showActionResult(context, _errorOf(e, 'Could not run that habit'), ok: false, retry: () => _run(i));
    } finally {
      if (mounted) setState(() => _runningIndex = null);
    }
  }

  static String _ago(String? iso) {
    final t = iso == null ? null : DateTime.tryParse(iso.endsWith('Z') || iso.contains('+') ? iso : '${iso}Z');
    if (t == null) return '';
    final d = DateTime.now().toUtc().difference(t.toUtc());
    if (d.inMinutes < 1) return tr('just now');
    if (d.inHours < 1) return trf('{n} min ago', {'n': d.inMinutes});
    if (d.inDays < 1) return trf('{n} h ago', {'n': d.inHours});
    return trf('{n} days ago', {'n': d.inDays});
  }

  @override
  Widget build(BuildContext context) {
    return NeuroScaffold(
      title: tr('Smart Habits'),
      subtitle: tr('Actions you use most — run them in one tap'),
      leadingTile: const IconTile(icon: Icons.auto_awesome, colors: NeuroColors.habits),
      actions: [IconButton(tooltip: tr('Refresh'), onPressed: _load, icon: Icon(Icons.refresh_rounded, color: NeuroColors.title(context)))],
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(tr(_error!), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context))),
                      const SizedBox(height: 12),
                      OutlinedButton(onPressed: _load, child: Text(tr('Try again'))),
                    ]),
                  ),
                )
              : _habits.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          const IconTile(icon: Icons.auto_awesome, colors: NeuroColors.habits, size: 72),
                          const SizedBox(height: 16),
                          Text(tr('No habits yet'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18, color: NeuroColors.title(context))),
                          const SizedBox(height: 6),
                          Text(tr('Run a few tasks from Chat. The ones that succeed will show up here.'), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context))),
                        ]),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                      itemCount: _habits.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, i) {
                        final h = _habits[i];
                        final text = h['habit'] as String;
                        final look = iconForTask(text);
                        final top = i < 3;
                        final ago = _ago(h['last_used'] as String?);
                        final meta = trf('Used {n} times', {'n': h['frequency']}) + (ago.isEmpty ? '' : ' · ${trf('last {t}', {'t': ago})}');
                        return FadeSlideIn.stagger(
                          index: i,
                          step: const Duration(milliseconds: 40),
                          offset: const Offset(0, 12),
                          child: GlassCard(
                            blur: false,
                            borderColor: top ? const Color(0xFFF59E0B).withValues(alpha: 0.4) : null,
                            padding: EdgeInsets.symmetric(horizontal: 14, vertical: top ? 16 : 12),
                            child: Row(children: [
                              IconTile(icon: look.icon, colors: look.colors, size: top ? 48 : 44),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Row(children: [
                                    Flexible(child: Text(sentenceCase(text), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: NeuroColors.title(context)))),
                                    if (top) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(color: const Color(0xFFF59E0B).withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8)),
                                        child: Text('🔥 ${tr('Top')}', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: isDark(context) ? const Color(0xFFFBBF24) : const Color(0xFFB45309))),
                                      ),
                                    ],
                                  ]),
                                  const SizedBox(height: 2),
                                  Text(meta, style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
                                ]),
                              ),
                              const SizedBox(width: 10),
                              RunButton(
                                state: _runningIndex == i ? 1 : (_doneIndex == i ? 2 : 0),
                                onTap: _runningIndex != null ? null : () => _run(i),
                              ),
                            ]),
                          ),
                        );
                      },
                    ),
    );
  }
}
