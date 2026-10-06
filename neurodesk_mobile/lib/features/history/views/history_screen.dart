import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/history/views/task_detail_screen.dart';

class HistoryScreen extends ConsumerWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyState = ref.watch(historyViewModelProvider);

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
              child: Text(
                'Task History',
                style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 32),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24.0),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      decoration: InputDecoration(
                        hintText: 'Search tasks...',
                        prefixIcon: const Icon(Icons.search, color: AppTheme.textLight),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                        filled: true,
                        fillColor: const Color(0xFFF8FAFC),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: IconButton(
                      icon: const Icon(Icons.filter_list),
                      onPressed: () {},
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => ref.read(historyViewModelProvider.notifier).refresh(),
                child: historyState.when(
                  loading: () => const Center(child: CircularProgressIndicator()),
                  error: (e, s) => Center(child: Text('Error: $e', style: const TextStyle(color: Colors.red))),
                  data: (commands) {
                    if (commands.isEmpty) {
                      return const Center(child: Text('No command history found.'));
                    }

                    // Group commands by relativeDay
                    final Map<String, List<CommandModel>> groupedCommands = {};
                    for (var cmd in commands) {
                      groupedCommands.putIfAbsent(cmd.relativeDay, () => []).add(cmd);
                    }

                    return ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 24.0),
                      itemCount: groupedCommands.keys.length,
                      itemBuilder: (context, index) {
                        final key = groupedCommands.keys.elementAt(index);
                        final items = groupedCommands[key]!;

                        final List<Widget> rows = [];
                        for (int i = 0; i < items.length; i++) {
                          final item = items[i];
                          rows.add(
                            GestureDetector(
                              onTap: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(builder: (_) => TaskDetailScreen(command: item)),
                                );
                              },
                              child: _buildHistoryItemRow(
                                title: item.command,
                                time: item.formattedTime,
                                iconData: item.status == 'completed' ? Icons.check_circle : (item.status == 'failed' || item.status == 'cancelled' || item.status == 'denied') ? Icons.error_outline : Icons.access_time,
                                iconColor: item.status == 'completed' ? AppTheme.successGreen : (item.status == 'failed' || item.status == 'cancelled' || item.status == 'denied') ? Colors.red : Colors.orange,
                                rightIcon: Icons.chevron_right,
                                rightIconColor: AppTheme.textLight,
                              ),
                            ),
                          );
                          if (i < items.length - 1) {
                            rows.add(const Divider(height: 1, color: Color(0xFFE2E8F0)));
                          }
                        }

                        return FadeSlideIn.stagger(
                          index: index,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildSectionHeader(key),
                              _buildHistoryCard(rows),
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

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.0),
      child: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: AppTheme.textDark),
      ),
    );
  }

  Widget _buildHistoryCard(List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        children: children,
      ),
    );
  }

  Widget _buildHistoryItemRow({
    required String title,
    required String time,
    required IconData iconData,
    Color? iconColor,
    Color? iconBgColor,
    required IconData rightIcon,
    required Color rightIconColor,
  }) {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Row(
        children: [
          if (iconBgColor != null)
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: iconBgColor,
                borderRadius: BorderRadius.circular(8),
              ),
              child: AnimatedSwitcher(duration: kAnimMedium, transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c), child: Icon(iconData, key: ValueKey(iconData), color: iconColor ?? Colors.white, size: 20)),
            )
          else
            AnimatedSwitcher(duration: kAnimMedium, transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c), child: Icon(iconData, key: ValueKey(iconData), color: iconColor, size: 32)),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              title, 
              style: const TextStyle(fontSize: 16, color: AppTheme.textDark, fontWeight: FontWeight.w600),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(time, style: const TextStyle(color: AppTheme.textLight, fontSize: 14)),
          const SizedBox(width: 16),
          Icon(rightIcon, color: rightIconColor, size: 20),
        ],
      ),
    );
  }
}
