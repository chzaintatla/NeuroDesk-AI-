import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/profile_provider.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/websocket_service.dart';
import '../../agent/views/approval_host.dart';

/// Every page in the sidebar: (title, icon, route). Section headers have no route.
const _nav = <(String, String, String?)>[
  ('Dashboard', 'assets/images/home.svg', '/dashboard'),
  ('Chat Assistant', 'assets/images/chat.svg', '/chat'),
  ('Task History', 'assets/images/history.svg', '/history'),
  ('Schedules', 'assets/images/calendar.svg', '/schedules'),
  ('Files', 'assets/images/folder.svg', '/files'),
  ('Applications', 'assets/images/apps.svg', '/apps'),
  ('Browser Automation', 'assets/images/automation.svg', '/browser'),
  ('Email Assistant', 'assets/images/email.svg', '/email'),
  ('Fill a Form', 'assets/images/email.svg', '/forms'),
  ('Terminal', 'assets/images/advanced.svg', '/terminal'),
  ('System Control', 'assets/images/agent.svg', '/system'),
  ('LEARNING & MEMORY', '', null),
  ('Neuro Memory', 'assets/images/memory.svg', '/memory'),
  ('Smart Habits', 'assets/images/automation (2).svg', '/habits'),
  ('SETTINGS', '', null),
  ('Settings', 'assets/images/settings.svg', '/settings'),
  ('About', 'assets/images/about.svg', '/about'),
];

class DashboardShell extends ConsumerWidget {
  final Widget child;
  const DashboardShell({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );
    final wide = responsive.screenWidth > 800;

    return ApprovalHost(child: Scaffold(
      backgroundColor: AppTheme.backgroundWhite,
      // narrow windows: the same menu, as a drawer opened from the top bar
      drawer: wide ? null : Drawer(backgroundColor: AppTheme.backgroundWhite, child: const SafeArea(child: _Sidebar(inDrawer: true))),
      body: Row(
        children: [
          if (wide) FadeSlideIn(offset: const Offset(-48, 0), child: const _Sidebar()),
          Expanded(
            child: Column(
              children: [
                FadeSlideIn(offset: const Offset(0, -16), child: _TopBar(showMenu: !wide, padding: responsive.paddingMargin20)),
                Expanded(child: Container(color: AppTheme.canvas, child: child)),
              ],
            ),
          ),
        ],
      ),
    ));
  }
}

