import '../../premium/premium.dart';
import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/config/agent_key.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/config/app_config.dart';
import '../../../core/profile_provider.dart';
import '../../../core/settings/app_settings.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/device_credential.dart';
import '../../../core/network/websocket_service.dart';
import '../../agent/services/agent_process_controller.dart';
import '../../dashboard/views/dashboard_shell.dart' show confirmLogout;
import 'browser_email_section.dart';

const _sections = <(String, String, String)>[
  ('general', 'General', 'assets/images/settings.svg'),
  ('agent', 'Agent', 'assets/images/agent.svg'),
  ('connection', 'Connection', 'assets/images/connection.svg'),
  ('permissions', 'Permissions', 'assets/images/security.svg'),
  ('defaults', 'Defaults', 'assets/images/automation.svg'),
  ('email', 'Browser email', 'assets/images/connection.svg'),
  ('security', 'Security', 'assets/images/security.svg'),
  ('account', 'Account', 'assets/images/about.svg'),
  ('advanced', 'Advanced', 'assets/images/advanced.svg'),
];

String _dataDir() => '${Platform.environment['LOCALAPPDATA'] ?? Platform.environment['USERPROFILE'] ?? '.'}${Platform.pathSeparator}NeuroDesk';
String _tempDir() => '${Directory.systemTemp.path}${Platform.pathSeparator}NeuroDesk';

String? _detail(String body) {
  try {
    final d = jsonDecode(body);
    if (d is Map && d['detail'] != null) return d['detail'].toString();
  } catch (_) {}
  return null;
}

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  String _section = 'general';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final q = GoRouterState.of(context).uri.queryParameters['section'];
    if (q != null && _sections.any((s) => s.$1 == q)) _section = q;
  }

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(screenWidth: MediaQuery.of(context).size.width, screenHeight: MediaQuery.of(context).size.height);
    final wide = responsive.screenWidth > 760;
    final body = switch (_section) {
      'agent' => const _AgentSection(),
      'connection' => const _ConnectionSection(),
      'permissions' => const _PermissionsSection(),
      'defaults' => const _DefaultsSection(),
      'email' => const BrowserEmailSection(),
      'security' => const _SecuritySection(),
      'account' => const _AccountSection(),
      'advanced' => const _AdvancedSection(),
      _ => const _GeneralSection(),
    };
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (wide)
            Container(
              width: 230,
              decoration: BoxDecoration(border: BorderDirectional(end: BorderSide(color: AppTheme.borderGrey))),
              child: ListView(padding: const EdgeInsets.all(16), children: [for (final s in _sections) _menu(s)]),
            ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.all(responsive.paddingMargin30),
              children: [
                const ProCard(),
                if (!wide)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: DropdownButtonFormField<String>(
                      initialValue: _section,
                      decoration: InputDecoration(labelText: tr('Section'), border: const OutlineInputBorder()),
                      items: [for (final s in _sections) DropdownMenuItem(value: s.$1, child: Text(tr(s.$2)))],
                      onChanged: (v) => setState(() => _section = v ?? 'general'),
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.all(28),
                  decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
                  child: body,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _menu((String, String, String) s) {
    final selected = s.$1 == _section;
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(color: selected ? AppTheme.secondaryBlue : Colors.transparent, borderRadius: BorderRadius.circular(8)),
      child: Material(
        color: Colors.transparent,
        child: ListTile(
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        leading: SvgPicture.asset(s.$3, colorFilter: ColorFilter.mode(selected ? AppTheme.accent : AppTheme.textLight, BlendMode.srcIn), width: 20, height: 20),
        title: Text(tr(s.$2), style: TextStyle(color: selected ? AppTheme.accent : AppTheme.textDark, fontWeight: selected ? FontWeight.w600 : FontWeight.normal)),
        onTap: () => setState(() => _section = s.$1),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ building blocks

Widget _title(String text, [String? sub]) => Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr(text), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
        if (sub != null) ...[const SizedBox(height: 4), Text(tr(sub), style: TextStyle(color: AppTheme.textLight, fontSize: 13))],
      ]),
    );

Widget _row(String label, Widget trailing, {String? help}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr(label), style: TextStyle(fontSize: 14, color: AppTheme.textDark)),
            if (help != null) Text(tr(help), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
          ]),
        ),
        const SizedBox(width: 16),
        trailing,
      ]),
    );

