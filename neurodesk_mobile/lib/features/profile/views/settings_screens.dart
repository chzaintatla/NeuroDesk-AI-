import 'package:flutter/material.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/notifications/notification_prefs.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/premium/pro_widgets.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart';
import 'package:neurodesk/features/profile/views/defaults_screen.dart';
import 'package:neurodesk/features/profile/views/email_accounts_screen.dart';
import 'package:neurodesk/features/profile/views/privacy_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart';
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

/// App settings: the places that change how NeuroDesk behaves.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void open(Widget s) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => s));
    final language = ref.watch(languageProvider);
    return SubScreen(
      title: 'Settings',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          const ProCard(),
          SettingsGroup(header: 'NeuroDesk', children: [
            SettingsRow(icon: Icons.rule_rounded, colors: NeuroColors.files, title: 'Defaults', subtitle: 'Browser, profiles, PC, screenshots', onTap: () => open(const DefaultsScreen())),
            SettingsRow(icon: Icons.mail_rounded, colors: NeuroColors.email, title: 'Email accounts', subtitle: 'Gmail open in your PC browsers', onTap: () => open(const EmailAccountsScreen())),
            SettingsRow(icon: Icons.lock_rounded, colors: const [Color(0xFF3B82F6), Color(0xFF2563EB)], title: 'Privacy Settings', subtitle: 'What NeuroDesk may do, your data', onTap: () => open(const PrivacySettingsScreen())),
          ]),
          const SizedBox(height: 20),
          SettingsGroup(header: 'App', children: [
            SettingsRow(icon: Icons.notifications_rounded, colors: NeuroColors.amber, title: 'Notifications', onTap: () => open(const NotificationPrefsScreen())),
            SettingsRow(icon: Icons.translate_rounded, colors: NeuroColors.web, title: 'Language', value: languageLabel(language), onTap: () => open(const LanguageScreen())),
            SettingsRow(icon: Icons.dark_mode_rounded, colors: NeuroColors.screen, title: 'Theme', onTap: () => open(const ThemeScreen())),
          ]),
          const SizedBox(height: 20),
          SettingsGroup(header: 'Support', children: [
            SettingsRow(icon: Icons.help_rounded, colors: const [Color(0xFF60A5FA), Color(0xFF3B82F6)], title: 'Help & Support', onTap: () => open(const HelpScreen())),
            SettingsRow(icon: Icons.info_rounded, colors: const [Color(0xFF94A3B8), Color(0xFF64748B)], title: 'About', value: 'v$appVersion', onTap: () => open(const AboutScreen())),
          ]),
        ],
      ),
    );
  }
}

// ============================================================ Notifications

String _hm(BuildContext context, int minutes) => MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60));

class NotificationPrefsScreen extends StatefulWidget {
  const NotificationPrefsScreen({super.key});

  @override
  State<NotificationPrefsScreen> createState() => _NotificationPrefsScreenState();
}