class _TopBar extends ConsumerWidget {
  final bool showMenu;
  final double padding;
  const _TopBar({required this.showMenu, required this.padding});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final path = GoRouterState.of(context).uri.path;
    final title = _nav.firstWhere((n) => n.$3 != null && path.startsWith(n.$3!), orElse: () => ('NeuroDesk AI', '', null)).$1;
    final profile = ref.watch(profileProvider).value;
    final ws = ref.read(desktopWsServiceProvider);
    return Container(
      height: 60,
      padding: EdgeInsets.symmetric(horizontal: padding),
      decoration: BoxDecoration(color: AppTheme.backgroundWhite, border: Border(bottom: BorderSide(color: AppTheme.borderGrey))),
      child: Row(
        children: [
          if (showMenu)
            Builder(builder: (ctx) => IconButton(
                  tooltip: tr('Menu'),
                  icon: Icon(Icons.menu, color: AppTheme.textDark),
                  onPressed: () => Scaffold.of(ctx).openDrawer(),
                )),
          Text(tr(title), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppTheme.textDark)),
          const Spacer(),
          ValueListenableBuilder<String>(
            valueListenable: ws.status,
            builder: (_, s, _) {
              final (label, color) = switch (s) {
                'online' => (tr('Connected'), AppTheme.successGreen),
                'connecting' => (tr('Connecting…'), AppTheme.warningYellow),
                _ => (tr('Offline'), AppTheme.errorRed),
              };
              return Tooltip(
                message: tr('Connection to the NeuroDesk server, which brings tasks from your phone'),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.circle, size: 8, color: color),
                    const SizedBox(width: 6),
                    Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
                  ]),
                ),
              );
            },
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: tr('Show QR code to link your phone again'),
            icon: Icon(Icons.qr_code_2, color: AppTheme.textDark),
            onPressed: () => context.go('/connection'),
          ),
          const SizedBox(width: 8),
          if (profile != null)
            Tooltip(
              message: profile.email,
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => context.go('/settings?section=account'),
                child: Row(children: [
                  CircleAvatar(
                    radius: 15,
                    backgroundColor: AppTheme.secondaryBlue,
                    foregroundImage: profile.avatar != null ? NetworkImage(profile.avatar!) : null,
                    child: Text(profile.initials, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppTheme.accent)),
                  ),
                  const SizedBox(width: 8),
                  Text(profile.name.isNotEmpty ? profile.name : profile.email, style: TextStyle(fontSize: 13, color: AppTheme.textDark)),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  final bool inDrawer;
  const _Sidebar({this.inDrawer = false});

  @override
  Widget build(BuildContext context) {
    final currentPath = GoRouterState.of(context).uri.path;
    return Container(
      width: inDrawer ? null : 250,
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        border: inDrawer ? null : Border(right: BorderSide(color: AppTheme.borderGrey)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(20.0),
            child: Row(
              children: [
                Image.asset('assets/images/applogo.png', width: 30, height: 30, errorBuilder: (c, e, s) => const Icon(Icons.memory, color: AppTheme.primaryBlue, size: 30)),
                const SizedBox(width: 12),
                Flexible(child: Text('NeuroDesk AI Agent', overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: AppTheme.textDark))),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final n in _nav)
                  if (n.$3 == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
                      child: Text(tr(n.$1), style: TextStyle(fontSize: 10, color: AppTheme.textLight, fontWeight: FontWeight.bold)),
                    )
                  else
                    _item(context, n.$1, n.$2, n.$3!, currentPath),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Divider(color: AppTheme.borderGrey, height: 1),
                const SizedBox(height: 4),
                Material(
                  color: Colors.transparent,
                  child: ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    leading: const Icon(Icons.qr_code_2, color: AppTheme.primaryBlue, size: 20),
                    title: Text(tr('Scan QR again'), style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w600, fontSize: 14)),
                    subtitle: Text(tr('Link your phone again'), style: TextStyle(color: AppTheme.textLight, fontSize: 11)),
                    onTap: () => context.go('/connection'),
                  ),
                ),
                Material(
                  color: Colors.transparent,
                  child: ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    leading: const Icon(Icons.logout, color: Colors.red, size: 20),
                    title: Text(tr('Logout'), style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600, fontSize: 14)),
                    onTap: () => confirmLogout(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _item(BuildContext context, String title, String iconPath, String path, String currentPath) {
    final isSelected = currentPath.startsWith(path);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: AnimatedContainer(
        duration: kAnimFast,
        curve: Curves.easeOut,
        decoration: BoxDecoration(color: isSelected ? AppTheme.secondaryBlue : Colors.transparent, borderRadius: BorderRadius.circular(14), border: isSelected ? Border.all(color: AppTheme.primaryBlue.withValues(alpha: 0.25)) : null),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: ListTile(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            leading: SvgPicture.asset(iconPath,
                colorFilter: ColorFilter.mode(isSelected ? AppTheme.accent : AppTheme.textLight, BlendMode.srcIn), width: 20, height: 20),
            title: Text(tr(title),
                style: TextStyle(color: isSelected ? AppTheme.accent : AppTheme.textDark, fontWeight: isSelected ? FontWeight.bold : FontWeight.normal, fontSize: 14)),
            dense: true,
            onTap: () {
              if (inDrawer) Navigator.of(context).pop();
              context.go(path);
            },
          ),
        ),
      ),
    );
  }
}

/// Asks, then signs out of this PC: the session is ended on the server, tokens are forgotten,
/// and the app returns to the sign-in screen.
Future<void> confirmLogout(BuildContext context) async {
  final confirm = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Logout')),
      content: Text(tr('Are you sure you want to logout?')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Logout'), style: const TextStyle(color: Colors.red))),
      ],
    ),
  );
  if (confirm != true) return;
  try {
    await apiClient.post('/auth/logout').timeout(const Duration(seconds: 10));
  } catch (_) {/* offline: still sign out here */}
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('auth_token');
  await prefs.remove('access_token');
  await prefs.remove('device_id');
  if (context.mounted) context.go('/login');
}
