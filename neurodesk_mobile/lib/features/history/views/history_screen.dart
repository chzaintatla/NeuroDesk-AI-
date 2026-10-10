import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/tasks/task_screens.dart';
import 'package:neurodesk/core/i18n.dart';

enum HistoryFilter { all, completed, failed }

bool _isFinished(String s) => const {'completed', 'failed', 'cancelled', 'denied'}.contains(s);

extension HistoryFilterX on HistoryFilter {
  bool matches(String status) {
    switch (this) {
      case HistoryFilter.all:
        return true;
      case HistoryFilter.completed:
        return status == 'completed';
      case HistoryFilter.failed:
        return const {'failed', 'cancelled', 'denied'}.contains(status);
    }
  }
}

({IconData icon, Color color, String label}) statusLook(String status) {
  switch (status) {
    case 'completed':
      return (icon: Icons.check_circle, color: AppTheme.successGreen, label: tr('Completed'));
    case 'failed':
      return (icon: Icons.error_outline, color: Colors.red, label: tr('Failed'));
    case 'cancelled':
      return (icon: Icons.cancel_outlined, color: Colors.red, label: tr('Cancelled'));
    case 'denied':
      return (icon: Icons.block, color: Colors.red, label: tr('Denied'));
    case 'awaiting_permission':
      return (icon: Icons.shield_outlined, color: Colors.orange, label: tr('Waiting for approval'));
    case 'running':
      return (icon: Icons.autorenew, color: AppTheme.primaryBlue, label: tr('Running'));
    default:
      return (icon: Icons.access_time, color: Colors.orange, label: tr('Pending'));
  }
}

String agoOf(String createdAt) {
  final d = DateTime.tryParse(createdAt.endsWith('Z') ? createdAt : '${createdAt}Z')?.toLocal();
  if (d == null) return '';
  final diff = DateTime.now().difference(d);
  if (lang == 'ur') return ago(diff);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24) return '${diff.inHours} hour${diff.inHours == 1 ? '' : 's'} ago';
  if (diff.inDays < 30) return '${diff.inDays} day${diff.inDays == 1 ? '' : 's'} ago';
  return '${(diff.inDays / 30).floor()} month${diff.inDays >= 60 ? 's' : ''} ago';
}

