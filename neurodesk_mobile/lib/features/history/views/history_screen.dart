import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/history/views/task_detail_screen.dart';

enum HistoryFilter { all, completed, failed, pending }

extension HistoryFilterX on HistoryFilter {
  String get label => const {
        HistoryFilter.all: 'All tasks',
        HistoryFilter.completed: 'Completed',
        HistoryFilter.failed: 'Failed or denied',
        HistoryFilter.pending: 'Pending or running',
      }[this]!;

  bool matches(String status) {
    switch (this) {
      case HistoryFilter.all:
        return true;
      case HistoryFilter.completed:
        return status == 'completed';
      case HistoryFilter.failed:
        return const {'failed', 'cancelled', 'denied'}.contains(status);
      case HistoryFilter.pending:
        return !const {'completed', 'failed', 'cancelled', 'denied'}.contains(status);
    }
  }
}

({IconData icon, Color color, String label}) statusLook(String status) {
  switch (status) {
    case 'completed':
      return (icon: Icons.check_circle, color: AppTheme.successGreen, label: 'Completed');
    case 'failed':
      return (icon: Icons.error_outline, color: Colors.red, label: 'Failed');
    case 'cancelled':
      return (icon: Icons.cancel_outlined, color: Colors.red, label: 'Cancelled');
    case 'denied':
      return (icon: Icons.block, color: Colors.red, label: 'Denied');
    case 'awaiting_permission':
      return (icon: Icons.shield_outlined, color: Colors.orange, label: 'Waiting for approval');
    case 'running':
      return (icon: Icons.autorenew, color: AppTheme.primaryBlue, label: 'Running');
    default:
      return (icon: Icons.access_time, color: Colors.orange, label: 'Pending');
  }
}

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  String _query = '';
  HistoryFilter _filter = HistoryFilter.all;

  Future<void> _pickFilter() async {
    final picked = await showModalBottomSheet<HistoryFilter>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: const Color(0xFFE2E8F0), borderRadius: BorderRadius.circular(3)))),
            const SizedBox(height: 16),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('Show', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
            for (final f in HistoryFilter.values)
              ListTile(
                title: Text(f.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                trailing: f == _filter ? const Icon(Icons.check, color: AppTheme.primaryBlue) : null,
                onTap: () => Navigator.pop(ctx, f),
              ),
          ]),
        ),
      ),
    );
    if (picked != null) setState(() => _filter = picked);
  }

  @override
  Widget build(BuildContext context) {
    final historyState = ref.watch(historyViewModelProvider);

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
              child: Text('Task History', style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 32)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24.0),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                      decoration: InputDecoration(
                        hintText: 'Search tasks...',
                        prefixIcon: const Icon(Icons.search, color: AppTheme.textLight),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                        filled: true,
                        fillColor: const Color(0xFFF1F5F9),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Badge(
                    isLabelVisible: _filter != HistoryFilter.all,
                    smallSize: 10,
                    child: Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(color: const Color(0xFFF1F5F9), borderRadius: BorderRadius.circular(16)),
                      child: IconButton(tooltip: 'Filter', icon: const Icon(Icons.filter_list), onPressed: _pickFilter),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => ref.read(historyViewModelProvider.notifier).refresh(),
                child: historyState.when(
                  loading: () => ListView(padding: const EdgeInsets.symmetric(horizontal: 24), children: [for (var i = 0; i < 5; i++) const _SkeletonRow()]),
                  error: (e, s) => ListView(children: [
                    const SizedBox(height: 80),
                    const Icon(Icons.cloud_off, size: 48, color: AppTheme.textLight),
                    const SizedBox(height: 12),
                    const Center(child: Text('Could not load your history', style: TextStyle(color: AppTheme.textLight))),
                    const SizedBox(height: 12),
                    Center(child: OutlinedButton(onPressed: () => ref.read(historyViewModelProvider.notifier).refresh(), child: const Text('Try again'))),
                  ]),
                  data: (all) {
                    final commands = all.where((c) => _filter.matches(c.status) && (_query.isEmpty || c.command.toLowerCase().contains(_query))).toList();
                    if (commands.isEmpty) {
                      return ListView(children: [
                        const SizedBox(height: 80),
                        Icon(all.isEmpty ? Icons.history : Icons.search_off, size: 56, color: AppTheme.textLight),
                        const SizedBox(height: 12),
                        Center(child: Text(all.isEmpty ? 'No tasks yet. Send one from the Chat tab.' : 'Nothing matches your search.', style: const TextStyle(color: AppTheme.textLight))),
                      ]);
                    }

                    final Map<String, List<CommandModel>> grouped = {};
                    for (var cmd in commands) {
                      grouped.putIfAbsent(cmd.relativeDay, () => []).add(cmd);
                    }

                    return ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(horizontal: 24.0),
                      itemCount: grouped.keys.length,
                      itemBuilder: (context, index) {
                        final key = grouped.keys.elementAt(index);
                        final items = grouped[key]!;
                        return FadeSlideIn.stagger(
                          index: index,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12.0),
                                child: Text(key, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: AppTheme.textDark)),
                              ),
                              Container(
                                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0xFFE2E8F0))),
                                clipBehavior: Clip.antiAlias,
                                child: Column(children: [
                                  for (var i = 0; i < items.length; i++) ...[
                                    _HistoryRow(item: items[i]),
                                    if (i < items.length - 1) const Divider(height: 1, color: Color(0xFFE2E8F0)),
                                  ],
                                ]),
                              ),
                              const SizedBox(height: 24),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One task. A long command wraps over up to three lines instead of being cut to one.
class _HistoryRow extends StatelessWidget {
  final CommandModel item;
  const _HistoryRow({required this.item});

  @override
  Widget build(BuildContext context) {
    final look = statusLook(item.status);
    return InkWell(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(command: item))),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedSwitcher(
              duration: kAnimMedium,
              transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
              child: Icon(look.icon, key: ValueKey(look.icon), color: look.color, size: 28),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.command, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, height: 1.3, color: AppTheme.textDark, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text('${look.label}  ·  ${item.formattedTime}', style: TextStyle(color: look.color == AppTheme.successGreen ? AppTheme.textLight : look.color, fontSize: 12.5)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Padding(padding: EdgeInsets.only(top: 2), child: Icon(Icons.chevron_right, color: AppTheme.textLight, size: 20)),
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
        height: 72,
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(color: const Color(0xFFF1F5F9), borderRadius: BorderRadius.circular(16)),
      );
}