// the value fills the right half and is aligned to its end, like the controls of the other rows
Widget _info(String label, String value) => _row(label, Expanded(child: SelectableText(value, textAlign: TextAlign.end, style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w600))));

void _snack(BuildContext context, String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

// ------------------------------------------------------------------ General

class _GeneralSection extends ConsumerWidget {
  const _GeneralSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final notifier = ref.read(appSettingsProvider.notifier);
    final agent = ref.watch(agentProcessProvider);
    final offset = DateTime.now().timeZoneOffset;
    final tz = '${DateTime.now().timeZoneName} (UTC${offset.isNegative ? '-' : '+'}${offset.inHours.abs().toString().padLeft(2, '0')}:${(offset.inMinutes.abs() % 60).toString().padLeft(2, '0')})';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _title('General Settings'),
      _row('Theme', SegmentedButton<ThemeMode>(
        segments: [
          ButtonSegment(value: ThemeMode.system, label: Text(tr('System')), icon: const Icon(Icons.brightness_auto, size: 16)),
          ButtonSegment(value: ThemeMode.light, label: Text(tr('Light')), icon: const Icon(Icons.light_mode, size: 16)),
          ButtonSegment(value: ThemeMode.dark, label: Text(tr('Dark')), icon: const Icon(Icons.dark_mode, size: 16)),
        ],
        selected: {settings.themeMode},
        onSelectionChanged: (v) => notifier.setThemeMode(v.first),
      )),
      _row('Language', DropdownButton<String>(
        value: settings.language,
        items: [for (final e in AppSettings.supportedLanguages.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
        onChanged: (v) => v == null ? null : notifier.setLanguage(v),
      ), help: 'Requests you type can be in any language; the app\'s own words follow this.'),
      _row('Start NeuroDesk when Windows starts', Switch(
        value: agent.autostart,
        onChanged: (v) => ref.read(agentProcessProvider.notifier).setAutostart(v),
      ), help: 'The app and its agent start at sign-in, so tasks from your phone can run.'),
      _info('Time zone', tz),
      Text(tr('Schedules use this PC\'s time zone. Change it in Windows Settings > Time & language.'), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
    ]);
  }
}

// ------------------------------------------------------------------ Agent

class _AgentSection extends ConsumerStatefulWidget {
  const _AgentSection();

  @override
  ConsumerState<_AgentSection> createState() => _AgentSectionState();
}

class _AgentSectionState extends ConsumerState<_AgentSection> {
  int? _tempBytes;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    final dir = Directory(_tempDir());
    var total = 0;
    if (await dir.exists()) {
      await for (final f in dir.list(recursive: true, followLinks: false)) {
        if (f is File) total += await f.length();
      }
    }
    if (mounted) setState(() => _tempBytes = total);
  }

  Future<void> _clear() async {
    final dir = Directory(_tempDir());
    var failed = 0;
    if (await dir.exists()) {
      await for (final f in dir.list(followLinks: false)) {
        try {
          await f.delete(recursive: true);
        } catch (_) {
          failed++; // in use right now
        }
      }
    }
    await _measure();
    if (mounted) _snack(context, failed == 0 ? tr('Temporary files cleared.') : trf('Cleared, except {n} files that are in use.', {'n': failed}));
  }

  Future<void> _openFolder(String path) async {
    await Directory(path).create(recursive: true);
    await Process.start('explorer.exe', [path]);
  }

  String _size(int b) => b > 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).toStringAsFixed(0)} KB';

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(agentProcessProvider);
    final c = ref.read(agentProcessProvider.notifier);
    final color = s.busy ? AppTheme.warningYellow : (s.running ? AppTheme.successGreen : AppTheme.errorRed);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _title('Agent', 'The background service that carries out tasks on this PC (port 8002, local only).'),
      _row('Status', Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.circle, size: 10, color: color),
        const SizedBox(width: 6),
        Text(tr(s.busy ? 'Working…' : s.running ? 'Running' : 'Stopped'), style: TextStyle(color: color, fontWeight: FontWeight.w700)),
      ])),
      if (s.message != null) Text(tr(s.message!), style: const TextStyle(color: AppTheme.errorRed, fontSize: 12)),
      const SizedBox(height: 8),
      Wrap(spacing: 10, runSpacing: 10, children: [
        ElevatedButton.icon(onPressed: s.busy || s.running ? null : c.start, icon: const Icon(Icons.play_arrow, size: 18), label: Text(tr('Start'))),
        OutlinedButton.icon(onPressed: s.busy || !s.running ? null : c.stop, icon: const Icon(Icons.stop, size: 18), label: Text(tr('Stop'))),
        OutlinedButton.icon(onPressed: s.busy ? null : c.restart, icon: const Icon(Icons.restart_alt, size: 18), label: Text(tr('Restart'))),
      ]),
      const SizedBox(height: 24),
      _title('Data & Storage'),
      _row('Temporary files', OutlinedButton(onPressed: _tempBytes == 0 ? null : _clear, child: Text(tr('Clear'))),
          help: _tempBytes == null ? tr('Measuring…') : trf('Screenshots and zips made for your phone: {s}', {'s': _size(_tempBytes!)})),
      _row('Agent logs', OutlinedButton(onPressed: () => _openFolder('${_dataDir()}${Platform.pathSeparator}logs'), child: Text(tr('Open Folder'))),
          help: 'What the agent did, for troubleshooting.'),
      _row('App data', OutlinedButton(onPressed: () => _openFolder(_dataDir()), child: Text(tr('Open Folder')))),
    ]);
  }
}

