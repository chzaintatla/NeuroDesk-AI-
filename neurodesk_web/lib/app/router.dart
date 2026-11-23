import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/api.dart';
import '../core/shell.dart';
import '../features/admin/admin.dart';
import '../features/auth/auth.dart';
import '../features/docs/docs.dart';
import '../features/public/public.dart';
import '../features/support/support.dart';
import '../features/user/user_pages.dart';

const userNav = [
  NavItem('Dashboard', Icons.dashboard_outlined, '/app'),
  NavItem('Subscription', Icons.workspace_premium_outlined, '/app/subscription'),
  NavItem('Billing', Icons.receipt_long_outlined, '/app/billing'),
  NavItem('Devices', Icons.desktop_windows_outlined, '/app/devices'),
  NavItem('Support', Icons.support_agent, '/app/support'),
  NavItem('Notifications', Icons.notifications_outlined, '/app/notifications'),
  NavItem('Profile', Icons.person_outline, '/app/profile'),
  NavItem('Documentation', Icons.menu_book_outlined, '/documentation'),
];

const adminNav = [
  NavItem('Dashboard', Icons.dashboard_outlined, '/admin'),
  NavItem('Users', Icons.people_outline, '/admin/users'),
  NavItem('Plans', Icons.sell_outlined, '/admin/plans'),
  NavItem('Subscriptions', Icons.workspace_premium_outlined, '/admin/subscriptions'),
  NavItem('Payments', Icons.payments_outlined, '/admin/payments'),
  NavItem('Tickets', Icons.confirmation_number_outlined, '/admin/tickets'),
  NavItem('Feedback', Icons.star_outline, '/admin/feedback'),
  NavItem('Documentation', Icons.menu_book_outlined, '/admin/docs'),
  NavItem('Announcements', Icons.campaign_outlined, '/admin/announcements'),
  NavItem('System', Icons.monitor_heart_outlined, '/admin/system'),
  NavItem('Audit log', Icons.fact_check_outlined, '/admin/audit'),
];
const supportNav = [NavItem('Tickets', Icons.confirmation_number_outlined, '/admin/tickets')];

const _docAliases = {
  'getting-started': 'what-is-neurodesk',
  'installation': 'install-agent',
  'commands': 'command-examples',
  'security': 'security-and-privacy',
};

class _Refresh extends ChangeNotifier {
  _Refresh(Ref ref) {
    ref.listen(sessionProvider, (_, _) => notifyListeners());
  }
}

