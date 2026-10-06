import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../viewmodels/task_history_viewmodel.dart';

class TaskHistoryScreen extends ConsumerWidget {
  const TaskHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );
    final historyState = ref.watch(taskHistoryProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        onRefresh: () => ref.read(taskHistoryProvider.notifier).refresh(),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(responsive.paddingMargin30),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppTheme.backgroundWhite,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.borderGrey),
                      ),
                      child: const TextField(
                        decoration: InputDecoration(
                          hintText: 'Search tasks...',
                          prefixIcon: Icon(Icons.search, color: AppTheme.textLight),
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  IconButton(
                    icon: const Icon(Icons.refresh, color: AppTheme.primaryBlue),
                    tooltip: 'Refresh',
                    onPressed: () => ref.read(taskHistoryProvider.notifier).refresh(),
                  ),
                ],
              ),
              const SizedBox(height: 30),
              historyState.when(
                loading: () => const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator())),
                error: (e, _) => Center(
                  child: Column(
                    children: [
                      const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 48),
                      const SizedBox(height: 12),
                      Text('Failed to load history: $e', style: const TextStyle(color: AppTheme.errorRed)),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: () => ref.read(taskHistoryProvider.notifier).refresh(),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
                data: (commands) {
                  if (commands.isEmpty) {
                    return const Center(
                      child: Padding(
                        padding: EdgeInsets.all(40),
                        child: Text('No command history yet.', style: TextStyle(color: AppTheme.textLight)),
                      ),
                    );
                  }

                  // Group by relative day
                  final Map<String, List<CommandRecord>> grouped = {};
                  for (final cmd in commands) {
                    grouped.putIfAbsent(cmd.relativeDay, () => []).add(cmd);
                  }

                  return Column(
                    children: grouped.entries.map((entry) => Container(
                      margin: const EdgeInsets.only(bottom: 24),
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: AppTheme.backgroundWhite,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppTheme.borderGrey),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(entry.key, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: AppTheme.textDark)),
                          const SizedBox(height: 16),
                          ...entry.value.asMap().entries.map((e) => Column(
                            children: [
                              if (e.key > 0) const Divider(height: 30, color: AppTheme.borderGrey),
                              _taskRow(e.value),
                            ],
                          )),
                        ],
                      ),
                    )).toList(),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _taskRow(CommandRecord cmd) {
    final isCompleted = cmd.status == 'completed';
    final isFailed = cmd.status == 'failed';
    final isRunning = cmd.status == 'running' || cmd.status == 'pending';
    final statusColor = isFailed ? AppTheme.errorRed : isCompleted ? AppTheme.successGreen : AppTheme.primaryBlue;
    final icon = isFailed ? Icons.error_outline : isCompleted ? Icons.check_circle_outline : isRunning ? Icons.sync : Icons.help_outline;

    return Row(
      children: [
        AnimatedStatusIcon(kind: statusKindOf(cmd.status), size: 24),
        const SizedBox(width: 16),
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  cmd.command,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(cmd.formattedTime, style: const TextStyle(color: AppTheme.textLight, fontSize: 12)),
            ],
          ),
        ),
        const SizedBox(width: 24),
        Container(
          width: 80,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: statusColor.withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            cmd.status[0].toUpperCase() + cmd.status.substring(1),
            style: TextStyle(color: statusColor, fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}