// ------------------------------------------------------------------ Connection

class _ConnectionSection extends ConsumerStatefulWidget {
  const _ConnectionSection();

  @override
  ConsumerState<_ConnectionSection> createState() => _ConnectionSectionState();
}

class _ConnectionSectionState extends ConsumerState<_ConnectionSection> {
  List<Map<String, dynamic>>? _devices;
  int? _thisId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _thisId = prefs.getInt('device_id');
    try {
      final res = await apiClient.get('/devices/');
      if (res.statusCode != 200) throw _detail(res.body) ?? 'HTTP ${res.statusCode}';
      final list = (jsonDecode(res.body) as List).cast<Map<String, dynamic>>();
      if (mounted) setState(() => _devices = list);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _unpair() async {
    final id = _thisId;
    if (id == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Unpair this PC?')),
        content: Text(tr('Your phone will no longer be able to run tasks on this PC until you pair it again.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Unpair'), style: const TextStyle(color: AppTheme.errorRed))),
        ],
      ),
    );
    if (ok != true) return;
    final res = await apiClient.post('/devices/$id/revoke');
    if (res.statusCode != 200 && mounted) {
      _snack(context, _detail(res.body) ?? tr('Could not unpair it.'));
      return;
    }
    await DeviceCredential.clear(id);
    await _TrustedPhonesState.forgetAll(); // a PC that is no longer paired trusts no phone
    ref.read(desktopWsServiceProvider).disconnect();
    if (mounted) context.go('/connection');
  }

  @override
  Widget build(BuildContext context) {
    final ws = ref.read(desktopWsServiceProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _title('Connection'),
      ValueListenableBuilder<String>(
        valueListenable: ws.status,
        builder: (_, s, _) => _info('Server connection', tr(s == 'online' ? 'Connected' : s == 'connecting' ? 'Connecting…' : 'Offline')),
      ),
      _info('Server', AppConfig.backendUrl),
      _info('This PC', _thisId == null ? tr('Not registered') : '#$_thisId · ${Platform.localHostname}'),
      const SizedBox(height: 8),
      Wrap(spacing: 10, runSpacing: 10, children: [
        ElevatedButton.icon(onPressed: () => context.go('/connection'), icon: const Icon(Icons.qr_code, size: 18), label: Text(tr('Pair a phone'))),
        OutlinedButton.icon(
          onPressed: _thisId == null ? null : () => ws.reconnect(_thisId!),
          icon: const Icon(Icons.sync, size: 18),
          label: Text(tr('Reconnect')),
        ),
        OutlinedButton.icon(
          onPressed: _thisId == null ? null : _unpair,
          icon: const Icon(Icons.link_off, size: 18, color: AppTheme.errorRed),
          label: Text(tr('Unpair this PC'), style: const TextStyle(color: AppTheme.errorRed)),
        ),
      ]),
      const SizedBox(height: 28),
      _title('Your devices'),
      if (_error != null) Text(trf('Could not load devices: {e}', {'e': _error}), style: const TextStyle(color: AppTheme.errorRed)),
      if (_devices == null && _error == null) const SkeletonList(),
      for (final d in _devices ?? const <Map<String, dynamic>>[])
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.computer, color: (d['status'] == 'online') ? AppTheme.successGreen : AppTheme.textLight),
          title: Text('${d['device_name'] ?? 'PC'}${d['id'] == _thisId ? '  (${tr('this PC')})' : ''}', style: TextStyle(color: AppTheme.textDark)),
          subtitle: Text('${d['os'] ?? ''} · ${tr((d['status'] as String?) ?? 'offline')}', style: TextStyle(color: AppTheme.textLight)),
        ),
    ]);
  }
}

