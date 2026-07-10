import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk_mobile/core/network/api_client.dart';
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
        final devices = data.map((json) => DeviceModel.fromJson(json)).toList();
        state = AsyncValue.data(devices);
        // Auto-pair with first Windows desktop device found
        if (devices.isNotEmpty) {
          final desktop = devices.where((d) => d.os == 'Windows').toList();
          final target = desktop.isNotEmpty ? desktop.first : devices.first;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setInt('paired_device_id', target.id);
        }
      } else {
        state = AsyncValue.error('Failed to load devices', StackTrace.current);
      }
    } catch (e, stack) {
      state = AsyncValue.error(e.toString(), stack);
    }
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    await _fetchDevices();
  }
}

final deviceViewModelProvider = NotifierProvider<DeviceViewModel, AsyncValue<List<DeviceModel>>>(() {
  return DeviceViewModel();
});
