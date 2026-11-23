import 'package:flutter/material.dart';
import 'package:neurodesk/features/dashboard/widgets/ask_ai_fab.dart' show AiChatIcon;
import 'package:neurodesk/features/dashboard/widgets/app_drawer.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/features/dashboard/views/home_dashboard.dart';
import 'package:neurodesk/features/chat/views/chat_screen.dart';
import 'package:neurodesk/features/history/views/history_screen.dart';
import 'package:neurodesk/features/tools/views/tools_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screen.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';
import 'package:neurodesk/core/i18n.dart';

/// Back on the main screens: the side menu closes first (it handles that itself), then any tab goes back to Home, and on Home the
/// exit sheet opens. Back (or a swipe down) closes the sheet; its one button, "Tap to exit", leaves the app.
class _BackScope extends ConsumerStatefulWidget {
  const _BackScope({required this.child});
  final Widget child;

  @override
  ConsumerState<_BackScope> createState() => _BackScopeState();
}

class _BackScopeState extends ConsumerState<_BackScope> {
  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (SideMenu.of(context).isOpen) return; // the menu's own back handling closes it
          final navigator = Navigator.of(context);
          if (navigator.canPop()) {
            navigator.pop();
          } else if (ref.read(mainTabProvider) != 0) {
            ref.read(mainTabProvider.notifier).goIndex(0);
          } else {
            AppSheet.exitApp(context);
          }
        },
        child: widget.child,
      );
}

class MainLayout extends ConsumerStatefulWidget {
  const MainLayout({super.key});

  @override
  ConsumerState<MainLayout> createState() => _MainLayoutState();
}

class _MainLayoutState extends ConsumerState<MainLayout> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _tabFade = AnimationController(vsync: this, duration: kAnimMedium, value: 1);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Anything that happened while the app was closed (finished tasks, schedules) is picked up now.
    WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(notificationsViewModelProvider.notifier).catchUp());
    // Signed in by now, so a notification prompt has context.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Only prompt if not decided yet; the sheet explains why before the system dialog.
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('notif_prompted') ?? false) return; // asked once; they can enable it from Settings later
      await prefs.setBool('notif_prompted', true);
      if (mounted) await PermissionGate.ensure(context, AppPermission.notifications);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) ref.read(notificationsViewModelProvider.notifier).catchUp();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabFade.dispose();
    super.dispose();
  }

  final List<Widget> _screens = [const HomeDashboard(), const ChatScreen(), const ToolsScreen(), const HistoryScreen(), const ProfileScreen()];

  @override
  Widget build(BuildContext context) {
    final currentIndex = ref.watch(mainTabProvider);
    ref.listen(mainTabProvider, (_, _) => _tabFade.forward(from: 0));
    return SideMenu(
      edgeSwipe: currentIndex == 0, // swiping from the edge is for Home only
      child: _BackScope(
        child: Scaffold(
          // IndexedStack keeps every tab alive: the chat tab must keep listening for
          // results from the desktop while another tab is showing.
          body: FadeTransition(
            opacity: CurvedAnimation(parent: _tabFade, curve: Curves.easeOutCubic),
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(0, 0.03), end: Offset.zero).animate(CurvedAnimation(parent: _tabFade, curve: Curves.easeOutCubic)),
              child: IndexedStack(index: currentIndex, children: _screens),
            ),
          ),
          // Home draws its own "Ask AI" button (it reacts to Home's scrolling).
          // Smaller labels so long ones like "Profile" are not clipped.
          // Hidden while the keyboard is open, so the chat box sits right above it.
          // Kept mounted (Offstage, not null) so its elements are not torn down mid-frame.
          bottomNavigationBar: Offstage(
            offstage: MediaQuery.viewInsetsOf(context).bottom > 0,
            child: NavigationBarTheme(
              data: NavigationBarTheme.of(context).copyWith(
                indicatorColor: Colors.transparent, // the gradient pill is drawn by _navIcon
                labelTextStyle: WidgetStateProperty.resolveWith(
                  (s) => TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    height: 1.1,
                    color: s.contains(WidgetState.selected) ? (Theme.of(context).brightness == Brightness.dark ? const Color(0xFFC4B5FD) : const Color(0xFF7C3AED)) : null,
                  ),
                ),
                labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
              ),
              child: NavigationBar(
                selectedIndex: currentIndex,
                animationDuration: kAnimMedium,
                onDestinationSelected: (index) => ref.read(mainTabProvider.notifier).goIndex(index),
                destinations: [
                  _dest(Icons.home_outlined, Icons.home, 'Home'),
                  _dest(Icons.chat_bubble_outline, Icons.chat_bubble, 'Chat', custom: const AiChatIcon(), customSelected: const AiChatIcon(color: Colors.white, active: true)),
                  _dest(Icons.handyman_outlined, Icons.handyman, 'Tools'),
                  _dest(Icons.history, Icons.history_toggle_off, 'History'),
                  _dest(Icons.person_outline, Icons.person, 'Profile'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // The label is always visible, so the built-in tooltip (which also showed on a plain tap and covered the
  // chat box) is off; a long-press still shows one, above the bar.
  NavigationDestination _dest(IconData icon, IconData selected, String label, {Widget? custom, Widget? customSelected}) => NavigationDestination(
    tooltip: '',
    icon: Tooltip(message: tr(label), triggerMode: TooltipTriggerMode.longPress, preferBelow: false, verticalOffset: 34, child: custom ?? Icon(icon)),
    selectedIcon: Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF4F46E5)]),
        borderRadius: BorderRadius.circular(16),
      ),
      child: customSelected ?? Icon(selected, color: Colors.white),
    ),
    label: tr(label),
  );
}