// ------------------------------------------------------------------ Permissions

const _categoryHelp = {
  'files': 'Opening, creating, moving and deleting files and folders',
  'applications': 'Opening and closing apps, installing VS Code extensions',
  'browser': 'Opening websites and browser profiles',
  'email': 'Drafting and sending email',
  'terminal': 'Running commands and projects',
  'system': 'Screenshots, lock, sleep, restart, shut down',
};

class _PermissionsSection extends StatefulWidget {
  const _PermissionsSection();

  @override
  State<_PermissionsSection> createState() => _PermissionsSectionState();
}

class _PermissionsSectionState extends State<_PermissionsSection> {
  Map<String, String>? _modes;
  String? _error;
  bool _notify = true; // make notifications for approval requests
  bool _elsewhere = false; // show approvals on my other device when the app that started the task is not connected

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await apiClient.get('/permissions/settings');
      if (res.statusCode != 200) throw _detail(res.body) ?? 'HTTP ${res.statusCode}';
      final m = {for (final p in jsonDecode(res.body) as List) p['category'] as String: p['mode'] as String};
      if (mounted) setState(() => _modes = m);
      final prefsRes = await apiClient.get('/preferences');
      if (prefsRes.statusCode == 200 && mounted) {
        final prefs = (jsonDecode(prefsRes.body) as Map);
        setState(() {
          _notify = prefs['permission_notifications'] != 'off';
          _elsewhere = prefs['permission_notify_other_devices'] == 'on';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _set(String category, String mode) async {
    final old = _modes![category];
    setState(() => _modes![category] = mode);
    final res = await apiClient.put('/permissions/settings', body: {'category': category, 'mode': mode});
    if (res.statusCode != 200 && mounted) {
      setState(() => _modes![category] = old!);
      _snack(context, _detail(res.body) ?? tr('Could not save it.'));
    }
  }

  Future<void> _setPref(String key, bool on, void Function(bool) apply) async {
    apply(on);
    final res = await apiClient.put('/preferences', body: {'key': key, 'value': on ? 'on' : 'off'});
    if (res.statusCode != 200 && mounted) {
      apply(!on);
      _snack(context, _detail(res.body) ?? tr('Could not save it.'));
    }
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title('Permissions', 'What NeuroDesk may do without asking. Critical actions (shut down, restart, deleting) are always asked about.'),
        if (_error != null) Text(trf('Could not load permissions: {e}', {'e': _error}), style: const TextStyle(color: AppTheme.errorRed)),
        if (_modes == null && _error == null) const SkeletonList(),
        for (final e in (_modes ?? const <String, String>{}).entries)
          _row(e.key[0].toUpperCase() + e.key.substring(1), DropdownButton<String>(
            value: e.value,
            items: [
              DropdownMenuItem(value: 'ask_every_time', child: Text(tr('Ask every time'))),
              DropdownMenuItem(value: 'always_allow', child: Text(tr('Always allow'))),
              DropdownMenuItem(value: 'deny', child: Text(tr('Never allow'))),
            ],
            onChanged: (v) => v == null ? null : _set(e.key, v),
          ), help: _categoryHelp[e.key]),
        const SizedBox(height: 12),
        _title('Approval requests', 'Where and how you are told that NeuroDesk needs your OK.'),
        _row('Notify me about approval requests', Switch(value: _notify, onChanged: (v) => _setPref('permission_notifications', v, (x) => setState(() => _notify = x))),
            help: 'Turning this off only stops the notification. The request still waits in the pending list and nothing is approved for you.'),
        _row('Show approvals on my other device', Switch(value: _elsewhere, onChanged: (v) => _setPref('permission_notify_other_devices', v, (x) => setState(() => _elsewhere = x))),
            help: 'If the app you started a task in is not connected, also ask on your other NeuroDesk device. Off by default: the request waits for the right app.'),
        const SizedBox(height: 12),
        const _TrustedPhones(),
      ]);
}

/// Phones this PC lets start Remote Desktop without the question. The list is the agent's own file on this PC: it is added to
/// only by a Yes in the question on this PC, and can be removed from here.
class _TrustedPhones extends StatefulWidget {
  const _TrustedPhones();

  @override
  State<_TrustedPhones> createState() => _TrustedPhonesState();
}

class _TrustedPhonesState extends State<_TrustedPhones> {
  static const _agent = 'http://127.0.0.1:8002';
  List<Map<String, dynamic>>? _phones;
  String? _error;

  /// Forgets every trusted phone (used when the PC is unpaired).
  static Future<void> forgetAll() async {
    try {
      await http.post(Uri.parse('$_agent/remote/trusted/clear'), headers: AgentKey.headers({'Content-Type': 'application/json'})).timeout(const Duration(seconds: 5));
    } catch (_) {} // the agent may be off; then the list is asked about again anyway because the pairing credential is gone
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await http.get(Uri.parse('$_agent/remote/trusted'), headers: AgentKey.headers()).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final list = (jsonDecode(res.body) as Map)['phones'] as List? ?? const [];
      if (mounted) setState(() => _phones = [for (final p in list) (p as Map).cast<String, dynamic>()]);
    } catch (e) {
      if (mounted) setState(() => _error = tr('The agent on this PC is not running.'));
    }
  }

  Future<void> _remove(String id) async {
    try {
      await http.delete(Uri.parse('$_agent/remote/trusted/$id'), headers: AgentKey.headers()).timeout(const Duration(seconds: 5));
    } catch (_) {}
    await _load();
  }

  String _when(num seconds) {
    if (seconds <= 0) return '-';
    final d = DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title('Trusted phones', 'Phones that may start Remote Desktop on this PC without asking. You choose this in the question that appears on this PC. A phone that is not used for 30 days is asked about again.'),
        if (_error != null) Text(_error!, style: TextStyle(color: AppTheme.textLight, fontSize: 13)),
        if (_error == null && _phones != null && _phones!.isEmpty) Text(tr('No phone is trusted. Remote Desktop asks every time.'), key: const ValueKey('no_trusted_phones'), style: TextStyle(color: AppTheme.textLight, fontSize: 13)),
        for (final p in _phones ?? const <Map<String, dynamic>>[])
          _row('${p['requester'] ?? ''}', TextButton(
            key: ValueKey('remove_trusted_${p['id']}'),
            onPressed: () => _remove('${p['id']}'),
            child: Text(tr('Remove'), style: const TextStyle(color: AppTheme.errorRed)),
          ), help: '${tr('Trusted since')} ${_when((p['added'] as num?) ?? 0)} · ${tr('last used')} ${_when((p['last_used'] as num?) ?? 0)}'),
      ]);
}

