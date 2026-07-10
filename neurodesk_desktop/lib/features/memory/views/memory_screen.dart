import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../core/responsive_layout.dart';
import '../viewmodels/memory_viewmodel.dart';

class MemoryScreen extends ConsumerWidget {
  const MemoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );
    final habitsState = ref.watch(memoryProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        onRefresh: () => ref.read(memoryProvider.notifier).refresh(),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(responsive.paddingMargin30),
          child: Container(
            padding: const EdgeInsets.all(30),
            decoration: BoxDecoration(
              color: AppTheme.backgroundWhite,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderGrey),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Tabs
                Row(
                  children: [
                    _tabItem('Habits', true),
                    const SizedBox(width: 32),
                    _tabItem('Preferences', false),
                    const SizedBox(width: 32),
                    _tabItem('Notes', false),
                  ],
                ),
                const SizedBox(height: 32),

                habitsState.when(
                  loading: () => const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator())),
                  error: (e, _) => Center(
                    child: Column(
                      children: [
                        const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 48),
                        const SizedBox(height: 12),
                        Text('Failed to load habits: $e', style: const TextStyle(color: AppTheme.errorRed)),
                        const SizedBox(height: 16),
                        ElevatedButton(
                          onPressed: () => ref.read(memoryProvider.notifier).refresh(),
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                  data: (habits) {
                    if (habits.isEmpty) {
                      return Column(
                        children: [
                          const Padding(
                            padding: EdgeInsets.all(40),
                            child: Text('No habits recorded yet.\nStart using the assistant to build your habit profile.', textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
                          ),
                          _addHabitButton(),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        ...habits.asMap().entries.map((e) => Column(
                          children: [
                            if (e.key > 0) const Divider(height: 1, color: AppTheme.borderGrey),
                            _habitRow(e.value),
                          ],
                        )),
                        const SizedBox(height: 32),
                        _addHabitButton(),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabItem(String title, bool isSelected) {
    return Column(
      children: [
        Text(
          title,
          style: TextStyle(
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected ? AppTheme.primaryBlue : AppTheme.textLight,
            fontSize: 16,
          ),
        ),
        const SizedBox(height: 8),
        if (isSelected)
          Container(height: 2, width: 40, color: AppTheme.primaryBlue),
      ],
    );
  }

  Widget _habitRow(HabitRecord habit) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.primaryBlue.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.repeat, color: AppTheme.primaryBlue, size: 20),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(habit.habit, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                const SizedBox(height: 4),
                Text('Used ${habit.frequency}× — last: ${_formatDate(habit.lastUsed)}',
                    style: const TextStyle(color: AppTheme.textLight, fontSize: 12)),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: AppTheme.textLight),
        ],
      ),
    );
  }

  Widget _addHabitButton() {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: () {},
        icon: const Icon(Icons.add, color: AppTheme.primaryBlue, size: 20),
        label: const Text('Add New Habit', style: TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold)),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 16),
          side: const BorderSide(color: AppTheme.borderGrey),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          backgroundColor: AppTheme.secondaryBlue.withOpacity(0.3),
        ),
      ),
    );
  }

  String _formatDate(DateTime dt) {
    return '${dt.day}/${dt.month}/${dt.year}';
  }
}
