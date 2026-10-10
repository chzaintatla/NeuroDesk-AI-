import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/network_config.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/auth/views/forgot_password_screen.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart' show GradientButton;
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/neuro_memory_screen.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf;
import 'package:neurodesk/core/i18n.dart';

/// Shared frame of the profile sub-screens: back arrow, title, soft background.
class SubScreen extends StatelessWidget {
  final String title;
  final Widget child;
  const SubScreen({super.key, required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 16, 4),
                child: Row(children: [
                  IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).pop()),
                  Text(tr(title), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                ]),
              ),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================ Account settings

class AccountSettingsScreen extends ConsumerStatefulWidget {
  const AccountSettingsScreen({super.key});

  @override
  ConsumerState<AccountSettingsScreen> createState() => _AccountSettingsScreenState();
}

class _AccountSettingsScreenState extends ConsumerState<AccountSettingsScreen> {
  late final TextEditingController _name = TextEditingController(text: ref.read(profileViewModelProvider).value?.name ?? '');
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.length < 2) return showStatusSnackBar(context, tr('Please enter your name.'), kind: StatusKind.failed);
    setState(() => _saving = true);
    final ok = await ref.read(profileViewModelProvider.notifier).updateProfile(name);
    if (!mounted) return;
    setState(() => _saving = false);
    showStatusSnackBar(context, ok ? 'Your name was updated.' : 'Could not save. Try again.', kind: ok ? StatusKind.success : StatusKind.failed);
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(profileViewModelProvider).value;
    return SubScreen(
      title: tr('Account Settings'),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 24),
        children: [
          Text(tr('Full name'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textDark)),
          const SizedBox(height: 8),
          TextField(controller: _name, textCapitalization: TextCapitalization.words, style: TextStyle(color: AppTheme.textDark), decoration: const InputDecoration(prefixIcon: Icon(Icons.person_outline))),
          const SizedBox(height: 18),
          Text(tr('Email'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textDark)),
          const SizedBox(height: 8),
          SoftCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            child: Row(children: [
              Icon(Icons.mail_outline, color: AppTheme.textLight),
              const SizedBox(width: 12),
              Expanded(child: Text(user?.email ?? '', style: TextStyle(color: AppTheme.textDark, fontSize: 15.5))),
              Icon(Icons.lock_outline, size: 18, color: AppTheme.textLight),
            ]),
          ),
          const SizedBox(height: 6),
          Text(tr('Your email is your sign-in and cannot be changed here.'), style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
          const SizedBox(height: 24),
          GradientButton(label: tr('Save changes'), arrow: false, loading: _saving, onPressed: _save),
          const SizedBox(height: 22),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ForgotPasswordScreen())),
            icon: const Icon(Icons.password),
            label: Text(tr('Change password')),
          ),
        ],
      ),
    );
  }
}

// ============================================================ Subscription

class SubscriptionScreen extends StatelessWidget {
  const SubscriptionScreen({super.key});

  @override
  Widget build(BuildContext context) {
    const features = [
      'Run tasks on your PC from anywhere',
      'AI assistant with voice input',
      'Schedules and custom tasks',
      'Send and open files from your PC',
      'Approvals and activity log',
    ];
    return SubScreen(
      title: tr('Subscription'),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 24),
        children: [
          Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(24), boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.35), blurRadius: 22, offset: const Offset(0, 10))]),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Your plan'), style: TextStyle(color: Colors.white70, fontSize: 14)),
              const SizedBox(height: 4),
              Text(tr('Free'), style: TextStyle(color: Colors.white, fontSize: 36, fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Text(tr('Everything below is included during early access.'), style: TextStyle(color: Colors.white, fontSize: 14.5, height: 1.4)),
            ]),
          ),
          const SizedBox(height: 20),
          SoftCard(
            child: Column(children: [
              for (final f in features)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(children: [
                    const Icon(Icons.check_circle, color: AppTheme.successGreen, size: 22),
                    const SizedBox(width: 12),
                    Expanded(child: Text(tr(f), style: TextStyle(color: AppTheme.textDark, fontSize: 15.5))),
                  ]),
                ),
            ]),
          ),
          const SizedBox(height: 14),
          Text(tr('Paid plans are not available yet. We will tell you before anything changes.'), style: TextStyle(fontSize: 13, color: AppTheme.textLight, height: 1.4)),
        ],
      ),
    );
  }
}

// ============================================================ Data & privacy

const _categoryNames = {
  'files': ('Files and folders', Icons.folder_outlined),
  'applications': ('Opening and closing apps', Icons.apps),
  'browser': ('Web browsing', Icons.language),
  'email': ('Email', Icons.mail_outline),
  'terminal': ('Commands and scripts', Icons.terminal),
  'system': ('System controls', Icons.settings_outlined),
};

class DataPrivacyScreen extends StatefulWidget {
  const DataPrivacyScreen({super.key});