// ------------------------------------------------------------------ Defaults

const _browsers = {'chrome': 'Google Chrome', 'edge': 'Microsoft Edge', 'firefox': 'Firefox', 'brave': 'Brave'};

class _DefaultsSection extends StatefulWidget {
  const _DefaultsSection();

  @override
  State<_DefaultsSection> createState() => _DefaultsSectionState();
}

class _DefaultsSectionState extends State<_DefaultsSection> {
  Map<String, dynamic>? _prefs;
  List<Map<String, dynamic>> _devices = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([apiClient.get('/preferences'), apiClient.get('/devices/')]);
      if (r[0].statusCode != 200) throw _detail(r[0].body) ?? 'HTTP ${r[0].statusCode}';
      final p = jsonDecode(r[0].body) as Map<String, dynamic>;
      final d = r[1].statusCode == 200 ? (jsonDecode(r[1].body) as List).cast<Map<String, dynamic>>() : <Map<String, dynamic>>[];
      if (mounted) setState(() { _prefs = p; _devices = d; });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _set(String key, String? value) async {
    final res = await apiClient.put('/preferences', body: {'key': key, 'value': value});
    if (res.statusCode == 200) {
      setState(() => _prefs = jsonDecode(res.body) as Map<String, dynamic>);
    } else if (mounted) {
      _snack(context, _detail(res.body) ?? tr('Could not save it.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _prefs;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _title('Defaults', 'Set these and NeuroDesk stops asking which browser, profile or PC to use. Clear one to be asked again.'),
      if (_error != null) Text(trf('Could not load your defaults: {e}', {'e': _error}), style: const TextStyle(color: AppTheme.errorRed)),
      if (p == null && _error == null) const SkeletonList(),
      if (p != null) ...[
        _row('Default browser', DropdownButton<String?>(
          value: p['preferred_browser'] as String?,
          hint: Text(tr('Ask me')),
          items: [
            DropdownMenuItem<String?>(value: null, child: Text(tr('Ask me'))),
            for (final b in _browsers.entries) DropdownMenuItem(value: b.key, child: Text(b.value)),
          ],
          onChanged: (v) => _set('preferred_browser', v),
        )),
        for (final b in _browsers.keys)
          if (p['preferred_profile:$b'] != null)
            _row(trf('{browser} profile', {'browser': _browsers[b]}), Row(mainAxisSize: MainAxisSize.min, children: [
              Text('${p['preferred_profile:$b']}', style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w600)),
              IconButton(tooltip: tr('Ask me again'), icon: const Icon(Icons.close, size: 18), onPressed: () => _set('preferred_profile:$b', null)),
            ])),
        _row('Default PC', DropdownButton<String?>(
          value: _devices.any((d) => '${d['id']}' == p['preferred_device']) ? p['preferred_device'] as String? : null,
          hint: Text(tr('Ask me')),
          items: [
            DropdownMenuItem<String?>(value: null, child: Text(tr('Ask me'))),
            for (final d in _devices) DropdownMenuItem(value: '${d['id']}', child: Text('${d['device_name'] ?? 'PC'}')),
          ],
          onChanged: (v) => _set('preferred_device', v),
        ), help: 'Used when you have more than one PC and do not say which.'),
        _row('Screenshot after each task', Switch(
          value: p['auto_screenshot'] != 'off',
          onChanged: (v) => _set('auto_screenshot', v ? 'on' : 'off'),
        ), help: 'A picture of the result is sent to the chat when a task finishes.'),
        Text(tr('Tip: on your phone, answering "always Chrome" or "always Personal" also sets these.'), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
      ],
    ]);
  }
}

// ------------------------------------------------------------------ Security

class _SecuritySection extends ConsumerStatefulWidget {
  const _SecuritySection();

