import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/api_client.dart';
import '../../../core/config/agent_key.dart';

/// One recent task, for the dashboard's list.
class RecentTask {
  final int id;
  final String command;
  final String status;
  final DateTime createdAt;
  RecentTask(this.id, this.command, this.status, this.createdAt);
}

/// This PC right now: its own load (read from the local NeuroDesk agent, so it is this PC and not the
/// server), what NeuroDesk knows is open on it, and the latest tasks.
class DashboardStats {
  final bool agentReachable;
  final double cpuPercent;     // 0..1
  final double memoryPercent;  // 0..1
  final double? diskPercent;   // 0..1, newer agents only
  final String memoryLabel;
  final String? diskLabel;
  final double? uptimeHours;
  final String? activeApp;
  final List<String> openApps;
  final bool locked;
  final List<RecentTask> recent;
  final int completedToday;
  final int failedToday;
  final int runningNow;

  const DashboardStats({
    required this.agentReachable,
    required this.cpuPercent,
    required this.memoryPercent,
    this.diskPercent,
    required this.memoryLabel,
    this.diskLabel,
    this.uptimeHours,
    this.activeApp,
    this.openApps = const [],
    this.locked = false,
    this.recent = const [],
    this.completedToday = 0,
    this.failedToday = 0,
    this.runningNow = 0,
  });
}

const _active = {'pending', 'running', 'queued', 'awaiting_permission', 'waiting_for_device', 'clarification_needed'};

class DashboardViewModel extends AsyncNotifier<DashboardStats> {
  Timer? _timer;

  @override
  Future<DashboardStats> build() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _poll());
    ref.onDispose(() => _timer?.cancel());
    return _fetch();
  }

  Future<void> _poll() async {
    try {
      state = AsyncData(await _fetch());
    } catch (_) {/* keep the last good numbers */}
  }

  Future<DashboardStats> _fetch() async {
    Map<String, dynamic>? local;
    try {
      final r = await http.get(Uri.parse('http://127.0.0.1:8002/status'), headers: AgentKey.headers()).timeout(const Duration(seconds: 3));
      if (r.statusCode == 200) local = jsonDecode(r.body) as Map<String, dynamic>;
    } catch (_) {}

    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('device_id');
    Map<String, dynamic> pcState = {};
    List<RecentTask> recent = [];
    try {
      final results = await Future.wait([
        if (deviceId != null) apiClient.get('/devices/$deviceId/state') else Future.value(http.Response('{}', 200)),
        apiClient.get('/commands/history?limit=50'),
      ]).timeout(const Duration(seconds: 15));
      if (results[0].statusCode == 200) pcState = jsonDecode(results[0].body) as Map<String, dynamic>;
      if (results[1].statusCode == 200) {
        recent = [
          for (final c in jsonDecode(results[1].body) as List)
            RecentTask(c['id'] as int, (c['command'] as String?) ?? '', (c['status'] as String?) ?? '', _utc(c['created_at'] as String?)),
        ];
      }
    } catch (_) {}

    final today = DateTime.now();
    bool isToday(DateTime d) => d.year == today.year && d.month == today.month && d.day == today.day;
    final num? cpu = local?['cpu_percent'] as num?;
    final num? mem = local?['memory_percent'] as num?;
    final num? disk = local?['disk_percent'] as num?;
    final used = local?['memory_used_gb'], total = local?['memory_total_gb'];
    return DashboardStats(
      agentReachable: local != null,
      cpuPercent: (cpu ?? 0) / 100,
      memoryPercent: (mem ?? 0) / 100,
      diskPercent: disk == null ? null : disk / 100,
      memoryLabel: local == null ? '—' : (used != null ? '$used GB / $total GB' : '${mem?.toStringAsFixed(0)}%'),
      diskLabel: disk == null ? null : '${disk.toStringAsFixed(0)}% used · ${local?['disk_free_gb']} GB free',
      uptimeHours: (local?['uptime_hours'] as num?)?.toDouble(),
      activeApp: pcState['active_application'] as String?,
      openApps: ((pcState['open_applications'] as List?) ?? const []).map((e) => e.toString()).toList(),
      locked: pcState['session'] == 'locked',
      recent: recent.take(6).toList(),
      completedToday: recent.where((t) => t.status == 'completed' && isToday(t.createdAt)).length,
      failedToday: recent.where((t) => t.status == 'failed' && isToday(t.createdAt)).length,
      runningNow: recent.where((t) => _active.contains(t.status)).length,
    );
  }

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = AsyncData(await _fetch());
  }
}

/// The server sends UTC times without a zone marker.
DateTime _utc(String? s) {
  if (s == null) return DateTime.now();
  return (DateTime.tryParse(s.endsWith('Z') ? s : '${s}Z') ?? DateTime.now()).toLocal();
}

final dashboardViewModelProvider = AsyncNotifierProvider<DashboardViewModel, DashboardStats>(DashboardViewModel.new);
