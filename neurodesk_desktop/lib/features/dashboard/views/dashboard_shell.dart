import '../../remote_desktop/remote_desktop_banner.dart';
import '../../remote_view/remote_view_banner.dart';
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
import '../../../core/permissions/pending_approvals.dart';
import '../../../core/settings/app_settings.dart';
import '../../agent/views/approval_host.dart';
import '../../premium/premium.dart';
import '../../agent/viewmodels/agent_provider.dart';

/// Every page in the sidebar: (title, icon, route). Section headers have no route.
const _nav = <(String, String, String?)>[
  ('Dashboard', 'assets/images/home.svg', '/dashboard'),
  ('Task History', 'assets/images/history.svg', '/history'),
  ('Email', 'assets/images/email.svg', '/email'),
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
      drawer: wide ? null : Drawer(backgroundColor: AppTheme.backgroundWhite, shape: const RoundedRectangleBorder(), child: const SafeArea(child: _Sidebar(inDrawer: true))),
      body: Row(
        children: [
          if (wide) FadeSlideIn(offset: const Offset(-48, 0), child: const _Sidebar()),
          Expanded(
            child: Column(
              children: [
                const RemoteViewBanner(),
                const RemoteDesktopBanner(),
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
    final title = _nav.firstWhere((n) => n.$3 != null && path.startsWith(n.$3!), orElse: () => ('NeuroDesk Ai', '', null)).$1;
    final ws = ref.read(desktopWsServiceProvider);
    final dark = ref.watch(isDarkProvider);
    return Container(
      height: 56,
      padding: EdgeInsets.symmetric(horizontal: padding),
      decoration: BoxDecoration(color: AppTheme.backgroundWhite, border: Border(bottom: BorderSide(color: AppTheme.borderGrey))),
      child: Row(
        children: [
          if (showMenu)
            Builder(builder: (ctx) => IconButton(
                  tooltip: tr('Menu'),
                  icon: Icon(Icons.menu_rounded, color: AppTheme.textDark),
                  onPressed: () => Scaffold.of(ctx).openDrawer(),
                )),
          Text(tr(title), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
          const Spacer(),
          const ProChip(),
          const SizedBox(width: 10),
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
                child: StatusBadge(label: label, color: color),
              );
            },
          ),
          const SizedBox(width: 10),
          _BarIcon(
            tooltip: tr(dark ? 'Switch to light theme' : 'Switch to dark theme'),
            icon: dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            onTap: () => ref.read(appSettingsProvider.notifier).setThemeMode(dark ? ThemeMode.light : ThemeMode.dark),
          ),
          const SizedBox(width: 6),
          _BarIcon(tooltip: tr('Show QR code to link your phone again'), icon: Icons.qr_code_2_rounded, onTap: () => context.go('/connection')),
        ],
      ),
    );
  }
}

class _BarIcon extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  const _BarIcon({required this.tooltip, required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: Material(
          color: AppTheme.backgroundWhite,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9), side: BorderSide(color: AppTheme.borderGrey)),
          child: InkWell(
            customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
            onTap: onTap,
            child: SizedBox(width: 34, height: 34, child: Icon(icon, size: 18, color: AppTheme.textDark)),
          ),
        ),
      );
}

/// Pill with a dot and a label: status is never shown by colour alone.
class StatusBadge extends StatelessWidget {
  final String label;
  final Color color;
  const StatusBadge({super.key, required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(color: color.withValues(alpha: AppTheme.dark ? 0.16 : 0.12), borderRadius: BorderRadius.circular(999)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: color)),
        ]),
      );
}