  @override
  ConsumerState<_SecuritySection> createState() => _SecuritySectionState();
}

class _SecuritySectionState extends ConsumerState<_SecuritySection> {
  List<Map<String, dynamic>>? _log;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await apiClient.get('/permissions/audit-log?limit=50');
    if (mounted) setState(() => _log = res.statusCode == 200 ? (jsonDecode(res.body) as List).cast<Map<String, dynamic>>() : []);
  }

  Future<void> _rotate() async {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getInt('device_id');
    if (id == null) return;
    final res = await apiClient.post('/devices/$id/rotate-token');
    if (!mounted) return;
    if (res.statusCode != 200) {
      _snack(context, _detail(res.body) ?? tr('Could not change it.'));
      return;
    }
    final token = (jsonDecode(res.body) as Map)['device_token'] as String?;
    if (token != null) {
      await DeviceCredential.save(id, token);
      ref.read(desktopWsServiceProvider).reconnect(id); // connect again with the new credential
    }
    if (mounted) _snack(context, tr('This PC has a new credential; the old one no longer works.'));
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title('Security'),
        _row('This PC\'s credential', OutlinedButton(onPressed: _rotate, child: Text(tr('Replace'))),
            help: 'The key this PC uses to connect. Replace it if you think it was copied.'),
        const SizedBox(height: 20),
        _title('Recent decisions', 'Every permission check and approval, newest first.'),
        if (_log == null) const SkeletonList(),
        if (_log != null && _log!.isEmpty) Text(tr('Nothing yet.'), style: TextStyle(color: AppTheme.textLight)),
        for (final e in _log ?? const <Map<String, dynamic>>[])
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              e['result'] == 'denied' ? Icons.block : e['result'] == 'asked' ? Icons.help_outline : Icons.check_circle_outline,
              color: e['result'] == 'denied' ? AppTheme.errorRed : e['result'] == 'asked' ? AppTheme.warningYellow : AppTheme.successGreen,
              size: 20,
            ),
            title: Text('${e['action']}${e['category'] != null ? ' · ${e['category']}' : ''}', style: TextStyle(color: AppTheme.textDark)),
            subtitle: Text('${(e['created_at'] as String? ?? '').replaceFirst('T', ' ').split('.').first}  ${e['detail'] ?? ''}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: AppTheme.textLight)),
          ),
      ]);
}

