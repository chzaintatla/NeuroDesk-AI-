import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/auth/sign_out.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/dashboard/views/notifications_screen.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/profile/profile_local.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/account_info_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show HelpScreen;
import 'package:neurodesk/features/profile/views/settings_screens.dart';
import 'package:neurodesk/core/i18n.dart';

/// The side menu opened from the menu button on Home.
class AppDrawer extends ConsumerWidget {
  const AppDrawer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dark = isDark(context);
    final tab = ref.watch(mainTabProvider);
    final unread = ref.watch(unreadNotificationsProvider);
    final user = ref.watch(profileViewModelProvider).value;
    final name = user?.name ?? 'Your account';

    void close() => Navigator.of(context).pop();
    void goTab(MainTab t) {
      close();
      ref.read(mainTabProvider.notifier).go(t);
    }

    void push(Widget s) {
      close();
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => s));
    }

    final items = <({IconData icon, String label, bool selected, int badge, VoidCallback onTap})>[
      (icon: Icons.home_rounded, label: tr('Home'), selected: tab == MainTab.home.index, badge: 0, onTap: () => goTab(MainTab.home)),
      (icon: Icons.handyman_outlined, label: tr('Tools'), selected: tab == MainTab.tools.index, badge: 0, onTap: () => goTab(MainTab.tools)),
      (icon: Icons.qr_code_scanner, label: tr('Scan QR Code'), selected: false, badge: 0, onTap: () => push(const QRScannerScreen())),
      (icon: Icons.notifications_none_rounded, label: tr('Notifications'), selected: false, badge: unread, onTap: () => push(const NotificationsScreen())),
      (icon: Icons.person_outline, label: tr('Profile'), selected: tab == MainTab.profile.index, badge: 0, onTap: () => goTab(MainTab.profile)),
      (icon: Icons.badge_outlined, label: tr('Account Information'), selected: false, badge: 0, onTap: () => push(const AccountInfoScreen())),
      (icon: Icons.settings_outlined, label: tr('Settings'), selected: false, badge: 0, onTap: () => push(const SettingsScreen())),
      (icon: Icons.help_outline, label: tr('Help & Support'), selected: false, badge: 0, onTap: () => push(const HelpScreen())),
    ];

    return Drawer(
      width: MediaQuery.of(context).size.width * 0.82 > 340 ? 340 : MediaQuery.of(context).size.width * 0.82,
      backgroundColor: dark ? const Color(0xFF0D0B2A) : Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(28))),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: double.infinity,
              child: Stack(
              children: [
                Positioned(
                  right: 18,
                  top: 6,
                  child: Image.asset('assets/images/Robot.png', height: 88, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Image.asset('assets/images/applogo.png', height: 46, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                      const SizedBox(height: 2),
                      Text.rich(
                        TextSpan(children: [
                          TextSpan(text: 'NeuroDesk ', style: TextStyle(color: AppTheme.textDark)),
                          const TextSpan(text: 'AI', style: TextStyle(color: AppTheme.primaryBlue)),
                        ]),
                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                ),
                Positioned(top: 0, right: 0, child: IconButton(tooltip: tr('Close'), icon: Icon(Icons.close, color: AppTheme.textLight), onPressed: close)),
              ],
            ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: SoftCard(
                padding: const EdgeInsets.all(12),
                onTap: () => goTab(MainTab.profile),
                child: Row(children: [
                  AvatarView(size: 50, name: name),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr(name), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                      Text(user?.email ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
                    ]),
                  ),
                  Icon(Icons.chevron_right, color: AppTheme.textLight),
                ]),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final i in items)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Material(
                        color: i.selected ? AppTheme.primaryBlue.withValues(alpha: dark ? 0.28 : 0.12) : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: i.onTap,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                            child: Row(children: [
                              Icon(i.icon, size: 24, color: i.selected ? accentOf(context) : AppTheme.textDark),
                              const SizedBox(width: 16),
                              Expanded(child: Text(tr(i.label), style: TextStyle(fontSize: 16.5, fontWeight: i.selected ? FontWeight.w800 : FontWeight.w600, color: i.selected ? accentOf(context) : AppTheme.textDark))),
                              if (i.badge > 0)
                                Container(
                                  constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                                  padding: const EdgeInsets.symmetric(horizontal: 7),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(12)),
                                  child: Text(tr(i.badge > 99 ? '99+' : '${i.badge}'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                                ),
                            ]),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: AppTheme.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 14),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => confirmSignOut(context, ref),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                    child: Row(children: [
                      Icon(Icons.logout, color: Color(0xFFEF4444)),
                      SizedBox(width: 16),
                      Text(tr('Logout'), style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700, color: Color(0xFFEF4444))),
                    ]),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
