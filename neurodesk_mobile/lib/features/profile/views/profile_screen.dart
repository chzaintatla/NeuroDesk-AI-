import 'package:neurodesk/features/tools/views/apps_screen.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/network/network_config.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/profile/views/neuro_memory_screen.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart';
import 'package:neurodesk/features/dashboard/views/notifications_screen.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/auth/viewmodels/auth_viewmodel.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileState = ref.watch(profileViewModelProvider);

    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: profileState.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => Center(child: Text('Error: $err')),
        data: (user) {
          if (user == null) {
            return const Center(child: Text('User profile not found.'));
          }
          return SingleChildScrollView(
            child: Column(
              children: [
                Stack(
                  children: [
                    Container(
                      height: 300,
                      color: AppTheme.primaryBlue,
                    ),
                    SafeArea(
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
                            child: Row(
                              children: [
                                const CircleAvatar(
                                  radius: 48,
                                  backgroundColor: AppTheme.surface,
                                  child: Icon(Icons.person, size: 60, color: AppTheme.primaryBlue),
                                ),
                                const SizedBox(width: 24),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(user.name, style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold)),
                                      const SizedBox(height: 4),
                                      Text(user.email, style: const TextStyle(color: Colors.white, fontSize: 16)),
                                      const SizedBox(height: 12),
                                      ElevatedButton.icon(
                                        onPressed: () {}, // TODO Edit Profile Dialog
                                        icon: const Icon(Icons.edit, size: 16),
                                        label: const Text('Edit Profile'),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: Colors.white.withOpacity(0.2),
                                          foregroundColor: Colors.white,
                                          elevation: 0,
                                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                          minimumSize: const Size(0, 0),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            margin: const EdgeInsets.symmetric(horizontal: 24.0),
                            decoration: BoxDecoration(
                              color: AppTheme.surface,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: AppTheme.border),
                            ),
                            child: Column(
                              children: [
                                _buildMenuTile(context, Icons.person_outline, 'Account Information'),
                                const Divider(height: 1, color: AppTheme.border),
                                _buildMenuTile(context, Icons.desktop_windows_outlined, 'Desktop Connection', trailing: _buildConnectionBadge()),
                                const Divider(height: 1, color: AppTheme.border),
                                _buildMenuTile(
                                  context,
                                  Icons.notifications_none,
                                  'Notifications',
                                  onTap: () {
                                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsScreen()));
                                  },
                                ),
                                const Divider(height: 1, color: AppTheme.border),
                                _buildMenuTile(
                                  context,
                                  Icons.apps_rounded,
                                  'Applications',
                                  onTap: () {
                                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AppsScreen()));
                                  },
                                ),
                                const Divider(height: 1, color: AppTheme.border),
                                _buildMenuTile(
                                  context,
                                  Icons.schedule,
                                  'Schedules',
                                  onTap: () {
                                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SchedulesScreen()));
                                  },
                                ),
                                const Divider(height: 1, color: AppTheme.border),
                                const _AppearanceTile(),
                                const Divider(height: 1, color: AppTheme.border),
                                _buildMenuTile(
                                  context, 
                                  Icons.memory, 
                                  'Neuro Memory',
                                  onTap: () {
                                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NeuroMemoryScreen()));
                                  },
                                ),
                                const Divider(height: 1, color: AppTheme.border),
                                _buildMenuTile(context, Icons.verified_user_outlined, 'Security'),
                                const Divider(height: 1, color: AppTheme.border),
                                _buildMenuTile(context, Icons.help_outline, 'Help & Support'),
                                const Divider(height: 1, color: AppTheme.border),
                                _buildMenuTile(
                                  context,
                                  Icons.info_outline,
                                  'About NeuroDesk AI',
                                  onTap: () {
                                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AboutScreen()));
                                  },
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 24),
                          Container(
                            margin: const EdgeInsets.symmetric(horizontal: 24.0),
                            decoration: BoxDecoration(
                              color: AppTheme.surface,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: AppTheme.border),
                            ),
                            child: Material(type: MaterialType.transparency, child: ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 8.0),
                              leading: const Icon(Icons.logout, color: Colors.red),
                              title: const Text('Logout', style: TextStyle(color: Colors.red, fontSize: 16, fontWeight: FontWeight.bold)),
                              onTap: () async {
                                final confirm = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    title: const Text('Logout'),
                                    content: const Text('Are you sure you want to log out?'),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.of(context).pop(false),
                                        child: const Text('Cancel', style: TextStyle(color: AppTheme.textLight)),
                                      ),
                                      ElevatedButton(
                                        onPressed: () => Navigator.of(context).pop(true),
                                        style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                                        child: const Text('Logout'),
                                      ),
                                    ],
                                  ),
                                );
                                
                                if (confirm == true) {
                                  await ref.read(authViewModelProvider.notifier).logout();
                                  // Clear pairing so next login requires QR scan again
                                  final prefs = await SharedPreferences.getInstance();
                                  await prefs.remove('paired_device_id');
                                  if (context.mounted) {
                                    Navigator.of(context).pushReplacement(
                                      MaterialPageRoute(builder: (_) => const LoginScreen()),
                                    );
                                  }
                                }
                              },
                            )),
                          ),
                          const SizedBox(height: 32),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildMenuTile(BuildContext context, IconData icon, String title, {Widget? trailing, VoidCallback? onTap}) {
    return Material(type: MaterialType.transparency, child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 8.0),
      leading: Icon(icon, color: AppTheme.textDark, size: 28),
      title: Text(title, style: const TextStyle(color: AppTheme.textDark, fontSize: 16, fontWeight: FontWeight.w500)),
      trailing: trailing ?? const Icon(Icons.chevron_right, color: AppTheme.textDark),
      onTap: onTap ?? () {},
    ));
  }

  Widget _buildConnectionBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: AppTheme.successGreen.withOpacity(0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
              color: AppTheme.successGreen,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          const Text(
            'Connected',
            style: TextStyle(color: AppTheme.successGreen, fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }
}


/// Light / Dark / System choice. System (the default) follows the phone's setting.
class _AppearanceTile extends ConsumerWidget {
  const _AppearanceTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.palette_outlined, color: AppTheme.textDark, size: 28),
            const SizedBox(width: 16),
            const Text('Appearance', style: TextStyle(color: AppTheme.textDark, fontSize: 16, fontWeight: FontWeight.w500)),
          ]),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<ThemeMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto, size: 18), label: Text('System')),
                ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_outlined, size: 18), label: Text('Light')),
                ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_outlined, size: 18), label: Text('Dark')),
              ],
              selected: {mode},
              onSelectionChanged: (v) => ref.read(themeModeProvider.notifier).set(v.first),
            ),
          ),
        ],
      ),
    );
  }
}