// ------------------------------------------------------------------ Account

class _AccountSection extends ConsumerStatefulWidget {
  const _AccountSection();

  @override
  ConsumerState<_AccountSection> createState() => _AccountSectionState();
}

class _AccountSectionState extends ConsumerState<_AccountSection> {
  final _name = TextEditingController();
  bool _saving = false;

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    setState(() => _saving = true);
    final res = await apiClient.put('/auth/update-profile?name=${Uri.encodeQueryComponent(name)}');
    setState(() => _saving = false);
    if (!mounted) return;
    if (res.statusCode == 200) {
      ref.invalidate(profileProvider);
      _snack(context, tr('Saved.'));
    } else {
      _snack(context, _detail(res.body) ?? tr('Could not save it.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(profileProvider);
    return async.when(
      loading: () => const SkeletonList(),
      error: (e, _) => Text(trf('Could not load your account: {e}', {'e': e}), style: const TextStyle(color: AppTheme.errorRed)),
      data: (p) {
        if (p == null) return Text(tr('You are not signed in.'));
        if (_name.text.isEmpty) _name.text = p.name;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _title('Account'),
          Row(children: [
            CircleAvatar(
              radius: 32,
              backgroundColor: AppTheme.secondaryBlue,
              foregroundImage: p.avatar != null ? NetworkImage(p.avatar!) : null,
              child: Text(p.initials, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppTheme.accent)),
            ),
            const SizedBox(width: 16),
            Expanded(child: Text(tr('Change your picture from the NeuroDesk app on your phone.'), style: TextStyle(color: AppTheme.textLight, fontSize: 12))),
          ]),
          const SizedBox(height: 20),
          Row(children: [
            Expanded(child: TextField(controller: _name, maxLength: 60, decoration: InputDecoration(labelText: tr('Name')))),
            const SizedBox(width: 12),
            ElevatedButton(onPressed: _saving ? null : _save, child: Text(tr('Save'))),
          ]),
          _info('Email', p.email),
          if (p.createdAt != null) _info('Member since', '${p.createdAt!.year}-${p.createdAt!.month.toString().padLeft(2, '0')}-${p.createdAt!.day.toString().padLeft(2, '0')}'),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => confirmLogout(context),
            icon: const Icon(Icons.logout, color: AppTheme.errorRed, size: 18),
            label: Text(tr('Logout'), style: const TextStyle(color: AppTheme.errorRed)),
          ),
        ]);
      },
    );
  }
}

