import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/files/file_manager_screen.dart';
import '../../features/browser/browser_screen.dart';
import '../../features/browser/form_screen.dart';
import '../../features/terminal/terminal_screen.dart';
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

final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/splash',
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
          GoRoute(path: '/chat', builder: (_, _) => const ChatScreen()),
          GoRoute(path: '/history', builder: (_, _) => const TaskHistoryScreen()),
          GoRoute(path: '/schedules', builder: (_, _) => const SchedulesScreen()),
          GoRoute(path: '/files', builder: (_, _) => const FileManagerScreen()),
          GoRoute(path: '/apps', builder: (_, _) => const AppsScreen()),
          GoRoute(path: '/browser', builder: (_, _) => const BrowserScreen()),
          GoRoute(path: '/forms', builder: (_, _) => const FormScreen()),
          GoRoute(path: '/terminal', builder: (_, _) => const TerminalScreen()),
          GoRoute(path: '/email', builder: (_, _) => const ActionsScreen(groupId: 'email')),
          GoRoute(path: '/system', builder: (_, _) => const ActionsScreen(groupId: 'system')),
          GoRoute(path: '/habits', builder: (_, _) => const HabitsScreen()),
          GoRoute(path: '/memory', builder: (_, _) => const MemoryScreen()),
          GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
          GoRoute(path: '/about', builder: (_, _) => const AboutScreen()),
        ],
      ),
    ],
  );
});