/// The redirects below only decide what the browser shows. The server checks the role again on every API call, so
/// typing an /admin address as an ordinary user gets a screen that cannot load any data.
final routerProvider = Provider<GoRouter>((ref) {
  final refresh = _Refresh(ref);
  return GoRouter(
    refreshListenable: refresh,
    redirect: (context, state) {
      final s = ref.read(sessionProvider);
      final path = state.uri.path;
      final protected = path.startsWith('/app') || path.startsWith('/admin');
      if (path == '/splash') return s.loading ? null : (state.uri.queryParameters['next'] ?? '/');
      if (protected && s.loading) return '/splash?next=${Uri.encodeComponent(state.uri.toString())}';
      if (protected && !s.signedIn) return '/login?next=${Uri.encodeComponent(state.uri.toString())}';
      if ((path == '/login' || path == '/register') && s.signedIn) return s.isStaff ? '/admin' : '/app';
      if (path.startsWith('/admin')) {
        if (!s.isStaff) return '/app';
        if (!s.isAdmin && !path.startsWith('/admin/tickets')) return '/admin/tickets';
      }
      final alias = path.startsWith('/documentation/') ? _docAliases[path.substring(15)] : null;
      if (alias != null) return '/documentation/$alias';
      return null;
    },
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const SplashPage()),
      ShellRoute(
        builder: (c, s, child) => PublicLayout(child: child),
        routes: [
          GoRoute(path: '/', builder: (_, _) => const LandingPage()),
          GoRoute(path: '/features', builder: (_, _) => const FeaturesPage()),
          GoRoute(path: '/pricing', builder: (_, _) => const PricingPage()),
          GoRoute(path: '/documentation', builder: (_, _) => const DocsPage()),
          GoRoute(path: '/documentation/:slug', builder: (_, s) => DocsPage(key: ValueKey(s.pathParameters['slug']), slug: s.pathParameters['slug'])),
          GoRoute(path: '/faq', builder: (_, _) => const FaqPage()),
          GoRoute(path: '/contact', builder: (_, _) => const ContactPage()),
          GoRoute(path: '/login', builder: (_, s) => LoginPage(next: s.uri.queryParameters['next'])),
          GoRoute(path: '/register', builder: (_, _) => const RegisterPage()),
          GoRoute(path: '/forgot-password', builder: (_, _) => const ForgotPasswordPage()),
          GoRoute(path: '/privacy', builder: (_, _) => const LegalPage('privacy')),
          GoRoute(path: '/terms', builder: (_, _) => const LegalPage('terms')),
        ],
      ),
      ShellRoute(
        builder: (c, s, child) => AppShell(area: 'user', items: userNav, child: child),
        routes: [
          GoRoute(path: '/app', builder: (_, _) => const DashboardPage()),
          GoRoute(path: '/app/subscription', builder: (_, s) => SubscriptionPage(planId: int.tryParse(s.uri.queryParameters['plan'] ?? ''), cycle: s.uri.queryParameters['cycle'])),
          GoRoute(path: '/app/billing', builder: (_, _) => const BillingPage()),
          GoRoute(path: '/app/devices', builder: (_, _) => const DevicesPage()),
          GoRoute(path: '/app/support', builder: (_, _) => const SupportListPage()),
          GoRoute(path: '/app/support/new', builder: (_, _) => const NewTicketPage()),
          GoRoute(path: '/app/support/:id', builder: (_, s) => TicketPage(key: ValueKey(s.pathParameters['id']), id: int.parse(s.pathParameters['id']!))),
          GoRoute(path: '/app/notifications', builder: (_, _) => const NotificationsPage()),
          GoRoute(path: '/app/profile', builder: (_, _) => const ProfilePage()),
        ],
      ),
      ShellRoute(
        builder: (c, s, child) => Consumer(builder: (c, ref, _) => AppShell(area: 'admin', items: ref.watch(sessionProvider).isAdmin ? adminNav : supportNav, child: child)),
        routes: [
          GoRoute(path: '/admin', builder: (_, _) => const AdminDashboardPage()),
          GoRoute(path: '/admin/users', builder: (_, _) => const AdminUsersPage()),
          GoRoute(path: '/admin/plans', builder: (_, _) => const AdminPlansPage()),
          GoRoute(path: '/admin/subscriptions', builder: (_, _) => const AdminSubscriptionsPage()),
          GoRoute(path: '/admin/payments', builder: (_, _) => const AdminPaymentsPage()),
          GoRoute(path: '/admin/tickets', builder: (_, _) => const AdminTicketsPage()),
          GoRoute(path: '/admin/tickets/:id', builder: (_, s) => TicketPage(key: ValueKey(s.pathParameters['id']), id: int.parse(s.pathParameters['id']!), staff: true)),
          GoRoute(path: '/admin/feedback', builder: (_, _) => const AdminFeedbackPage()),
          GoRoute(path: '/admin/docs', builder: (_, _) => const AdminDocsPage()),
          GoRoute(path: '/admin/announcements', builder: (_, _) => const AdminAnnouncementsPage()),
          GoRoute(path: '/admin/system', builder: (_, _) => const AdminSystemPage()),
          GoRoute(path: '/admin/audit', builder: (_, _) => const AdminAuditPage()),
        ],
      ),
    ],
    errorBuilder: (c, s) => Scaffold(body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [const Text('Page not found'), TextButton(onPressed: () => c.go('/'), child: const Text('Go home'))]))),
  );
});