// ------------------------------------------------------------------ Advanced

class _AdvancedSection extends ConsumerWidget {
  const _AdvancedSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title('Advanced'),
        _info('Server address', AppConfig.backendUrl),
        _info('Agent address', 'http://127.0.0.1:8002'),
        _info('Windows', Platform.operatingSystemVersion),
        const SizedBox(height: 12),
        _row('Rate NeuroDesk', OutlinedButton.icon(
          onPressed: () => showDialog(context: context, builder: (_) => const _FeedbackDialog()),
          icon: const Icon(Icons.star_outline_rounded, size: 18),
          label: Text(tr('Send feedback')),
        )),
        _row('Reset this app\'s settings', OutlinedButton(
          onPressed: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(tr('Reset settings?')),
                content: Text(tr('Theme and language go back to their defaults. You stay signed in and paired.')),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
                  TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Reset'))),
                ],
              ),
            );
            if (ok != true) return;
            await ref.read(appSettingsProvider.notifier).setThemeMode(ThemeMode.system);
            await ref.read(appSettingsProvider.notifier).setLanguage('en');
          },
          child: Text(tr('Reset')),
        )),
      ]);
}


/// Star rating and a message, sent to the server where an admin reads it (Admin portal > Feedback).
class _FeedbackDialog extends StatefulWidget {
  const _FeedbackDialog();
  @override
  State<_FeedbackDialog> createState() => _FeedbackDialogState();
}

class _FeedbackDialogState extends State<_FeedbackDialog> {
  int _rating = 0;
  final _message = TextEditingController();
  bool _busy = false;

  Future<void> _send() async {
    if (_rating == 0 && _message.text.trim().isEmpty) return;
    setState(() => _busy = true);
    var ok = false;
    try {
      final r = await apiClient.postFormData('/support/messages', {
        'kind': 'feedback',
        'message': _message.text.trim(),
        if (_rating > 0) 'rating': '$_rating',
        'diagnostics': 'NeuroDesk desktop app, ${Platform.operatingSystemVersion}',
      });
      ok = r.statusCode == 201;
    } catch (_) {}
    if (!mounted) return;
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr(ok ? 'Thank you for your feedback!' : 'Could not send. Check your connection and try again.'))));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('Rate NeuroDesk')),
        content: SizedBox(width: 380, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [for (var i = 1; i <= 5; i++) IconButton(tooltip: '$i', onPressed: () => setState(() => _rating = i), icon: Icon(i <= _rating ? Icons.star_rounded : Icons.star_border_rounded, color: const Color(0xFFF4B740), size: 30))]),
          TextField(controller: _message, minLines: 2, maxLines: 4, maxLength: 1000, decoration: InputDecoration(hintText: tr('Tell us what you like or what to improve (optional)'))),
        ])),
        actions: [TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(tr('Cancel'))), FilledButton(onPressed: _busy ? null : _send, child: Text(tr('Send')))],
      );
}