/// Finished tasks open their result; ones still going open the live progress screen.
void openTask(BuildContext context, CommandModel c) {
  final route = _isFinished(c.status)
      ? MaterialPageRoute(builder: (_) => TaskResultScreen(commandId: c.id, command: c.command))
      : MaterialPageRoute(builder: (_) => ExecutionScreen(commandId: c.id, command: c.command));
  Navigator.of(context).push(route);
}

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  String _query = '';
  bool _searching = false;
  HistoryFilter _filter = HistoryFilter.all;

  @override
  Widget build(BuildContext context) {
    final historyState = ref.watch(historyViewModelProvider);
    final dark = isDark(context);

    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 16, 18, 14),
                child: Row(
                  children: [
                    Expanded(child: Text(tr('Task History'), style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                    Container(
                      decoration: BoxDecoration(color: dark ? const Color(0xFF1B1945) : const Color(0xFFEFEBFF), borderRadius: BorderRadius.circular(14)),
                      child: IconButton(
                        tooltip: _searching ? 'Close search' : 'Search',
                        icon: AnimatedSwitcher(duration: kAnimFast, child: Icon(_searching ? Icons.close : Icons.search, key: ValueKey(_searching), color: accentOf(context))),
                        onPressed: () => setState(() {
                          _searching = !_searching;
                          if (!_searching) _query = '';
                        }),
                      ),
                    ),
                  ],
                ),
              ),
              AnimatedSize(
                duration: kAnimFast,
                child: _searching
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                        child: TextField(
                          autofocus: true,
                          onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                          style: TextStyle(color: AppTheme.textDark),
                          decoration: InputDecoration(hintText: tr('Search tasks...'), prefixIcon: const Icon(Icons.search), fillColor: AppTheme.fill, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none), enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: FilterPills<HistoryFilter>(
                  options: const [(HistoryFilter.all, 'All'), (HistoryFilter.completed, 'Completed'), (HistoryFilter.failed, 'Failed')],
                  selected: _filter,
                  onChanged: (f) => setState(() => _filter = f),
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () => ref.read(historyViewModelProvider.notifier).refresh(),
                  child: historyState.when(
                    loading: () => ListView(padding: const EdgeInsets.symmetric(horizontal: 22), children: [for (var i = 0; i < 6; i++) const _SkeletonRow()]),
                    error: (e, s) => ListView(children: [
                      const SizedBox(height: 80),
                      Icon(Icons.cloud_off, size: 48, color: AppTheme.textLight),
                      const SizedBox(height: 12),
                      Center(child: Text(tr('Could not load your history'), style: TextStyle(color: AppTheme.textLight))),
                      const SizedBox(height: 12),
                      Center(child: OutlinedButton(onPressed: () => ref.read(historyViewModelProvider.notifier).refresh(), child: Text(tr('Try again')))),
                    ]),
                    data: (all) {
                      final items = all.where((c) => _filter.matches(c.status) && (_query.isEmpty || c.command.toLowerCase().contains(_query))).toList();
                      if (items.isEmpty) {
                        return ListView(children: [
                          const SizedBox(height: 80),
                          Icon(all.isEmpty ? Icons.history : Icons.search_off, size: 56, color: AppTheme.textLight),
                          const SizedBox(height: 12),
                          Center(child: Text(tr(all.isEmpty ? 'No tasks yet. Send one from the Chat tab.' : 'Nothing matches.'), style: TextStyle(color: AppTheme.textLight))),
                        ]);
                      }
                      return ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(22, 4, 22, 24),
                        itemCount: items.length,
                        separatorBuilder: (_, _) => Divider(height: 1, color: AppTheme.border.withValues(alpha: 0.6)),
                        itemBuilder: (context, i) => FadeSlideIn.stagger(key: ValueKey(items[i].id), index: i, offset: const Offset(0, 14), child: _HistoryRow(item: items[i])),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HistoryRow extends ConsumerWidget {
  final CommandModel item;
  const _HistoryRow({required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = statusLook(item.status);
    final icon = iconForTask(item.command);
    final failed = const {'failed', 'cancelled', 'denied'}.contains(item.status);
    return InkWell(
      onTap: () => openTask(context, item),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            GradientIcon(icon: icon.icon, colors: icon.colors, size: 48),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr(item.command), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16.5, height: 1.25, color: AppTheme.textDark, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text('${look.label} • ${agoOf(item.createdAt)}', style: TextStyle(fontSize: 13.5, color: failed ? Colors.red : (look.color == AppTheme.successGreen ? AppTheme.textLight : look.color), fontWeight: failed ? FontWeight.w600 : FontWeight.w400)),
                ],
              ),
            ),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert, color: AppTheme.textLight),
              onSelected: (v) async {
                if (v == 'details') openTask(context, item);
                if (v == 'again') runTaskAgain(context, item.command);
                if (v == 'delete') {
                  final ok = await ref.read(historyViewModelProvider.notifier).delete(item.id);
                  if (context.mounted) showStatusSnackBar(context, ok ? 'Removed from history.' : 'Could not remove it.', kind: ok ? StatusKind.success : StatusKind.failed);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'details', child: Text(tr('View details'))),
                PopupMenuItem(value: 'again', child: Text(tr('Run again'))),
                PopupMenuItem(value: 'delete', child: Text(tr('Delete'), style: TextStyle(color: Colors.red))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SkeletonRow extends StatelessWidget {
  const _SkeletonRow();

  @override
  Widget build(BuildContext context) => Container(
        height: 68,
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(16)),
      );
}
