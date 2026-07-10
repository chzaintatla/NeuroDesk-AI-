import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk_mobile/core/network/api_client.dart';

class SystemStats {
  final String cpuUsage;
  final String memoryUsage;

  SystemStats({required this.cpuUsage, required this.memoryUsage});
}

/// Fetches the top habit from /habits/summary for the AI Suggestion card.
final habitSuggestionProvider = FutureProvider<String?>((ref) async {
  try {
    final response = await apiClient.get('/habits/summary');
    if (response.statusCode == 200) {
      final habits = (response.data['top_habits'] as List?)?.cast<Map<String, dynamic>>();
      if (habits != null && habits.isNotEmpty) {
        return habits.first['habit'] as String?;
      }
    }
  } catch (_) {}
  return null;
});

class DashboardViewModel extends Notifier<AsyncValue<SystemStats>> {
  @override
  AsyncValue<SystemStats> build() {
    _fetchStats();
    return const AsyncValue.loading();
  }

  Future<void> _fetchStats() async {
    try {
      final cpuResponse = await apiClient.get('/system/cpu');
      final memResponse = await apiClient.get('/system/memory');

      if (cpuResponse.statusCode == 200 && memResponse.statusCode == 200) {
        state = AsyncValue.data(SystemStats(
          cpuUsage: cpuResponse.data['cpu_usage'] ?? '0%',
          memoryUsage: memResponse.data['memory_usage'] ?? '0GB/0GB',
        ));
      } else {
        state = AsyncValue.error('Failed to load system stats', StackTrace.current);
      }
    } catch (e, stack) {
      state = AsyncValue.error(e.toString(), stack);
    }
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    await _fetchStats();
  }
}

final dashboardViewModelProvider = NotifierProvider<DashboardViewModel, AsyncValue<SystemStats>>(() {
  return DashboardViewModel();
});
