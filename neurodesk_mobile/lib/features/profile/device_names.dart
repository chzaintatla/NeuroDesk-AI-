import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Names the user gave their PCs on this phone ("Office laptop"); the PC's own name is shown otherwise.
class DeviceNamesController extends Notifier<Map<int, String>> {
  static const _key = 'device_nicknames';

  @override
  Map<int, String> build() {
    _load();
    return const {};
  }

  Future<void> _load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw == null) return;
      state = {for (final e in (jsonDecode(raw) as Map).entries) int.parse('${e.key}'): '${e.value}'};
    } catch (_) {}
  }

  Future<void> rename(int id, String name) async {
    final next = {...state};
    name.trim().isEmpty ? next.remove(id) : next[id] = name.trim();
    state = next;
    try {
      await (await SharedPreferences.getInstance()).setString(_key, jsonEncode({for (final e in next.entries) '${e.key}': e.value}));
    } catch (_) {}
  }
}

final deviceNamesProvider = NotifierProvider<DeviceNamesController, Map<int, String>>(DeviceNamesController.new);

String deviceDisplayName(DeviceModel d, Map<int, String> names) => names[d.id] ?? d.deviceName;

/// What the PC reported about itself (Windows version, cores, memory, disk); null when it has not yet.
final deviceInventoryProvider = FutureProvider.autoDispose.family<Map<String, dynamic>?, int>((ref, id) async {
  try {
    final r = await apiClient.get('/devices/$id/inventory');
    return r.data is Map ? Map<String, dynamic>.from(r.data as Map) : null;
  } catch (_) {
    return null;
  }
});

/// "Windows 11 Pro" from the inventory, else the OS the PC registered with.
String osLabel(Map<String, dynamic>? inv, String fallback) {
  final name = '${inv?['os_name'] ?? ''}'.trim();
  final version = '${inv?['os_version'] ?? ''}'.trim();
  if (name.isEmpty) return fallback;
  return version.isEmpty || name.contains(version) ? name : '$name $version';
}

/// "8 cores · 16 GB RAM · 512 GB disk" (only the parts the PC reported).
List<String> inventoryStats(Map<String, dynamic>? inv) {
  if (inv == null) return const [];
  String gb(Object? v) {
    final s = '${v ?? ''}'.trim();
    return s.isEmpty || s == 'null' ? '' : (s.toUpperCase().contains('GB') ? s : '$s GB');
  }

  return [
    if (inv['cpu_count'] != null) '${inv['cpu_count']} cores',
    if (gb(inv['memory_total_gb']).isNotEmpty) '${gb(inv['memory_total_gb'])} RAM',
    if (gb(inv['disk_total_gb']).isNotEmpty) '${gb(inv['disk_total_gb'])} disk',
  ];
}
