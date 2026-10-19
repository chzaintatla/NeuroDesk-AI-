import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/auth/sign_out.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/desktop_pairing_screen.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/dashboard/widgets/emergency_stop.dart';
import 'package:neurodesk/features/profile/device_names.dart';
import 'package:neurodesk/features/profile/profile_local.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart';
import 'package:neurodesk/features/profile/views/account_info_screen.dart';
import 'package:neurodesk/features/profile/views/edit_profile_screen.dart';
import 'package:neurodesk/features/profile/views/privacy_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart';
import 'package:neurodesk/features/profile/views/settings_screens.dart';
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

String themeLabel(ThemeMode m) => {ThemeMode.system: 'System', ThemeMode.light: 'Light', ThemeMode.dark: 'Dark'}[m]!;

/// The Profile tab (a bottom-nav tab, so no back arrow): the account card, the PC's status with
/// Emergency Stop, grouped settings, and Sign out.
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    final language = ref.watch(languageProvider);
    void open(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));

    final sections = <Widget>[
      const _ProfileCard(),
      const _DesktopStatusCard(),
      SettingsGroup(header: 'Account', children: [
        SettingsRow(icon: Icons.person_rounded, colors: const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)], title: 'Edit Profile', onTap: () => open(const EditProfileScreen())),
        SettingsRow(icon: Icons.badge_rounded, colors: NeuroColors.files, title: 'Account Information', onTap: () => open(const AccountInfoScreen())),
        SettingsRow(icon: Icons.lock_rounded, colors: const [Color(0xFF3B82F6), Color(0xFF2563EB)], title: 'Privacy Settings', onTap: () => open(const PrivacySettingsScreen())),
      ]),
      SettingsGroup(header: 'Preferences', children: [
        SettingsRow(icon: Icons.notifications_rounded, colors: NeuroColors.amber, title: 'Notifications', onTap: () => open(const NotificationPrefsScreen())),
        SettingsRow(icon: Icons.translate_rounded, colors: NeuroColors.web, title: 'Language', value: languageLabel(language), onTap: () => open(const LanguageScreen())),
        SettingsRow(icon: Icons.dark_mode_rounded, colors: NeuroColors.screen, title: 'Theme', value: tr(themeLabel(mode)), onTap: () => open(const ThemeScreen())),
      ]),
      SettingsGroup(header: 'Support', children: [
        SettingsRow(icon: Icons.help_rounded, colors: const [Color(0xFF60A5FA), Color(0xFF3B82F6)], title: 'Help & Support', onTap: () => open(const HelpScreen())),
        SettingsRow(icon: Icons.info_rounded, colors: const [Color(0xFF94A3B8), Color(0xFF64748B)], title: 'About', value: 'v$appVersion', onTap: () => open(const AboutScreen())),
      ]),
      DangerOutlineButton(label: 'Sign Out', icon: Icons.logout_rounded, onPressed: () => confirmSignOut(context, ref)),
    ];

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(children: [
        const Positioned.fill(child: NeuroBackground()),
        SafeArea(
          bottom: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _Header(onScan: () => open(const QRScannerScreen()), onSettings: () => open(const SettingsScreen())),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async {
                  await ref.read(profileViewModelProvider.notifier).refresh();
                  ref.read(deviceViewModelProvider.notifier).refresh();
                  ref.read(pcStatusProvider.notifier).refresh();
                },
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
                  children: [
                    for (var i = 0; i < sections.length; i++)
                      Padding(
                        padding: EdgeInsets.only(bottom: i == sections.length - 1 ? 12 : 20),
                        child: FadeSlideIn.stagger(index: i, step: const Duration(milliseconds: 80), child: sections[i]),
                      ),
                    Center(child: Text('NeuroDesk AI v$appVersion', style: TextStyle(fontSize: 11, color: NeuroColors.muted(context)))),
                  ],
                ),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

/// "Profile" (30sp bold) with Scan QR and Settings on the right, on a blurred strip that stays put.
class _Header extends StatelessWidget {
  const _Header({required this.onScan, required this.onSettings});
  final VoidCallback onScan;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    Widget button(IconData icon, String tip, VoidCallback onTap) => Tooltip(
          message: tr(tip),
          child: GestureDetector(
            onTap: onTap,
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(shape: BoxShape.circle, color: NeuroColors.glass(context), border: Border.all(color: NeuroColors.border(context))),
              child: Icon(icon, size: 21, color: NeuroColors.title(context), semanticLabel: tr(tip)),
            ),
          ),
        );
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 10, 16, 8),
          child: Row(children: [
            Expanded(child: Text(tr('Profile'), style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: NeuroColors.title(context)))),
            button(Icons.qr_code_scanner_rounded, 'Scan QR', onScan),
            const SizedBox(width: 10),
            button(Icons.settings_rounded, 'Settings', onSettings),
          ]),
        ),
      ),
    );
  }
}

