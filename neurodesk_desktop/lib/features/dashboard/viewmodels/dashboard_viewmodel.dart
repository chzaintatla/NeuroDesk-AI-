import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/api_client.dart';

class DashboardStats {
  final String cpuUsage;
  final String memoryUsage;
  final double cpuPercent;
  final double memoryPercent;
  final int completedToday;
  final int runningNow;

  DashboardStats({
    required this.cpuUsage,
    required this.memoryUsage,
    required this.cpuPercent,
    required this.memoryPercent,
    required this.completedToday,
    required this.runningNow,
  });

  factory DashboardStats.empty() => DashboardStats(
    cpuUsage: '0%',
    memoryUsage: '0%',
    cpuPercent: 0,
    memoryPercent: 0,
    completedToday: 0,
    runningNow: 0,
  );
}

class DashboardViewModel extends AsyncNotifier<DashboardStats> {
  @override
  Future<DashboardStats> build() => _fetch();

  Future<DashboardStats> _fetch() async {
    try {
      final cpuResp = await apiClient.get('/system/cpu');
      final memResp = await apiClient.get('/system/memory');

      double cpuPct = 0;
      double memPct = 0;
      String cpuLabel = '0%';
      String memLabel = '0%';

      if (cpuResp.statusCode == 200) {
        final d = jsonDecode(cpuResp.body);
        cpuPct = (d['cpu_percent'] as num?)?.toDouble() ?? 0;
        cpuLabel = '${cpuPct.toStringAsFixed(1)}%';
      }
      if (memResp.statusCode == 200) {
        final d = jsonDecode(memResp.body);
        memPct = (d['percent'] as num?)?.toDouble() ?? 0;
        final used = ((d['used'] as num?)?.toDouble() ?? 0) / (1024 * 1024 * 1024);
        final total = ((d['total'] as num?)?.toDouble() ?? 0) / (1024 * 1024 * 1024);
        memLabel = '${used.toStringAsFixed(1)} GB / ${total.toStringAsFixed(1)} GB';
      }

      return DashboardStats(
        cpuUsage: cpuLabel,
        memoryUsage: memLabel,
        cpuPercent: cpuPct / 100,
        memoryPercent: memPct / 100,
        completedToday: 0,
        runningNow: 0,
      );
    } catch (_) {
      return DashboardStats.empty();
    }
  }

  void refresh() => state = const AsyncLoading();
}

final dashboardViewModelProvider = AsyncNotifierProvider<DashboardViewModel, DashboardStats>(
  DashboardViewModel.new,
);
