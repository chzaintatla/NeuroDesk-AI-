import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:neurodesk/core/notifications/notification_prefs.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart';
import 'package:neurodesk/features/profile/views/defaults_screen.dart';
import 'package:neurodesk/features/profile/views/email_accounts_screen.dart';

/// App settings: the places that change how NeuroDesk behaves.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void open(Widget s) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => s));
    final items = <(IconData, List<Color>, String, String, Widget)>[
      (Icons.tune_rounded, const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)], 'Preferences', 'Theme and notifications', const PreferencesScreen()),
      (Icons.notifications_rounded, const [Color(0xFFFBBF24), Color(0xFFF59E0B)], 'Notification Preferences', 'Choose which alerts you get', const NotificationPrefsScreen()),
      (Icons.rule_rounded, const [Color(0xFF34D399), Color(0xFF059669)], 'Defaults', 'Browser, profiles, PC, screenshots', const DefaultsScreen()),
      (Icons.mail_rounded, const [Color(0xFFF472B6), Color(0xFFDB2777)], 'Email accounts', 'Gmail open in your PC browsers', const EmailAccountsScreen()),
      (Icons.language, const [Color(0xFF38BDF8), Color(0xFF2563EB)], 'Language', supportedLanguages[i18nLang()] ?? 'English', const LanguageScreen()),
      (Icons.lock_rounded, const [Color(0xFF3B82F6), Color(0xFF2563EB)], 'Data & Privacy', 'What NeuroDesk may do, activity log', const DataPrivacyScreen()),
      (Icons.help_rounded, const [Color(0xFF60A5FA), Color(0xFF3B82F6)], 'Help & Support', 'Answers and diagnostics', const HelpScreen()),
      (Icons.info_rounded, const [Color(0xFF94A3B8), Color(0xFF64748B)], 'About NeuroDesk AI', 'Version and licences', const AboutScreen()),
    ];
    return SubScreen(
      title: tr('Settings'),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
        children: [
          for (final i in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SoftCard(
                onTap: () => open(i.$5),
                child: Row(children: [
                  GradientIcon(icon: i.$1, colors: i.$2, size: 44),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr(i.$3), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: AppTheme.textDark)),
                      Text(tr(i.$4), style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
                    ]),
                  ),
                  Icon(Icons.chevron_right, color: AppTheme.textLight),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}

/// Per-kind switches for the alerts shown in the phone's notification shade.
class NotificationPrefsScreen extends StatefulWidget {
  const NotificationPrefsScreen({super.key});

  @override
  State<NotificationPrefsScreen> createState() => _NotificationPrefsScreenState();
}

class _NotificationPrefsScreenState extends State<NotificationPrefsScreen> with WidgetsBindingObserver {
  final Map<String, bool> _on = {};
  bool? _system;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load(); // back from the system settings
  }

  Future<void> _load() async {
    final values = {for (final k in NotificationPrefs.kinds.keys) k: await NotificationPrefs.isOn(k)};
    final system = await PermissionGate.isGranted(AppPermission.notifications);
    if (mounted) {
      setState(() {
        _on
          ..clear()
          ..addAll(values);
        _system = system;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: tr('Notification Preferences'),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
        children: [
          if (_system == false)
            Container(
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(16)),
              child: Row(children: [
                const Icon(Icons.notifications_off_outlined, color: Colors.orange),
                const SizedBox(width: 12),
                Expanded(child: Text(tr('Notifications are blocked for NeuroDesk on this phone.'), style: TextStyle(color: AppTheme.textDark, fontSize: 14))),
                TextButton(
                  onPressed: () async {
                    final ok = await PermissionGate.ensure(context, AppPermission.notifications);
                    if (!ok) await openAppSettings();
                    _load();
                  },
                  child: Text(tr('Turn on')),
                ),
              ]),
            ),
          Text(tr('Show an alert for'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
          const SizedBox(height: 10),
          for (final e in NotificationPrefs.kinds.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SoftCard(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr(e.value.$1), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: AppTheme.textDark)),
                      Text(tr(e.value.$2), style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
                    ]),
                  ),
                  Switch(
                    value: _on[e.key] ?? true,
                    onChanged: (v) async {
                      setState(() => _on[e.key] = v);
                      await NotificationPrefs.set(e.key, v);
                    },
                  ),
                ]),
              ),
            ),
          const SizedBox(height: 8),
          Text(tr('The Notifications screen inside the app always lists everything.'), style: TextStyle(fontSize: 13, color: AppTheme.textLight, height: 1.4)),
        ],
      ),
    );
  }
}

/// The app's language. Requests to the assistant can be written in any language either way.
class LanguageScreen extends ConsumerWidget {
  const LanguageScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(languageProvider);
    return SubScreen(
      title: tr('Language'),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
        children: [
          for (final l in supportedLanguages.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SoftCard(
                onTap: () => ref.read(languageProvider.notifier).set(l.key),
                child: Row(children: [
                  Icon(l.key == current ? Icons.check_circle : Icons.radio_button_unchecked, color: l.key == current ? accentOf(context) : AppTheme.border),
                  const SizedBox(width: 14),
                  Expanded(child: Text(tr(l.value), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: AppTheme.textDark))),
                ]),
              ),
            ),
          const SizedBox(height: 8),
          Text(tr('You can write requests to the assistant in any language; this changes the app\'s own words.'), style: TextStyle(fontSize: 13, color: AppTheme.textLight, height: 1.4)),
        ],
      ),
    );
  }
}
String i18nLang() => lang;
