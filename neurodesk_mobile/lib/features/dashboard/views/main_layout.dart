import 'package:flutter/material.dart';
import 'package:neurodesk/features/dashboard/widgets/app_drawer.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/features/dashboard/views/home_dashboard.dart';
import 'package:neurodesk/features/chat/views/chat_screen.dart';
import 'package:neurodesk/features/history/views/history_screen.dart';
import 'package:neurodesk/features/tools/views/tools_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screen.dart';
import 'package:neurodesk/core/widgets/double_back_exit_wrapper.dart';
import 'package:neurodesk/core/i18n.dart';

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

  final List<Widget> _screens = [
    const HomeDashboard(),
    const ChatScreen(),
    const ToolsScreen(),
    const HistoryScreen(),
    const ProfileScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    final _currentIndex = ref.watch(mainTabProvider);
    ref.listen(mainTabProvider, (_, __) => _tabFade.forward(from: 0));
    return DoubleBackExitWrapper(
      child: Scaffold(
        drawer: const AppDrawer(),
        drawerEnableOpenDragGesture: _currentIndex == 0, // swiping from the edge is for Home only
        // IndexedStack keeps every tab alive: the chat tab must keep listening for
        // results from the desktop while another tab is showing.
        body: FadeTransition(
          opacity: CurvedAnimation(parent: _tabFade, curve: Curves.easeOutCubic),
          child: SlideTransition(
            position: Tween<Offset>(begin: const Offset(0, 0.03), end: Offset.zero)
                .animate(CurvedAnimation(parent: _tabFade, curve: Curves.easeOutCubic)),
            child: IndexedStack(index: _currentIndex, children: _screens),
          ),
        ),
        // Quick way into Chat from Home; it slides away on the other tabs.
        floatingActionButton: AnimatedScale(
          scale: _currentIndex == 0 ? 1 : 0,
          duration: kAnimFast,
          curve: Curves.easeOutBack,
          child: FloatingActionButton(
            heroTag: 'home_chat_fab',
            tooltip: tr('Chat'),
            backgroundColor: AppTheme.primaryBlue,
            foregroundColor: Colors.white,
            onPressed: _currentIndex == 0 ? () => ref.read(mainTabProvider.notifier).go(MainTab.chat) : null,
            child: const Icon(Icons.chat_bubble),
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _currentIndex,
          animationDuration: kAnimMedium,
          onDestinationSelected: (index) => ref.read(mainTabProvider.notifier).goIndex(index),
          destinations: [
            NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: tr('Home')),
            NavigationDestination(icon: Icon(Icons.chat_bubble_outline), selectedIcon: Icon(Icons.chat_bubble), label: tr('Chat')),
            NavigationDestination(icon: Icon(Icons.handyman_outlined), selectedIcon: Icon(Icons.handyman), label: tr('Tools')),
            NavigationDestination(icon: Icon(Icons.history), selectedIcon: Icon(Icons.history_toggle_off), label: tr('History')),
            NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: tr('Profile')),
          ],
        ),
      ),
    );
  }
}
