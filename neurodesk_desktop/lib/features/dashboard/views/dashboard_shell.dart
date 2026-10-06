import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../../agent/views/approval_host.dart';

class DashboardShell extends ConsumerWidget {
  final Widget child;
  const DashboardShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    return ApprovalHost(child: Scaffold(
      backgroundColor: AppTheme.backgroundWhite,
      body: Row(
        children: [
          // Sidebar
          if (responsive.screenWidth > 800) FadeSlideIn(offset: const Offset(-48, 0), child: _buildSidebar(context, responsive)),
          
          // Main Content Area
          Expanded(
            child: Column(
              children: [
                FadeSlideIn(offset: const Offset(0, -16), child: _buildTopBar(context, responsive)),
                Expanded(
                  child: Container(
                    color: const Color(0xFFF8F9FA), // Slightly off-white background for content
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ));
  }

  Widget _buildTopBar(BuildContext context, ResponsiveLayout responsive) {
    return Container(
      height: 60,
      padding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin20),
      decoration: const BoxDecoration(
        color: AppTheme.backgroundWhite,
        border: Border(bottom: BorderSide(color: AppTheme.borderGrey)),
      ),
      child: Row(
        children: [
          // If sidebar is hidden on small screens, show menu icon
          if (responsive.screenWidth <= 800)
            IconButton(
              icon: const Icon(Icons.menu, color: AppTheme.textDark),
              onPressed: () {
                // TODO: Open Drawer
              },
            ),
          
          const Spacer(),
          
          // Window Controls (Mock)
          const Icon(Icons.remove, size: 20, color: AppTheme.textLight),
          const SizedBox(width: 16),
          const Icon(Icons.check_box_outline_blank, size: 16, color: AppTheme.textLight),
          const SizedBox(width: 16),
          const Icon(Icons.close, size: 20, color: AppTheme.textLight),
        ],
      ),
    );
  }

  Widget _buildSidebar(BuildContext context, ResponsiveLayout responsive) {
    final String currentPath = GoRouterState.of(context).uri.path;
    
    return Container(
      width: 250,
      decoration: const BoxDecoration(
        color: AppTheme.backgroundWhite,
        border: Border(right: BorderSide(color: AppTheme.borderGrey)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Logo Area
          Padding(
            padding: const EdgeInsets.all(20.0),
            child: Row(
              children: [
                // Try to load asset, fallback to icon if not found
                Image.asset('assets/images/applogo.png', width: 30, height: 30, errorBuilder: (c, e, s) => const Icon(Icons.memory, color: AppTheme.primaryBlue, size: 30)),
                const SizedBox(width: 12),
                const Text(
                  'NeuroDesk AI Agent',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ],
            ),
          ),
          
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                _sidebarItem(context, 'Dashboard', 'assets/images/home.svg', '/dashboard', currentPath),
                _sidebarItem(context, 'Chat Assistant', 'assets/images/chat.svg', '/chat', currentPath),
                _sidebarItem(context, 'Task History', 'assets/images/history.svg', '/history', currentPath),
                _sidebarItem(context, 'Schedules', 'assets/images/calendar.svg', '/schedules', currentPath),
                _sidebarItem(context, 'Files', 'assets/images/folder.svg', '/files', currentPath),
                _sidebarItem(context, 'Applications', 'assets/images/apps.svg', '/apps', currentPath),
                _sidebarItem(context, 'Browser Automation', 'assets/images/automation.svg', '/browser', currentPath),
                _sidebarItem(context, 'Email Assistant', 'assets/images/email.svg', '/email', currentPath),
                _sidebarItem(context, 'System Control', 'assets/images/agent.svg', '/system', currentPath),

                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16, horizontal: 16),
                  child: Text('LEARNING & MEMORY', style: TextStyle(fontSize: 10, color: AppTheme.textLight, fontWeight: FontWeight.bold)),
                ),

                _sidebarItem(context, 'Neuro Memory', 'assets/images/memory.svg', '/memory', currentPath),
                _sidebarItem(context, 'Smart Habits', 'assets/images/automation (2).svg', '/habits', currentPath),

                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16, horizontal: 16),
                  child: Text('SETTINGS', style: TextStyle(fontSize: 10, color: AppTheme.textLight, fontWeight: FontWeight.bold)),
                ),

                _sidebarItem(context, 'Settings', 'assets/images/settings.svg', '/settings', currentPath),
                _sidebarItem(context, 'About', 'assets/images/about.svg', '/about', currentPath),
              ],
            ),
          ),

          // Logout button at bottom of sidebar
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                const Divider(color: AppTheme.borderGrey, height: 1),
                const SizedBox(height: 4),
                Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  child: ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    leading: const Icon(Icons.logout, color: Colors.red, size: 20),
                    title: const Text('Logout', style: TextStyle(color: Colors.red, fontWeight: FontWeight.w600, fontSize: 14)),
                    onTap: () => _logout(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _logout(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Logout'),
        content: const Text('Are you sure you want to logout?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Logout', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_token');
    await prefs.remove('access_token');
    await prefs.remove('device_id');
    if (context.mounted) context.go('/login');
  }

  Widget _sidebarItem(BuildContext context, String title, String iconPath, String path, String currentPath) {
    final isSelected = currentPath.startsWith(path);

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: AnimatedContainer(
        duration: kAnimFast,
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.secondaryBlue : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          leading: SvgPicture.asset(
            iconPath,
            colorFilter: ColorFilter.mode(
              isSelected ? AppTheme.primaryBlue : AppTheme.textLight,
              BlendMode.srcIn,
            ),
            width: 20,
            height: 20,
          ),
          title: Text(
            title,
            style: TextStyle(
              color: isSelected ? AppTheme.primaryBlue : AppTheme.textDark,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              fontSize: 14,
            ),
          ),
          dense: true,
          onTap: () => context.go(path),
        ),
      ),
      ),
    );
  }
}
