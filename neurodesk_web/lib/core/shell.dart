import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app/theme.dart';
import 'api.dart';
import 'widgets.dart';

class NavItem {
  final String label;
  final IconData icon;
  final String path;
  const NavItem(this.label, this.icon, this.path);
}

class Logo extends StatelessWidget {
  final double size;
  const Logo({super.key, this.size = 30});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.asset('assets/images/app_logo.png', width: size, height: size, errorBuilder: (_, _, _) => Icon(Icons.psychology, size: size, color: C.light))),
        const SizedBox(width: 10),
        const Flexible(child: Text('NeuroDesk Ai', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17))),
      ]);
}

/// Sidebar on wide screens, a drawer on narrow ones. [items] only decide what is shown: the server decides what is allowed.
class AppShell extends ConsumerWidget {
  final String area;
  final List<NavItem> items;
  final Widget child;
  const AppShell({super.key, required this.area, required this.items, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).uri.path;
    final session = ref.watch(sessionProvider);
    final wide = !isNarrow(context);
    final sidebar = _Sidebar(items: items, location: location, area: area, isStaff: session.isStaff);
    return Scaffold(
      drawer: wide ? null : Drawer(backgroundColor: C.surface, child: SafeArea(child: sidebar)),
      body: SafeArea(
        child: Row(children: [
          if (wide) SizedBox(width: 250, child: Material(color: C.surface, shape: const Border(right: BorderSide(color: C.border)), child: sidebar)),
          Expanded(child: Column(children: [
            _Header(area: area, wide: wide),
            Expanded(child: child),
          ])),
        ]),
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  final List<NavItem> items;
  final String location;
  final String area;
  final bool isStaff;
  const _Sidebar({required this.items, required this.location, required this.area, required this.isStaff});

  bool _active(NavItem i) => location == i.path || (i.path.length > 5 && location.startsWith('${i.path}/'));

  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(20, 20, 20, 8), child: Align(alignment: Alignment.centerLeft, child: InkWell(onTap: () => context.go('/'), child: const Logo()))),
        Padding(padding: const EdgeInsets.fromLTRB(22, 4, 20, 12), child: Align(alignment: Alignment.centerLeft, child: Text(area == 'admin' ? 'ADMIN PORTAL' : 'MY ACCOUNT', style: const TextStyle(color: C.subtle, fontSize: 11, letterSpacing: 1.2)))),
        Expanded(child: ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
          for (final i in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: ListTile(
                dense: true, selected: _active(i), selectedTileColor: C.primary.withValues(alpha: 0.2), selectedColor: C.light, iconColor: C.subtle, textColor: C.text,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                leading: Icon(i.icon, size: 20), title: Text(i.label),
                onTap: () {
                  if (Scaffold.of(context).isDrawerOpen) Navigator.pop(context);
                  context.go(i.path);
                },
              ),
            ),
        ])),
        if (isStaff)
          Padding(
            padding: const EdgeInsets.all(12),
            child: OutlinedButton.icon(
                onPressed: () => context.go(area == 'admin' ? '/app' : '/admin'),
                icon: Icon(area == 'admin' ? Icons.person_outline : Icons.admin_panel_settings_outlined),
                label: Text(area == 'admin' ? 'My account' : 'Admin portal')),
          ),
      ]);
}

class _Header extends ConsumerWidget {
  final String area;
  final bool wide;
  const _Header({required this.area, required this.wide});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(sessionProvider);
    return Container(
      height: 64, padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.border))),
      child: Row(children: [
        if (!wide) Builder(builder: (c) => IconButton(tooltip: 'Menu', icon: const Icon(Icons.menu), onPressed: () => Scaffold.of(c).openDrawer())),
        if (!wide) const Logo(size: 24),
        const Spacer(),
        IconButton(tooltip: 'Documentation', icon: const Icon(Icons.menu_book_outlined), onPressed: () => context.go('/documentation')),
        const NotificationMenu(),
        const SizedBox(width: 4),
        PopupMenuButton<String>(
          tooltip: 'Account menu', color: C.fill,
          onSelected: (v) async {
            if (v == 'profile') context.go('/app/profile');
            if (v == 'out') {
              await ref.read(sessionProvider.notifier).signOut();
              if (context.mounted) context.go('/');
            }
          },
          itemBuilder: (c) => [
            PopupMenuItem(enabled: false, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700)), Text(s.email, style: const TextStyle(color: C.subtle, fontSize: 12)), Text(titleCase(s.role), style: const TextStyle(color: C.light, fontSize: 12))])),
            const PopupMenuDivider(),
            const PopupMenuItem(value: 'profile', child: Text('Profile and security')),
            const PopupMenuItem(value: 'out', child: Text('Sign out')),
          ],
          child: Padding(padding: const EdgeInsets.all(4), child: Row(children: [UserAvatar(s.name), if (!isMobile(context)) ...[const SizedBox(width: 8), Text(s.name), const Icon(Icons.expand_more, size: 18)]])),
        ),
      ]),
    );
  }
}

class NotificationMenu extends ConsumerStatefulWidget {
  const NotificationMenu({super.key});
  @override
  ConsumerState<NotificationMenu> createState() => _NotificationMenuState();
}

class _NotificationMenuState extends ConsumerState<NotificationMenu> {
  int unread = 0;

  @override
  void initState() {
    super.initState();
    _count();
  }

  Future<void> _count() async {
    try {
      final list = await ref.read(apiProvider).get('/notifications/') as List;
      if (mounted) setState(() => unread = list.where((n) => n['is_read'] != true).length);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: 'Notifications',
        onPressed: () => context.go('/app/notifications'),
        icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.notifications_outlined)),
      );
}
