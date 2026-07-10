import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk_mobile/core/theme.dart';
import 'package:neurodesk_mobile/features/profile/viewmodels/memory_viewmodel.dart';

class NeuroMemoryScreen extends ConsumerWidget {
  const NeuroMemoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memoryState = ref.watch(memoryViewModelProvider);

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          'Neuro Memory',
          style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 24),
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
        elevation: 0,
        backgroundColor: Colors.white,
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.read(memoryViewModelProvider.notifier).refresh(),
        child: memoryState.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, s) => Center(child: Text('Error: \$e', style: const TextStyle(color: Colors.red))),
          data: (memories) {
            if (memories.isEmpty) {
              return const Center(child: Text('No memory stored yet.'));
            }

            return ListView.builder(
              padding: const EdgeInsets.all(24.0),
              itemCount: memories.length,
              itemBuilder: (context, index) {
                final mem = memories[index];
                return Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withOpacity(0.02), blurRadius: 10, offset: const Offset(0, 4)),
                    ],
                  ),
                  child: _buildMemoryItem(mem.tags.isNotEmpty ? mem.tags.join(', ') : 'Memory', mem.content, Icons.memory, AppTheme.primaryBlue),
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildMemoryItem(String title, String content, IconData icon, Color iconColor) {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Row(
        children: [
          Icon(icon, color: iconColor, size: 32),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 16, color: AppTheme.textDark, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(content, style: const TextStyle(color: AppTheme.textLight, fontSize: 14)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
