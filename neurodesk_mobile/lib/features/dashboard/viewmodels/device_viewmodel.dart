import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DeviceModel {
  final int id;
  final String deviceName;
  final String os;
  final String status;
  final String lastSeen;

  DeviceModel({
    required this.id,
    required this.deviceName,
    required this.os,
    required this.status,
    required this.lastSeen,
  });

  factory DeviceModel.fromJson(Map<String, dynamic> json) {
    return DeviceModel(
      id: json['id'],
      deviceName: json['device_name'],
      os: json['os'],
      status: json['status'],
      lastSeen: json['last_seen'] ?? '',
    );
  }
}

class DeviceViewModel extends Notifier<AsyncValue<List<DeviceModel>>> {
  @override
  AsyncValue<List<DeviceModel>> build() {
    _fetchDevices();
    return const AsyncValue.loading();
  }

  Future<void> _fetchDevices() async {
    try {
      final response = await apiClient.get('/devices/');
      if (response.statusCode == 200) {
        final List<dynamic> data = response.data;
        // removed (revoked) PCs are gone for good: they can only come back by pairing again
        final devices = data.map((json) => DeviceModel.fromJson(json)).where((d) => d.status != 'revoked').toList();
        state = AsyncValue.data(devices);
        // Auto-pair with first Windows desktop device found
        // (unless the PC chosen in My Devices is still paired: that choice is kept)
        if (devices.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          final chosen = prefs.getInt('paired_device_id');
          if (!devices.any((d) => d.id == chosen)) {
            final desktop = devices.where((d) => d.os == 'Windows').toList();
            final target = desktop.isNotEmpty ? desktop.first : devices.first;
            await prefs.setInt('paired_device_id', target.id);
          }
        }
      } else {
        state = AsyncValue.error('Failed to load devices', StackTrace.current);
      }
    } catch (e, stack) {
      state = AsyncValue.error(e.toString(), stack);
    }
  }

  /// Removes (unpairs) a PC: its credential stops working, it is disconnected and its queued tasks are
  /// cancelled on the server. Returns null on success, else a message to show.
  Future<String?> removeDevice(int id) async {
    try {
      await apiClient.post('/devices/$id/revoke');
    } on DioException catch (e) {
      final data = e.response?.data;
      return (data is Map ? data['detail']?.toString() : null) ?? 'Could not remove this PC. Check your internet and try again.';
    } catch (_) {
      return 'Could not remove this PC. Check your internet and try again.';
    }
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getInt('paired_device_id') == id) await prefs.remove('paired_device_id');
    await refresh();
    return null;
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    await _fetchDevices();
  }
}

final deviceViewModelProvider = NotifierProvider<DeviceViewModel, AsyncValue<List<DeviceModel>>>(() {
  return DeviceViewModel();
});
