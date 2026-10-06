import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/auth/viewmodels/auth_viewmodel.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/desktop_pairing_screen.dart';
import 'package:neurodesk/features/dashboard/views/notifications_screen.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out'),
        content: const Text('Are you sure you want to sign out?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text('Cancel', style: TextStyle(color: AppTheme.textLight))),
          ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Sign out')),
        ],
      ),
    );
    if (confirm != true) return;
    await ref.read(authViewModelProvider.notifier).logout();
    // Clear pairing so the next sign-in scans the QR code again
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('paired_device_id');
    if (context.mounted) Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileState = ref.watch(profileViewModelProvider);
    final unread = ref.watch(unreadNotificationsProvider);
    final dark = isDark(context);
    final user = profileState.value;
    final initial = (user?.name.trim().isNotEmpty ?? false) ? user!.name.trim()[0].toUpperCase() : '?';

    void open(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));

    final items = <(IconData, String, Widget)>[
      (Icons.person_outline, 'Account Settings', const AccountSettingsScreen()),
      (Icons.workspace_premium_outlined, 'Subscription', const SubscriptionScreen()),
      (Icons.desktop_windows_outlined, 'Connected Devices', const DesktopPairingScreen()),
      (Icons.verified_user_outlined, 'Data & Privacy', const DataPrivacyScreen()),
      (Icons.tune, 'Preferences', const PreferencesScreen()),
      (Icons.help_outline, 'Help & Support', const HelpScreen()),
      (Icons.info_outline, 'About', const AboutScreen()),
    ];

    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: () => ref.read(profileViewModelProvider.notifier).refresh(),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(22, 14, 22, 28),
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        decoration: BoxDecoration(color: dark ? const Color(0xFF1B1945) : const Color(0xFFEFEBFF), borderRadius: BorderRadius.circular(14)),
                        child: IconButton(tooltip: 'Notifications', icon: Icon(Icons.notifications_none_rounded, color: accentOf(context)), onPressed: () => open(const NotificationsScreen())),
                      ),
                      if (unread > 0) Positioned(top: 4, right: 4, child: Container(width: 10, height: 10, decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle))),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                FadeSlideIn(
                  child: Row(
                    children: [
                      Container(
                        width: 84,
                        height: 84,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: AppTheme.brandGradient,
                          boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withOpacity(0.4), blurRadius: 20, offset: const Offset(0, 8))],
                        ),
                        child: Text(initial, style: const TextStyle(color: Colors.white, fontSize: 38, fontWeight: FontWeight.w800)),
                      ),
                      const SizedBox(width: 18),
                      Expanded(
                        child: profileState.isLoading && user == null
                            ? Container(height: 56, decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(14)))
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(user?.name ?? 'Your account', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                                  const SizedBox(height: 2),
                                  Text(user?.email ?? 'Could not load your profile', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14.5, color: AppTheme.textLight)),
                                  const SizedBox(height: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                    decoration: BoxDecoration(color: AppTheme.primaryBlue.withOpacity(dark ? 0.3 : 0.14), borderRadius: BorderRadius.circular(20)),
                                    child: Text('Free Plan', style: TextStyle(color: accentOf(context), fontWeight: FontWeight.w700, fontSize: 12.5)),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
                if (profileState.hasError && user == null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: TextButton.icon(onPressed: () => ref.read(profileViewModelProvider.notifier).refresh(), icon: const Icon(Icons.refresh), label: const Text('Try again')),
                  ),
                const SizedBox(height: 26),
                for (var i = 0; i < items.length; i++) ...[
                  FadeSlideIn.stagger(
                    index: i,
                    offset: const Offset(0, 14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => open(items[i].$3),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 4),
                        child: Row(children: [
                          Icon(items[i].$1, color: accentOf(context), size: 26),
                          const SizedBox(width: 16),
                          Expanded(child: Text(items[i].$2, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: AppTheme.textDark))),
                          Icon(Icons.chevron_right, color: AppTheme.textLight),
                        ]),
                      ),
                    ),
                  ),
                  if (i == 4) const SizedBox(height: 10),
                  if (i != items.length - 1 && i != 4) Divider(height: 1, color: AppTheme.border.withOpacity(0.6)),
                ],
                const SizedBox(height: 28),
                SizedBox(
                  height: 56,
                  child: ElevatedButton(
                    onPressed: () => _signOut(context, ref),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: dark ? const Color(0xFF3A0F28) : const Color(0xFFFEE2E8),
                      foregroundColor: dark ? const Color(0xFFFF6B8E) : const Color(0xFFE11D48),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: dark ? const Color(0xFFFF4D79).withOpacity(0.5) : const Color(0xFFFCA5B5))),
                    ),
                    child: const Text('Sign Out', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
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
