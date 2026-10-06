import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/splash/views/splash_screen.dart';
import '../../features/auth/views/onboarding_screen.dart';
import '../../features/auth/views/login_screen.dart';
import '../../features/auth/views/signup_screen.dart';
import '../../features/auth/views/otp_verification_screen.dart';
import '../../features/auth/views/forgot_password_screen.dart';
import '../../features/auth/views/new_password_screen.dart';
import '../../features/connection/views/desktop_connection_screen.dart';
import '../../features/dashboard/views/dashboard_shell.dart';
import '../../features/dashboard/views/dashboard_screen.dart';
import '../../features/chat/views/chat_screen.dart';
import '../../features/history/views/task_history_screen.dart';
import '../../features/schedules/views/schedules_screen.dart';
import '../../features/about/views/about_screen.dart';
import '../../features/settings/views/settings_screen.dart';
import '../../features/memory/views/memory_screen.dart';
import '../../features/apps/views/apps_screen.dart';
import '../../features/tools/views/actions_screen.dart';
import '../../features/tools/views/habits_screen.dart';

final GlobalKey<NavigatorState> _rootNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<NavigatorState> _shellNavigatorKey = GlobalKey<NavigatorState>();

// Placeholder screen for sections not yet fully built
class _PlaceholderScreen extends StatelessWidget {
  final String title;
  const _PlaceholderScreen(this.title);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.construction, size: 64, color: Color(0xFF94A3B8)),
            const SizedBox(height: 16),
            Text(title,
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Color(0xFF1E293B))),
            const SizedBox(height: 8),
            const Text('This section is coming soon.',
                style: TextStyle(color: Color(0xFF94A3B8))),
          ],
        ),
      ),
    );
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/splash',
    routes: [
      GoRoute(path: '/splash', builder: (_, __) => const SplashScreen()),
      GoRoute(path: '/onboarding', builder: (_, __) => const OnboardingScreen()),
      GoRoute(path: '/login', builder: (_, __) => const LoginScreen()),
      GoRoute(path: '/signup', builder: (_, __) => const SignupScreen()),
      GoRoute(
        path: '/verify-otp',
        builder: (context, state) => OtpVerificationScreen(email: state.extra as String? ?? ''),
      ),
      GoRoute(path: '/forgot-password', builder: (_, __) => const ForgotPasswordScreen()),
      GoRoute(
        path: '/reset-code',
        builder: (context, state) => OtpVerificationScreen(email: state.extra as String? ?? '', reset: true),
      ),
      GoRoute(
        path: '/new-password',
        builder: (context, state) {
          final extra = (state.extra as Map?) ?? const {};
          return NewPasswordScreen(email: extra['email'] as String? ?? '', token: extra['token'] as String? ?? '');
        },
      ),
      GoRoute(path: '/connection', builder: (_, __) => const DesktopConnectionScreen()),
      ShellRoute(
        navigatorKey: _shellNavigatorKey,
        builder: (context, state, child) => DashboardShell(child: child),
        routes: [
          GoRoute(path: '/dashboard', builder: (_, __) => const DashboardScreen()),
          GoRoute(path: '/chat', builder: (_, __) => const ChatScreen()),
          GoRoute(path: '/history', builder: (_, __) => const TaskHistoryScreen()),
          GoRoute(path: '/schedules', builder: (_, __) => const SchedulesScreen()),
          GoRoute(path: '/files', builder: (_, __) => const ActionsScreen(groupId: 'files')),
          GoRoute(path: '/apps', builder: (_, __) => const AppsScreen()),
          GoRoute(path: '/browser', builder: (_, __) => const ActionsScreen(groupId: 'browser')),
          GoRoute(path: '/email', builder: (_, __) => const ActionsScreen(groupId: 'email')),
          GoRoute(path: '/system', builder: (_, __) => const ActionsScreen(groupId: 'system')),
          GoRoute(path: '/habits', builder: (_, __) => const HabitsScreen()),
          GoRoute(path: '/memory', builder: (_, __) => const MemoryScreen()),
          GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
          GoRoute(path: '/about', builder: (_, __) => const AboutScreen()),
        ],
      ),
    ],
  );
});
