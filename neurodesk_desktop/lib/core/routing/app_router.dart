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
import '../../features/email/views/email_workspace_screen.dart';
import '../../features/dashboard/views/dashboard_screen.dart';
import '../../features/history/views/task_history_screen.dart';
import '../../features/about/views/about_screen.dart';
import '../../features/settings/views/settings_screen.dart';
import '../../features/memory/views/memory_screen.dart';
import '../../features/tools/views/habits_screen.dart';

final GlobalKey<NavigatorState> _rootNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<NavigatorState> _shellNavigatorKey = GlobalKey<NavigatorState>();

final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/splash',
    // Most tasks are run from the phone and the PC app monitors them; email (inbox, composer, summaries) is also available here. Other old task links land on the dashboard.
    redirect: (context, state) {
      const gone = ['/chat', '/schedules', '/files', '/apps', '/browser', '/forms', '/terminal', '/system'];
      final p = state.uri.path;
      return gone.any((g) => p == g || p.startsWith('$g/')) ? '/dashboard' : null;
    },
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const SplashScreen()),
      GoRoute(path: '/onboarding', builder: (_, _) => const OnboardingScreen()),
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      GoRoute(path: '/signup', builder: (_, _) => const SignupScreen()),
      GoRoute(
        path: '/verify-otp',
        builder: (context, state) => OtpVerificationScreen(email: state.extra as String? ?? ''),
      ),
      GoRoute(path: '/forgot-password', builder: (_, _) => const ForgotPasswordScreen()),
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
      GoRoute(path: '/connection', builder: (_, _) => const DesktopConnectionScreen()),
      ShellRoute(
        navigatorKey: _shellNavigatorKey,
        builder: (context, state, child) => DashboardShell(child: child),
        routes: [
          GoRoute(path: '/dashboard', builder: (_, _) => const DashboardScreen()),
          GoRoute(path: '/history', builder: (_, _) => const TaskHistoryScreen()),
          GoRoute(path: '/email', builder: (_, _) => const EmailWorkspaceScreen()),
          GoRoute(path: '/habits', builder: (_, _) => const HabitsScreen()),
          GoRoute(path: '/memory', builder: (_, _) => const MemoryScreen()),
          GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
          GoRoute(path: '/about', builder: (_, _) => const AboutScreen()),
        ],
      ),
    ],
  );
});