  @override
  State<DataPrivacyScreen> createState() => _DataPrivacyScreenState();
}

class _DataPrivacyScreenState extends State<DataPrivacyScreen> {
  List<Map<String, dynamic>> _settings = [];
  bool _loading = true;
  String? _error;
  String? _busy;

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
      final r = await apiClient.get('/permissions/settings');
      if (!mounted) return;
      setState(() {
        _settings = (r.data as List).cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = errorMessageOf(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _set(String category, String mode) async {
    final before = _settings.map((m) => {...m}).toList();
    setState(() {
      _busy = category;
      for (final s in _settings) {
        if (s['category'] == category) s['mode'] = mode;
      }
    });
    try {
      await apiClient.put('/permissions/settings', body: {'category': category, 'mode': mode});
    } catch (e) {
      if (mounted) {
        setState(() => _settings = before);
        showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: tr('Data & Privacy'),
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
          children: [
            Text(tr('What NeuroDesk may do on your PC'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
            const SizedBox(height: 4),
            Text(tr('Choose for each kind of task: ask you first, always allow, or block.'), style: TextStyle(color: AppTheme.textLight, height: 1.4)),
            const SizedBox(height: 14),
            if (_loading)
              const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Column(children: [Text(tr(_error!), style: TextStyle(color: AppTheme.textLight)), TextButton(onPressed: _load, child: Text(tr('Try again')))])
            else
              for (final s in _settings)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SoftCard(
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                    child: Row(children: [
                      Icon((_categoryNames[s['category']]?.$2) ?? Icons.shield_outlined, color: accentOf(context)),
                      const SizedBox(width: 12),
                      Expanded(child: Text((_categoryNames[s['category']]?.$1) ?? '${s['category']}', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: AppTheme.textDark))),
                      _busy == s['category']
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : DropdownButton<String>(
                              value: s['mode'] as String,
                              underline: const SizedBox.shrink(),
                              borderRadius: BorderRadius.circular(14),
                              items: [
                                DropdownMenuItem(value: 'ask_every_time', child: Text(tr('Ask me'))),
                                DropdownMenuItem(value: 'always_allow', child: Text(tr('Always allow'))),
                                DropdownMenuItem(value: 'deny', child: Text(tr('Block'))),
                              ],
                              onChanged: (v) {
                                if (v != null) _set(s['category'] as String, v);
                              },
                            ),
                    ]),
                  ),
                ),
            const SizedBox(height: 14),
            _NavTile(icon: Icons.memory, title: tr('Neuro Memory'), subtitle: tr('What the AI remembers about you'), onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NeuroMemoryScreen()))),
            _NavTile(icon: Icons.history_edu_outlined, title: tr('Activity log'), subtitle: tr('Every task and approval, newest first'), onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ActivityLogScreen()))),
          ],
        ),
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  const _NavTile({required this.icon, required this.title, required this.subtitle, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SoftCard(
        onTap: onTap,
        child: Row(children: [
          Icon(icon, color: accentOf(context)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(title), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: AppTheme.textDark)),
              Text(tr(subtitle), style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
            ]),
          ),
          Icon(Icons.chevron_right, color: AppTheme.textLight),
        ]),
      ),
    );
  }
}

class ActivityLogScreen extends StatefulWidget {
  const ActivityLogScreen({super.key});

  @override
  State<ActivityLogScreen> createState() => _ActivityLogScreenState();
}

class _ActivityLogScreenState extends State<ActivityLogScreen> {
  late Future<List<Map<String, dynamic>>> _future = _load();

  Future<List<Map<String, dynamic>>> _load() async => ((await apiClient.get('/permissions/audit-log?limit=100')).data as List).cast<Map<String, dynamic>>();

  String _pretty(String s) => s.replaceAll('_', ' ').replaceFirstMapped(RegExp(r'^.'), (m) => m[0]!.toUpperCase());

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: tr('Activity log'),
      child: FutureBuilder<List<Map<String, dynamic>>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (snap.hasError) {
            return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Text(tr('Could not load the log.'), style: TextStyle(color: AppTheme.textLight)), TextButton(onPressed: () => setState(() => _future = _load()), child: Text(tr('Try again')))]));
          }
          final rows = snap.data!;
          if (rows.isEmpty) return Center(child: Text(tr('Nothing here yet.'), style: TextStyle(color: AppTheme.textLight)));
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
            itemCount: rows.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: AppTheme.border.withValues(alpha: 0.6)),
            itemBuilder: (_, i) {
              final r = rows[i];
              final when = DateTime.tryParse('${r['created_at']}Z')?.toLocal();
              final result = '${r['result'] ?? ''}';
              final bad = result == 'denied' || result == 'failed';
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(children: [
                  Icon(bad ? Icons.block : Icons.check_circle_outline, color: bad ? Colors.red : AppTheme.successGreen, size: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_pretty('${r['action']}'), style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.textDark)),
                      Text([if (r['category'] != null) '${r['category']}', if (result.isNotEmpty) result].join(' • '), style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
                    ]),
                  ),
                  if (when != null) Text(DateFormat('d MMM, h:mm a').format(when), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
                ]),
              );
            },
          );
        },
      ),
    );
  }
}