class _Sidebar extends ConsumerWidget {
  final bool inDrawer;
  const _Sidebar({this.inDrawer = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentPath = GoRouterState.of(context).uri.path;
    final profile = ref.watch(profileProvider).value;
    return Container(
      width: inDrawer ? null : 240,
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        border: inDrawer ? null : Border(right: BorderSide(color: AppTheme.borderGrey)),
      ),
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 14),
            child: Row(children: [
              const _LogoMark(),
              const SizedBox(width: 10),
              Flexible(child: Text('NeuroDesk Ai', overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: AppTheme.textDark))),
            ]),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                for (final n in _nav)
                  if (n.$3 == null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 16, 10, 6),
                      child: Text(tr(n.$1), style: TextStyle(fontSize: 10.5, color: AppTheme.textLight, fontWeight: FontWeight.w600, letterSpacing: 0.8)),
                    )
                  else
                    _item(context, n.$1, n.$2, n.$3!, currentPath),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const _AgentStatusPill(),
          const SizedBox(height: 8),
          Divider(color: AppTheme.borderGrey, height: 1),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(AppTheme.rSm),
                onTap: () {
                  if (inDrawer) Navigator.of(context).pop();
                  context.go('/settings?section=account');
                },
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Row(children: [
                    CircleAvatar(
                      radius: 15,
                      backgroundColor: AppTheme.fill,
                      foregroundImage: profile?.avatar != null ? NetworkImage(profile!.avatar!) : null,
                      child: Text(profile?.initials ?? '', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(profile == null ? tr('Account') : (profile.name.isNotEmpty ? profile.name : profile.email),
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
                        if (profile != null && profile.name.isNotEmpty)
                          Text(profile.email, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: AppTheme.textLight)),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
            IconButton(
              tooltip: tr('Logout'),
              icon: Icon(Icons.logout_rounded, size: 18, color: AppTheme.textLight),
              onPressed: () => confirmLogout(context),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _item(BuildContext context, String title, String iconPath, String path, String currentPath) {
    final isSelected = currentPath.startsWith(path);
    final fg = isSelected ? AppTheme.accent : AppTheme.textLight;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: isSelected ? AppTheme.secondaryBlue : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: AppTheme.fill,
          onTap: () {
            if (inDrawer) Navigator.of(context).pop();
            context.go(path);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(children: [
              SvgPicture.asset(iconPath, colorFilter: ColorFilter.mode(fg, BlendMode.srcIn), width: 18, height: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(tr(title),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: isSelected ? AppTheme.accent : AppTheme.textDark, fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500, fontSize: 13)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _LogoMark extends StatelessWidget {
  const _LogoMark();

  @override
  Widget build(BuildContext context) => Image.asset('assets/images/applogo.png',
      width: 30, height: 30, errorBuilder: (c, e, s) => const Icon(Icons.memory, color: AppTheme.primaryBlue, size: 30));
}

/// Persistent agent state shown at the bottom of the sidebar:
/// Online, Working, Waiting for Approval, Paused, Offline.
class _AgentStatusPill extends ConsumerWidget {
  const _AgentStatusPill();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final agent = ref.watch(agentProvider);
    final pending = ref.watch(pendingApprovalsProvider);
    final (String label, String sub, Color color, bool live) = !agent.isRunning
        ? (tr('Agent Offline'), tr('Local agent is not running'), AppTheme.textLight, false)
        : agent.stopped
            ? (tr('Agent Paused'), tr('Resume from the dashboard'), AppTheme.accent, false)
            : pending.items.isNotEmpty
                ? (tr('Waiting for Approval'), '${pending.items.length} ${tr('pending')}', AppTheme.warningYellow, true)
                : pending.inFlight.isNotEmpty
                    ? (tr('Agent Working'), tr('Running your task'), AppTheme.cyan, true)
                    : (tr('Agent Online'), tr('Ready for tasks'), AppTheme.successGreen, false);
    return Tooltip(
      message: tr('Status of the agent on this PC'),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(color: color.withValues(alpha: AppTheme.dark ? 0.14 : 0.10), borderRadius: BorderRadius.circular(AppTheme.rMd)),
        child: Row(children: [
          live ? PulseDot(color: color) : Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: color)),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: AppTheme.textLight)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// A softly pulsing dot for live agent activity. Holds still under reduced-motion settings.
class PulseDot extends StatefulWidget {
  final Color color;
  const PulseDot({super.key, required this.color});

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.of(context).disableAnimations;
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) {
        final t = still ? 1.0 : _c.value;
        return Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: widget.color.withValues(alpha: 0.45 + 0.55 * t),
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(color: widget.color.withValues(alpha: 0.3), spreadRadius: 2 + 2 * t)],
          ),
        );
      },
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
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Logout'), style: const TextStyle(color: AppTheme.errorRed))),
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
