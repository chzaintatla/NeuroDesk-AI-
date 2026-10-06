import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/features/dashboard/views/home_dashboard.dart';
import 'package:neurodesk/features/chat/views/chat_screen.dart';
import 'package:neurodesk/features/history/views/history_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screen.dart';
import 'package:neurodesk/core/widgets/double_back_exit_wrapper.dart';

class MainLayout extends StatefulWidget {
  const MainLayout({super.key});

  @override
  State<MainLayout> createState() => _MainLayoutState();
}

class _MainLayoutState extends State<MainLayout> with SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  late final AnimationController _tabFade = AnimationController(vsync: this, duration: kAnimMedium, value: 1);

  @override
  void initState() {
    super.initState();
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
  void dispose() {
    _tabFade.dispose();
    super.dispose();
  }

  final List<Widget> _screens = [
    const HomeDashboard(),
    const ChatScreen(),
    const HistoryScreen(),
    const ProfileScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return DoubleBackExitWrapper(
      child: Scaffold(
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
        bottomNavigationBar: BottomNavigationBar(
          currentIndex: _currentIndex,
          onTap: (index) {
            if (index == _currentIndex) return;
            setState(() {
              _currentIndex = index;
            });
            _tabFade.forward(from: 0);
          },
          type: BottomNavigationBarType.fixed,
          selectedItemColor: AppTheme.primaryBlue,
          unselectedItemColor: AppTheme.textLight,
          items: const [
            BottomNavigationBarItem(
              icon: Icon(Icons.home_outlined),
              activeIcon: Icon(Icons.home),
              label: 'Home',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.chat_bubble_outline),
              activeIcon: Icon(Icons.chat_bubble),
              label: 'Chat',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.history),
              activeIcon: Icon(Icons.history),
              label: 'History',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.person_outline),
              activeIcon: Icon(Icons.person),
              label: 'Profile',
            ),
          ],
        ),
      ),
    );
  }
}
