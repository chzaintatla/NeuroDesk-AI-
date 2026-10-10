import 'package:flutter/material.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/auth/sign_out.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/desktop_pairing_screen.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/dashboard/widgets/emergency_stop.dart';
import 'package:neurodesk/features/profile/profile_local.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart';
import 'package:neurodesk/features/profile/views/edit_profile_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart';
import 'package:neurodesk/features/profile/views/settings_screens.dart';
import 'package:neurodesk/features/profile/views/account_info_screen.dart';
import 'package:neurodesk/core/i18n.dart';

String themeLabel(ThemeMode m) => {ThemeMode.system: 'System', ThemeMode.light: 'Light', ThemeMode.dark: 'Dark'}[m]!;

/// Light / Dark / System in a small sheet (the choice applies at once and is remembered).
Future<void> showThemeSheet(BuildContext context, WidgetRef ref) {
  return showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => Consumer(
      builder: (context, ref, _) {
        final mode = ref.watch(themeModeProvider);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 12, 22, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
                const SizedBox(height: 16),
                Text(tr('Theme'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                const SizedBox(height: 4),
                Text(tr('System follows your phone\'s light or dark setting.'), style: TextStyle(color: AppTheme.textLight)),
                const SizedBox(height: 10),
                for (final o in const [(ThemeMode.system, Icons.brightness_auto, 'System'), (ThemeMode.light, Icons.light_mode_outlined, 'Light'), (ThemeMode.dark, Icons.dark_mode_outlined, 'Dark')])
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(o.$2, color: accentOf(context)),
                    title: Text(tr(o.$3), style: const TextStyle(fontWeight: FontWeight.w600)),
                    trailing: mode == o.$1 ? Icon(Icons.check_circle, color: accentOf(context)) : null,
                    onTap: () => ref.read(themeModeProvider.notifier).set(o.$1),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileState = ref.watch(profileViewModelProvider);
    final local = ref.watch(localProfileProvider);
    final mode = ref.watch(themeModeProvider);
    final pc = ref.watch(pcStatusProvider); // the PC itself, not this phone's connection
    final devices = ref.watch(deviceViewModelProvider).value ?? const [];
    final dark = isDark(context);
    final user = profileState.value;
    final name = user?.name ?? 'Your account';

    void open(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));

    final rows = <_Row>[
      _Row(Icons.person_rounded, const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)], 'Edit Profile', null, () => open(const EditProfileScreen())),
      _Row(Icons.image_rounded, const [Color(0xFFD946EF), Color(0xFF9333EA)], 'Change Avatar', null, () => showAvatarSheet(context, ref)),
      _Row(Icons.lock_rounded, const [Color(0xFF3B82F6), Color(0xFF2563EB)], 'Privacy Settings', null, () => open(const DataPrivacyScreen())),
      _Row(Icons.notifications_rounded, const [Color(0xFFFBBF24), Color(0xFFF59E0B)], 'Notification Preferences', null, () => open(const NotificationPrefsScreen())),
      _Row(Icons.language, const [Color(0xFF38BDF8), Color(0xFF2563EB)], 'Language', 'English', () => open(const LanguageScreen())),
      _Row(Icons.dark_mode_rounded, const [Color(0xFF8B5CF6), Color(0xFF4F46E5)], 'Theme', themeLabel(mode), () => showThemeSheet(context, ref)),
      _Row(Icons.badge_rounded, const [Color(0xFF34D399), Color(0xFF059669)], 'Account Information', null, () => open(const AccountInfoScreen())),
      _Row(Icons.help_rounded, const [Color(0xFF60A5FA), Color(0xFF3B82F6)], 'Help & Support', null, () => open(const HelpScreen())),
      _Row(Icons.info_rounded, const [Color(0xFF94A3B8), Color(0xFF64748B)], 'About', null, () => open(const AboutScreen())),
    ];

    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: () async {
              await ref.read(profileViewModelProvider.notifier).refresh();
              ref.read(deviceViewModelProvider.notifier).refresh();
            },
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              children: [
                Row(children: [
                  IconButton(icon: const Icon(Icons.arrow_back), tooltip: tr('Home'), onPressed: () => ref.read(mainTabProvider.notifier).go(MainTab.home)),
                  Text(tr('Profile'), style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                ]),
                const SizedBox(height: 10),
                FadeSlideIn(
                  child: SoftCard(
                    onTap: () => open(const EditProfileScreen()),
                    child: Row(
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            AvatarView(size: 82, name: name, ring: true),
                            Positioned(
                              right: -2,
                              bottom: -2,
                              child: GestureDetector(
                                onTap: () => showAvatarSheet(context, ref),
                                child: Container(
                                  padding: const EdgeInsets.all(7),
                                  decoration: BoxDecoration(gradient: AppTheme.brandGradient, shape: BoxShape.circle, border: Border.all(color: AppTheme.surface, width: 2)),
                                  child: const Icon(Icons.photo_camera, color: Colors.white, size: 16),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(width: 18),
                        Expanded(
                          child: profileState.isLoading && user == null
                              ? Container(height: 56, decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(14)))
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(tr(name), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                                    const SizedBox(height: 2),
                                    Text(user?.email ?? 'Pull down to try again', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14.5, color: AppTheme.textLight)),
                                    if (local.bio.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(tr(local.bio), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
                                    ],
                                  ],
                                ),
                        ),
                        Icon(Icons.chevron_right, color: AppTheme.textLight),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                FadeSlideIn.stagger(
                  index: 1,
                  child: SoftCard(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(child: Text(tr('Desktop Status'), style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                          AnimatedContainer(
                            duration: kAnimFast,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(color: pc.color.withValues(alpha: dark ? 0.2 : 0.12), borderRadius: BorderRadius.circular(20)),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(pc.icon, size: 17, color: pc.color),
                              const SizedBox(width: 6),
                              Text(tr(pc.label), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: pc.color)),
                            ]),
                          ),
                        ]),
                        const SizedBox(height: 16),
                        Row(children: [
                          const GradientIcon(icon: Icons.desktop_windows_rounded, colors: [Color(0xFF38BDF8), Color(0xFF2563EB)], size: 58),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(tr(devices.isEmpty ? 'No PC paired' : devices.first.deviceName), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                              Text(devices.isEmpty ? tr('Scan the QR code on your PC') : [devices.first.os, if (pc.locked) tr('Unlock it to run tasks'), if (pc.lastSeenText.isNotEmpty) pc.lastSeenText].join(' · '), style: TextStyle(color: AppTheme.textLight, fontSize: 14)),
                            ]),
                          ),
                        ]),
                        const SizedBox(height: 16),
                        Row(children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                              onPressed: () => open(const DesktopPairingScreen()),
                              icon: const Icon(Icons.devices, size: 20),
                              label: Text(tr('My Devices'), style: TextStyle(fontWeight: FontWeight.w700)),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                              onPressed: () => open(const QRScannerScreen()),
                              icon: const Icon(Icons.qr_code_scanner, size: 20),
                              label: Text(tr('Scan QR'), style: TextStyle(fontWeight: FontWeight.w700)),
                            ),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50), foregroundColor: Colors.red, side: BorderSide(color: Colors.red.withValues(alpha: 0.7))),
                          onPressed: devices.isEmpty ? null : () => confirmEmergencyStop(context, devices.first.id),
                          icon: const Icon(Icons.stop_circle_outlined, size: 20),
                          label: Text(tr('Emergency Stop'), style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                FadeSlideIn.stagger(
                  index: 2,
                  child: SoftCard(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      children: [
                        for (var i = 0; i < rows.length; i++) ...[
                          InkWell(
                            borderRadius: BorderRadius.circular(16),
                            onTap: rows[i].onTap,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              child: Row(children: [
                                GradientIcon(icon: rows[i].icon, colors: rows[i].colors, size: 40),
                                const SizedBox(width: 16),
                                Expanded(child: Text(tr(rows[i].title), style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600, color: AppTheme.textDark))),
                                if (rows[i].trailing != null) Padding(padding: const EdgeInsets.only(right: 6), child: Text(tr(rows[i].trailing!), style: TextStyle(color: AppTheme.textLight, fontSize: 14.5))),
                                Icon(Icons.chevron_right, color: AppTheme.textLight),
                              ]),
                            ),
                          ),
                          if (i != rows.length - 1) Divider(height: 1, indent: 72, color: AppTheme.border.withValues(alpha: 0.6)),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                SizedBox(
                  height: 56,
                  child: ElevatedButton.icon(
                    onPressed: () => confirmSignOut(context, ref),
                    icon: const Icon(Icons.logout),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: dark ? const Color(0xFF3A0F28) : const Color(0xFFFEE2E8),
                      foregroundColor: dark ? const Color(0xFFFF6B8E) : const Color(0xFFE11D48),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: dark ? const Color(0xFFFF4D79).withValues(alpha: 0.5) : const Color(0xFFFCA5B5))),
                    ),
                    label: Text(tr('Sign Out'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Row {
  final IconData icon;
  final List<Color> colors;
  final String title;
  final String? trailing;
  final VoidCallback onTap;
  const _Row(this.icon, this.colors, this.title, this.trailing, this.onTap);
}
