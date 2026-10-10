import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/core/i18n.dart';

({IconData icon, Color color}) _look(String kind, String title) {
  if (kind == 'task') {
    return title.toLowerCase().contains('fail') ? (icon: Icons.error_outline, color: Colors.red) : (icon: Icons.check_circle_outline, color: AppTheme.successGreen);
  }
  switch (kind) {
    case 'schedule':
      return title.toLowerCase().contains('missed') ? (icon: Icons.alarm_off, color: Colors.orange) : (icon: Icons.schedule, color: const Color(0xFF7C3AED));
    case 'permission':
      return (icon: Icons.shield_outlined, color: Colors.orange);
    default:
      return (icon: Icons.notifications_none, color: AppTheme.primaryBlue);
  }
}

class NotificationsScreen extends ConsumerWidget {
  const NotificationsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(notificationsViewModelProvider);
    final vm = ref.read(notificationsViewModelProvider.notifier);
    final unread = ref.watch(unreadNotificationsProvider);

    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        backgroundColor: AppTheme.bg,
        title: Text(tr('Notifications'), style: TextStyle(fontWeight: FontWeight.w800, fontSize: 22)),
        actions: [
          AnimatedSwitcher(
            duration: kAnimFast,
            child: unread == 0
                ? const SizedBox.shrink()
                : TextButton.icon(key: const ValueKey('markall'), onPressed: vm.markAllAsRead, icon: const Icon(Icons.done_all, size: 18), label: Text(tr('Mark all read'))),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: vm.refresh,
        child: state.when(
          loading: () => const _Skeleton(),
          error: (e, s) => ListView(children: [
            SizedBox(height: MediaQuery.of(context).size.height * 0.25),
            const Icon(Icons.cloud_off, size: 48, color: AppTheme.textLight),
            const SizedBox(height: 12),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 32), child: Text('$e', textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.textLight))),
            const SizedBox(height: 16),
            Center(child: OutlinedButton(onPressed: vm.refresh, child: Text(tr('Try again')))),
          ]),
          data: (items) {
            if (items.isEmpty) {
              return ListView(children: [
                SizedBox(height: MediaQuery.of(context).size.height * 0.22),
                const Center(child: Floating(child: Icon(Icons.notifications_none, size: 72, color: AppTheme.primaryBlue))),
                const SizedBox(height: 16),
                Center(child: Text(tr('You are all caught up'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                const SizedBox(height: 6),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 40),
                  child: Text(tr('Finished tasks, approvals and schedule results will show up here.'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
                ),
              ]);
            }
            return ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              itemCount: items.length,
              itemBuilder: (context, i) {
                final n = items[i];
                final look = _look(n.kind, n.title);
                return FadeSlideIn.stagger(
                  key: ValueKey(n.id),
                  index: i,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Material(
                      color: n.isRead ? AppTheme.surface : AppTheme.tint,
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: n.isRead ? null : () => vm.markAsRead(n.id),
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.border)),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(color: look.color.withValues(alpha: 0.12), shape: BoxShape.circle),
                                child: Icon(look.icon, color: look.color, size: 22),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      Expanded(child: Text(tr(n.title), style: TextStyle(fontSize: 15, fontWeight: n.isRead ? FontWeight.w600 : FontWeight.w800, color: AppTheme.textDark))),
                                      if (!n.isRead) Container(width: 9, height: 9, decoration: const BoxDecoration(color: AppTheme.primaryBlue, shape: BoxShape.circle)),
                                    ]),
                                    const SizedBox(height: 3),
                                    Text(tr(n.message), maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppTheme.textLight, fontSize: 14, height: 1.35)),
                                    if (n.timeAgo.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Text(tr(n.timeAgo), style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 12)),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// Grey placeholder rows while loading (calmer than a spinner).
class _Skeleton extends StatefulWidget {
  const _Skeleton();

  @override
  State<_Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<_Skeleton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) => ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          for (var i = 0; i < 6; i++)
            Container(
              height: 84,
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(color: Color.lerp(const Color(0xFFEDF1F7), AppTheme.bg, _c.value), borderRadius: BorderRadius.circular(16)),
            ),
        ],
      ),
    );
  }
}