class _NotificationPrefsScreenState extends State<NotificationPrefsScreen> with WidgetsBindingObserver {
  final Map<String, bool> _on = {};
  bool? _system;
  bool _master = true;
  ({bool on, int start, int end}) _quiet = (on: false, start: 23 * 60, end: 7 * 60);
  String _sound = 'Default';
  String _vibration = 'Default';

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
    final master = await NotificationPrefs.masterOn();
    final quiet = await NotificationPrefs.quietHours();
    final sound = await NotificationPrefs.sound();
    final vibration = await NotificationPrefs.vibration();
    if (!mounted) return;
    setState(() {
      _on
        ..clear()
        ..addAll(values);
      _system = system;
      _master = master;
      _quiet = quiet;
      _sound = sound;
      _vibration = vibration;
    });
  }

  Future<void> _pickTime(bool start) async {
    final m = start ? _quiet.start : _quiet.end;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60));
    if (t == null) return;
    final v = t.hour * 60 + t.minute;
    await NotificationPrefs.setQuietHours(start: start ? v : null, end: start ? null : v);
    _load();
  }

  Future<void> _choose(String title, List<String> options, String current, Future<void> Function(String) save) async {
    final picked = await showGlassSheet<String>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(tr(title), style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx))),
        const SizedBox(height: 10),
        for (final o in options)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr(o), style: TextStyle(fontWeight: FontWeight.w600, color: NeuroColors.title(ctx))),
            trailing: o == current ? Icon(Icons.check_circle_rounded, color: NeuroColors.accent(ctx)) : null,
            onTap: () => Navigator.of(ctx).pop(o),
          ),
      ]),
    );
    if (picked == null) return;
    await save(picked);
    if (picked != 'Silent' && picked != 'Off') HapticFeedback.mediumImpact();
    _load();
  }

  @override
  Widget build(BuildContext context) {
    const icons = {
      'task_done': (Icons.task_alt_rounded, NeuroColors.files),
      'task_failed': (Icons.error_rounded, NeuroColors.danger),
      'permission': (Icons.verified_user_rounded, NeuroColors.system),
      'schedule': (Icons.schedule_rounded, NeuroColors.schedules),
      'pc': (Icons.desktop_windows_rounded, NeuroColors.web),
      'suggestion': (Icons.auto_awesome_rounded, NeuroColors.habits),
      'updates': (Icons.campaign_rounded, NeuroColors.amber),
    };
    return SubScreen(
      title: 'Notifications',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (_system == false)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: GlassCard(
                color: const Color(0xFFF59E0B).withValues(alpha: 0.12),
                borderColor: const Color(0xFFF59E0B).withValues(alpha: 0.4),
                child: Row(children: [
                  const Icon(Icons.notifications_off_rounded, color: Color(0xFFF59E0B)),
                  const SizedBox(width: 12),
                  Expanded(child: Text(tr('Notifications are blocked for NeuroDesk on this phone.'), style: TextStyle(color: NeuroColors.body(context), fontSize: 14))),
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
            ),
          FadeSlideIn(
            child: GlassCard(
              padding: EdgeInsets.zero,
              child: ToggleRow(
                icon: Icons.notifications_active_rounded,
                colors: NeuroColors.system,
                title: 'Allow notifications',
                description: 'Alerts in your phone\'s notification shade. The Notifications screen inside the app always lists everything.',
                value: _master,
                onChanged: (v) async {
                  setState(() => _master = v);
                  await NotificationPrefs.setMaster(v);
                },
              ),
            ),
          ),
          const SizedBox(height: 20),
          AnimatedOpacity(
            duration: kAnimFast,
            opacity: _master ? 1 : 0.5,
            child: IgnorePointer(
              ignoring: !_master,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                FadeSlideIn.stagger(
                  index: 1,
                  child: SettingsGroup(header: 'Categories', children: [
                    for (final e in NotificationPrefs.kinds.entries)
                      ToggleRow(
                        icon: icons[e.key]!.$1,
                        colors: icons[e.key]!.$2,
                        title: e.value.$1,
                        description: e.value.$2,
                        value: _on[e.key] ?? true,
                        onChanged: (v) async {
                          setState(() => _on[e.key] = v);
                          await NotificationPrefs.set(e.key, v);
                          if (e.key == 'permission') {
                            // the server also stops making approval notifications; the question itself still waits in the
                            // pending approvals list, so turning this off never approves or loses anything
                            try {
                              await apiClient.put('/preferences', body: {'key': 'permission_notifications', 'value': v ? 'on' : 'off'});
                            } catch (_) {}
                          }
                        },
                      ),
                  ]),
                ),
                const SizedBox(height: 20),
                FadeSlideIn.stagger(
                  index: 2,
                  child: SettingsGroup(header: 'Quiet hours', children: [
                    ToggleRow(
                      icon: Icons.bedtime_rounded,
                      colors: NeuroColors.screen,
                      title: 'Quiet hours',
                      description: 'No alerts in this time, except approval requests',
                      value: _quiet.on,
                      onChanged: (v) async {
                        await NotificationPrefs.setQuietHours(on: v);
                        _load();
                      },
                    ),
                    if (_quiet.on)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                        child: Row(children: [
                          Expanded(child: _TimeChip(label: 'From', value: _hm(context, _quiet.start), onTap: () => _pickTime(true))),
                          Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Icon(Icons.arrow_forward_rounded, color: NeuroColors.muted(context), size: 18)),
                          Expanded(child: _TimeChip(label: 'To', value: _hm(context, _quiet.end), onTap: () => _pickTime(false))),
                        ]),
                      ),
                  ]),
                ),
                const SizedBox(height: 20),
                FadeSlideIn.stagger(
                  index: 3,
                  child: SettingsGroup(header: 'Sound & vibration', children: [
                    SettingsRow(icon: Icons.volume_up_rounded, colors: NeuroColors.email, title: 'Sound', value: tr(_sound), onTap: () => _choose('Sound', NotificationPrefs.soundOptions, _sound, NotificationPrefs.setSound)),
                    SettingsRow(icon: Icons.vibration_rounded, colors: NeuroColors.automation, title: 'Vibration', value: tr(_vibration), onTap: () => _choose('Vibration', NotificationPrefs.vibrationOptions, _vibration, NotificationPrefs.setVibration)),
                  ]),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

class _TimeChip extends StatelessWidget {
  const _TimeChip({required this.label, required this.value, required this.onTap});
  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          decoration: BoxDecoration(color: const AccentColor(0).withValues(alpha: 0.08), borderRadius: BorderRadius.circular(14), border: Border.all(color: NeuroColors.border(context))),
          child: Column(children: [
            Text(tr(label), style: TextStyle(fontSize: 11.5, color: NeuroColors.muted(context))),
            const SizedBox(height: 2),
            Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
          ]),
        ),
      );
}

// ============================================================ Language

/// The app's language, with flags. Requests to the assistant can be written in any language either way.
class LanguageScreen extends ConsumerStatefulWidget {
  const LanguageScreen({super.key, this.onContinue});

  /// Set on the first launch: shows a Continue button that moves on to the next start-up step.
  final void Function(BuildContext context)? onContinue;

  @override
  ConsumerState<LanguageScreen> createState() => _LanguageScreenState();
}

class _LanguageScreenState extends ConsumerState<LanguageScreen> {
  String _query = '';
  bool _changing = false;

  /// The phone's own language, matched to the closest one in the list.
  String? get _deviceCode {
    final l = WidgetsBinding.instance.platformDispatcher.locale;
    final full = '${l.languageCode}_${l.countryCode ?? ''}';
    if (languageCatalog.containsKey(full)) return full;
    if (l.languageCode == 'en') return l.countryCode == 'US' ? 'en_US' : 'en';
    return languageCatalog.keys.where((k) => k.split('_').first == l.languageCode).firstOrNull;
  }

  Future<void> _apply(String code) async {
    if (code == ref.read(languageProvider) || _changing) return;
    HapticFeedback.selectionClick();
    setState(() => _changing = true);
    await Future<void>.delayed(const Duration(milliseconds: 450)); // let the check animate in
    await ref.read(languageProvider.notifier).set(code);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (!mounted) return;
    setState(() => _changing = false);
    if (!translatedLanguages.contains(code)) {
      showStatusSnackBar(context, trf('{l} is set. The app\'s words are shown in English until its translation is ready.', {'l': languageCatalog[code]!.$3}));
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(languageProvider);
    final q = _query.trim().toLowerCase();
    bool match(String code) {
      final l = languageCatalog[code]!;
      return q.isEmpty || l.$2.toLowerCase().contains(q) || l.$3.toLowerCase().contains(q);
    }

    final suggested = _deviceCode;
    final all = languageCatalog.keys.where(match).toList()..sort((a, b) => languageCatalog[a]!.$3.compareTo(languageCatalog[b]!.$3) == 0 ? languageCatalog[a]!.$2.compareTo(languageCatalog[b]!.$2) : languageCatalog[a]!.$3.compareTo(languageCatalog[b]!.$3));

    return Stack(children: [
      SubScreen(
        title: 'Language',
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            GlassSearchField(hint: tr('Search language'), onChanged: (v) => setState(() => _query = v)),
            const SizedBox(height: 20),
            if (suggested != null && match(suggested)) ...[
              const GroupHeader('Suggested'),
              _LanguageRow(code: suggested, selected: current == suggested, onTap: () => _apply(suggested)),
              const SizedBox(height: 20),
            ],
            const GroupHeader('All languages'),
            if (all.isEmpty)
              Padding(padding: const EdgeInsets.all(24), child: Text(tr('No language matches.'), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context))))
            else
              GlassCard(
                padding: const EdgeInsets.symmetric(vertical: 4),
                blur: false,
                child: Column(children: [
                  for (var i = 0; i < all.length; i++) ...[
                    if (i > 0) Divider(height: 1, indent: 64, color: NeuroColors.border(context)),
                    _LanguageRow(code: all[i], selected: current == all[i], onTap: () => _apply(all[i]), inList: true),
                  ],
                ]),
              ),
            const SizedBox(height: 14),
            Text(tr('You can write requests to the assistant in any language; this changes the app\'s own words and layout.'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context), height: 1.4)),
          ],
        ),
      ),
      if (widget.onContinue != null)
        Positioned(
          left: 20,
          right: 20,
          bottom: MediaQuery.paddingOf(context).bottom + 16,
          child: GradientPillButton(label: tr('Continue'), expand: true, onTap: () => widget.onContinue!(context)),
        ),
      IgnorePointer(
        ignoring: !_changing,
        child: AnimatedOpacity(
          duration: kAnimFast,
          opacity: _changing ? 1 : 0,
          child: Container(
            color: Colors.black.withValues(alpha: 0.35),
            alignment: Alignment.center,
            child: GlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 20),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)),
                const SizedBox(width: 14),
                Text(tr('Changing language…'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.title(context), decoration: TextDecoration.none)),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }
}

class _LanguageRow extends StatelessWidget {
  const _LanguageRow({required this.code, required this.selected, required this.onTap, this.inList = false});
  final String code;
  final bool selected;
  final VoidCallback onTap;
  final bool inList; // inside the shared card (no own border unless selected)

  @override
  Widget build(BuildContext context) {
    final l = languageCatalog[code]!;
    final row = AnimatedContainer(
      duration: kAnimFast,
      constraints: const BoxConstraints(minHeight: 60),
      padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 14, 8),
      margin: inList && selected ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2) : EdgeInsets.zero,
      decoration: BoxDecoration(
        color: selected ? const AccentColor(0).withValues(alpha: 0.1) : (inList ? Colors.transparent : NeuroColors.glass(context)),
        borderRadius: BorderRadius.circular(16),
        border: selected ? null : (inList ? null : Border.all(color: NeuroColors.border(context))),
      ),
      foregroundDecoration: selected ? _GradientBorder(radius: 16) : null,
      child: Row(children: [
        // the flag on its own (no circle behind it), 6 larger than before
        SizedBox(width: 32, height: 32, child: Center(child: Text(l.$1, style: const TextStyle(fontSize: 26, height: 1.1)))),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.$2, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
            Text(l.$3, style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
          ]),
        ),
        AnimatedScale(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutBack,
          scale: selected ? 1 : 0,
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: const BoxDecoration(gradient: kBrandGradient, shape: BoxShape.circle),
            child: const Icon(Icons.check_rounded, color: Colors.white, size: 16),
          ),
        ),
      ]),
    );
    return Semantics(
      selected: selected,
      button: true,
      label: '${l.$2}, ${l.$3}',
      excludeSemantics: true,
      child: InkWell(borderRadius: BorderRadius.circular(16), onTap: onTap, child: row),
    );
  }
}