// ============================================================ Preferences

class PreferencesScreen extends ConsumerStatefulWidget {
  const PreferencesScreen({super.key});

  @override
  ConsumerState<PreferencesScreen> createState() => _PreferencesScreenState();
}

class _PreferencesScreenState extends ConsumerState<PreferencesScreen> with WidgetsBindingObserver {
  bool? _notifications;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check(); // back from the system settings
  }

  Future<void> _check() async {
    final granted = await PermissionGate.isGranted(AppPermission.notifications);
    if (mounted) setState(() => _notifications = granted);
  }

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(themeModeProvider);
    return SubScreen(
      title: tr('Preferences'),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
        children: [
          Text(tr('Appearance'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
          const SizedBox(height: 4),
          Text(tr('System follows your phone\'s light or dark setting.'), style: TextStyle(color: AppTheme.textLight)),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<ThemeMode>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto, size: 18), label: Text(tr('System'))),
                ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_outlined, size: 18), label: Text(tr('Light'))),
                ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_outlined, size: 18), label: Text(tr('Dark'))),
              ],
              selected: {mode},
              onSelectionChanged: (v) => ref.read(themeModeProvider.notifier).set(v.first),
            ),
          ),
          const SizedBox(height: 26),
          Text(tr('Notifications'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
          const SizedBox(height: 10),
          SoftCard(
            child: Row(children: [
              Icon(_notifications == true ? Icons.notifications_active_outlined : Icons.notifications_off_outlined, color: _notifications == true ? AppTheme.successGreen : Colors.orange),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr(_notifications == null ? 'Checking...' : _notifications! ? 'Notifications are on' : 'Notifications are off'), style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.textDark)),
                  Text(tr('Finished tasks, approvals and schedule results'), style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
                ]),
              ),
              if (_notifications == false)
                TextButton(
                  onPressed: () async {
                    final ok = await PermissionGate.ensure(context, AppPermission.notifications);
                    if (!ok) await openAppSettings();
                    _check();
                  },
                  child: Text(tr('Turn on')),
                )
              else
                TextButton(onPressed: openAppSettings, child: Text(tr('Manage'))),
            ]),
          ),
        ],
      ),
    );
  }
}

// ============================================================ Help & support

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  static const _faq = [
    ('My PC shows as not connected', 'Make sure the NeuroDesk desktop app is running on your PC and signed in to the same account. The agent starts with Windows, so a restart usually fixes it. Then pull down on Home to refresh.'),
    ('A task is stuck on "Waiting for your PC"', 'Your PC is offline. The task is kept for 10 minutes and runs as soon as your PC reconnects. After that it is marked failed and you can run it again.'),
    ('Why does NeuroDesk ask for approval?', 'Tasks that can change your PC need your OK. In Profile > Data & Privacy you can choose which kinds to always allow or block.'),
    ('How do I find a file on my PC?', 'In Chat, type something like "find zain cv.pdf in downloads". Pick the right match from the list and it is sent to your phone, where you can open it.'),
    ('How do schedules work?', 'Tools > Schedules (or Create Custom Task > Recurring) runs a task by itself at the time you choose. Your PC must be on and connected.'),
    ('Notifications do not appear', 'Allow notifications in Profile > Preferences. Alerts arrive while the app is open or in the background; tasks that finish while it is closed are shown when you open it again.'),
  ];

  Future<void> _diagnostics(BuildContext context) async {
    final platform = Theme.of(context).platform.name;
    final url = await getServerUrl();
    final text = 'NeuroDesk AI mobile\nServer: $url\nTime: ${DateTime.now().toIso8601String()}\nPlatform: $platform';
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) showStatusSnackBar(context, tr('Diagnostics copied. Paste them when you report a problem.'));
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: tr('Help & Support'),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
        children: [
          for (var i = 0; i < _faq.length; i++)
            FadeSlideIn.stagger(
              index: i,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SoftCard(
                  padding: EdgeInsets.zero,
                  child: Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      title: Text(tr(_faq[i].$1), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: AppTheme.textDark)),
                      children: [Align(alignment: Alignment.centerLeft, child: Text(tr(_faq[i].$2), style: TextStyle(height: 1.5, color: AppTheme.textLight, fontSize: 14.5)))],
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => _diagnostics(context),
            icon: const Icon(Icons.copy_all_outlined),
            label: Text(tr('Copy diagnostics to report a problem')),
          ),
        ],
      ),
    );
  }
}