/// Avatar in the turning ring, name, the full email, plan pill and member-since. Tapping opens Edit Profile;
/// the camera badge opens Change Avatar.
class _ProfileCard extends ConsumerWidget {
  const _ProfileCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(profileViewModelProvider);
    final user = state.value;
    final name = user?.name ?? tr('Your account');
    final email = user?.email ?? tr('Pull down to try again');
    return GlassCard(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const EditProfileScreen())),
      padding: const EdgeInsets.all(18),
      child: Row(children: [
        Stack(clipBehavior: Clip.none, children: [
          RotatingGradientRing(size: 88, child: AvatarView(size: 88, name: name)),
          PositionedDirectional(
            end: 0,
            bottom: 0,
            child: Semantics(
              button: true,
              label: tr('Change Avatar'),
              child: GestureDetector(
                onTap: () => showAvatarSheet(context, ref),
                child: Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(gradient: kBrandGradient, shape: BoxShape.circle, border: Border.all(color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF140B33) : Colors.white, width: 2.5)),
                  child: const Icon(Icons.photo_camera_rounded, color: Colors.white, size: 16),
                ),
              ),
            ),
          ),
        ]),
        const SizedBox(width: 16),
        Expanded(
          child: state.isLoading && user == null
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(height: 20, width: 140, decoration: BoxDecoration(color: NeuroColors.border(context), borderRadius: BorderRadius.circular(8))),
                  const SizedBox(height: 8),
                  Container(height: 14, width: 180, decoration: BoxDecoration(color: NeuroColors.border(context), borderRadius: BorderRadius.circular(8))),
                ])
              : Builder(builder: (context) {
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
                    const SizedBox(height: 2),
                    MiddleTruncatedEmail(email, style: TextStyle(fontSize: 13, color: NeuroColors.muted(context))),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                        decoration: BoxDecoration(gradient: kBrandGradient, borderRadius: BorderRadius.circular(12)),
                        child: Text(tr('Free plan'), style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700)),
                      ),
                      if (user?.createdAt != null)
                        Text(trf('Member since {d}', {'d': DateFormat('MMM yyyy').format(user!.createdAt!)}), style: TextStyle(fontSize: 11.5, color: NeuroColors.muted(context))),
                    ]),
                  ]);
                }),
        ),
        const Icon(Icons.chevron_right_rounded, color: kChevronGrey),
      ]),
    );
  }
}

/// The paired PC: status pill, name, Windows version and what the PC reported about itself,
/// My Devices / Scan QR, and Emergency Stop.
class _DesktopStatusCard extends ConsumerWidget {
  const _DesktopStatusCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(pcStatusProvider);
    final devices = ref.watch(deviceViewModelProvider).value ?? const <DeviceModel>[];
    final names = ref.watch(deviceNamesProvider);
    final activeId = ref.watch(webSocketServiceProvider).deviceId;
    final device = devices.isEmpty ? null : (devices.where((d) => d.id == activeId).firstOrNull ?? devices.first);
    final inv = device == null ? null : ref.watch(deviceInventoryProvider(device.id)).value;

    final (label, color, pulse) = switch (pc.status) {
      'online' => ('Connected', const Color(0xFF10B981), true),
      'locked' => ('Locked', const Color(0xFFF59E0B), false),
      'unknown' => ('Connecting', const Color(0xFFF59E0B), true),
      _ => ('Offline', const Color(0xFFEF4444), false),
    };
    final stats = inventoryStats(inv);
    final sub = device == null
        ? tr('Scan the QR code on your PC')
        : [osLabel(inv, device.os), if (pc.locked) tr('Unlock it to run tasks'), if (pc.lastSeenText.isNotEmpty) tr(pc.lastSeenText)].join(' · ');

    void open(Widget s) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => s));

    return GlassCard(
      padding: const EdgeInsets.all(18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(tr('Desktop Status'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: NeuroColors.title(context)))),
          if (device != null) StatusPill(label: label, color: color, pulse: pulse),
        ]),
        const SizedBox(height: 16),
        Row(children: [
          const IconTile(icon: Icons.desktop_windows_rounded, colors: NeuroColors.web, size: 52),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(device == null ? tr('No PC paired') : deviceDisplayName(device, names), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
              const SizedBox(height: 2),
              Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: NeuroColors.muted(context))),
            ]),
          ),
        ]),
        if (stats.isNotEmpty) ...[
          const SizedBox(height: 12),
          Row(children: [
            for (var i = 0; i < stats.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
                  decoration: BoxDecoration(color: const AccentColor(0).withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
                  child: Text(tr(stats[i]), textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: NeuroColors.body(context))),
                ),
              ),
            ],
          ]),
        ],
        const SizedBox(height: 16),
        Row(children: [
          Expanded(child: GlassOutlineButton(label: 'My Devices', icon: Icons.devices_rounded, onPressed: () => open(const DesktopPairingScreen()))),
          const SizedBox(width: 12),
          Expanded(child: GradientPillButton(label: 'Scan QR', icon: Icons.qr_code_scanner_rounded, height: 48, expand: true, onTap: () => open(const QRScannerScreen()))),
        ]),
        const SizedBox(height: 12),
        Opacity(
          opacity: device == null ? 0.5 : 1,
          child: PressScale(
            child: GestureDetector(
              onTap: device == null ? null : () => confirmEmergencyStop(context, device.id),
              child: Container(
                height: 48,
                decoration: BoxDecoration(color: kDangerRed.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(24), border: Border.all(color: kDangerBorder)),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  const Icon(Icons.stop_circle_rounded, color: kDangerRed, size: 20),
                  const SizedBox(width: 8),
                  Text(tr('Emergency Stop'), style: const TextStyle(color: kDangerRed, fontSize: 15, fontWeight: FontWeight.w700)),
                ]),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}