/// A 1.5px brand-gradient outline drawn over a rounded box.
class _GradientBorder extends Decoration {
  const _GradientBorder({required this.radius});
  final double radius;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _GradientBorderPainter(radius);
}

class _GradientBorderPainter extends BoxPainter {
  _GradientBorderPainter(this.radius);
  final double radius;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final rect = offset & (configuration.size ?? Size.zero);
    final paint = Paint()
      ..shader = kBrandGradient.createShader(rect)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRRect(RRect.fromRectAndRadius(rect.deflate(0.75), Radius.circular(radius)), paint);
  }
}

// ============================================================ Theme

/// Light / Dark / System as three previews of Home, and the accent gradient.
class ThemeScreen extends ConsumerWidget {
  const ThemeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    final accent = ref.watch(accentProvider);
    return SubScreen(
      title: 'Theme',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const GroupHeader('Appearance'),
          Row(children: [
            for (final (m, label) in const [(ThemeMode.light, 'Light'), (ThemeMode.dark, 'Dark'), (ThemeMode.system, 'System')]) ...[
              if (m != ThemeMode.light) const SizedBox(width: 10),
              Expanded(
                child: _ThemePreview(
                  mode: m,
                  label: label,
                  selected: mode == m,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    ref.read(themeModeProvider.notifier).set(m);
                  },
                ),
              ),
            ],
          ]),
          const SizedBox(height: 8),
          Text(tr('System follows your phone\'s light or dark setting.'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
          const SizedBox(height: 24),
          const GroupHeader('Accent colour'),
          GlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              for (var i = 0; i < accentPalettes.length; i++)
                Semantics(
                  selected: accent == i,
                  button: true,
                  label: tr(accentPalettes[i].$1),
                  child: Tooltip(
                    message: tr(accentPalettes[i].$1),
                    child: GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        ref.read(accentProvider.notifier).set(i);
                      },
                      child: AnimatedContainer(
                        duration: kAnimFast,
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: accent == i ? NeuroColors.title(context) : Colors.transparent, width: 2)),
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(colors: [Color(accentPalettes[i].$2[0]), Color(accentPalettes[i].$2[1])], begin: Alignment.topLeft, end: Alignment.bottomRight),
                            boxShadow: [BoxShadow(color: Color(accentPalettes[i].$2[1]).withValues(alpha: 0.35), blurRadius: 8, offset: const Offset(0, 3))],
                          ),
                          child: AnimatedScale(duration: kAnimFast, scale: accent == i ? 1 : 0, child: const Icon(Icons.check_rounded, color: Colors.white)),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          Text(tr(accentPalettes[accent].$1), textAlign: TextAlign.center, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: NeuroColors.muted(context))),
          const SizedBox(height: 24),
          const GroupHeader('Preview'),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            child: GlassCard(
              key: ValueKey('$mode$accent${Theme.of(context).brightness}'),
              child: Row(children: [
                const IconTile(icon: Icons.auto_awesome, colors: [AccentColor(0), AccentColor(1)], size: 44),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(tr('Ask AI'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
                    Text(tr('This is how buttons and highlights look.'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
                  ]),
                ),
                const GradientSwitch(value: true, onChanged: null),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

/// A small drawing of Home in the given look (System shows half light, half dark).
class _ThemePreview extends StatelessWidget {
  const _ThemePreview({required this.mode, required this.label, required this.selected, required this.onTap});
  final ThemeMode mode;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  Widget _mock(bool dark) {
    final bg = dark ? const [Color(0xFF0A0618), Color(0xFF140B33)] : const [Color(0xFFF5F3FF), Color(0xFFEEF2FF)];
    final card = dark ? const Color(0xFF1C1745) : Colors.white;
    final line = dark ? const Color(0xFF3B3570) : const Color(0xFFE0E7FF);
    Widget bar(double w) => Container(height: 5, width: w, decoration: BoxDecoration(color: line, borderRadius: BorderRadius.circular(3)));
    return Container(
      decoration: BoxDecoration(gradient: LinearGradient(colors: bg, begin: Alignment.topCenter, end: Alignment.bottomCenter)),
      padding: const EdgeInsets.all(8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        bar(34),
        const SizedBox(height: 6),
        Container(
          height: 26,
          decoration: BoxDecoration(gradient: kBrandGradient, borderRadius: BorderRadius.circular(7)),
        ),
        const SizedBox(height: 6),
        Row(children: [
          for (var i = 0; i < 2; i++) ...[
            if (i > 0) const SizedBox(width: 5),
            Expanded(
              child: Container(
                height: 30,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(6)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Container(width: 9, height: 9, decoration: BoxDecoration(gradient: const LinearGradient(colors: NeuroColors.files), borderRadius: BorderRadius.circular(3))),
                  bar(22),
                ]),
              ),
            ),
          ],
        ]),
        const SizedBox(height: 6),
        Container(height: 16, decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(6))),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        button: true,
        label: tr(label),
        child: GestureDetector(
          onTap: onTap,
          child: Column(children: [
            AnimatedContainer(
              duration: kAnimFast,
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                gradient: selected ? kBrandGradient : null,
                color: selected ? null : NeuroColors.border(context),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Stack(children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(15.5),
                  child: AspectRatio(
                    aspectRatio: 0.62,
                    child: mode == ThemeMode.system
                        ? Stack(fit: StackFit.expand, children: [_mock(false), ClipPath(clipper: _DiagonalHalf(), child: _mock(true))])
                        : _mock(mode == ThemeMode.dark),
                  ),
                ),
                PositionedDirectional(
                  top: 6,
                  end: 6,
                  child: AnimatedScale(
                    duration: kAnimFast,
                    scale: selected ? 1 : 0,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(gradient: kBrandGradient, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.5)),
                      child: const Icon(Icons.check_rounded, color: Colors.white, size: 13),
                    ),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 8),
            Text(tr(label), style: TextStyle(fontSize: 14, fontWeight: selected ? FontWeight.w700 : FontWeight.w500, color: selected ? NeuroColors.accent(context) : NeuroColors.body(context))),
          ]),
        ),
      );
}

/// The lower-right half of a box, cut corner to corner (the dark side of the System preview).
class _DiagonalHalf extends CustomClipper<Path> {
  @override
  Path getClip(Size s) => Path()
    ..moveTo(s.width, 0)
    ..lineTo(s.width, s.height)
    ..lineTo(0, s.height)
    ..close();

  @override
  bool shouldReclip(_DiagonalHalf old) => false;
}
