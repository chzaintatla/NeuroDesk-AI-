import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'core/theme.dart';
import 'core/routing/app_router.dart';
import 'features/agent/viewmodels/agent_provider.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const ProviderScope(
      child: NeuroDeskApp(),
    ),
  );
}

class NeuroDeskApp extends ConsumerStatefulWidget {
  const NeuroDeskApp({super.key});

  @override
  ConsumerState<NeuroDeskApp> createState() => _NeuroDeskAppState();
}

class _NeuroDeskAppState extends ConsumerState<NeuroDeskApp> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  Future<void> _bootstrap() async {
    // Auto-start local agent server
    final info = NetworkInfo();
    final ip = await info.getWifiIP() ?? '127.0.0.1';
    await ref.read(agentProvider.notifier).startServer(ip);

    // If already logged in, register device and connect WebSocket
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('auth_token');
    if (token != null && token.isNotEmpty) {
      await _registerAndConnect(token);
    }
  }

  Future<void> _registerAndConnect(String token) async {
    try {
      const baseUrl = 'http://127.0.0.1:8001';
      final prefs = await SharedPreferences.getInstance();
      // Try to get existing devices
      final listResp = await http.get(
        Uri.parse('$baseUrl/devices/'),
        headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
      );

      int? deviceId;

      if (listResp.statusCode == 200) {
        final devices = jsonDecode(listResp.body) as List;
        // Look for a Windows desktop device
        final desktop = devices.where((d) => d['os'] == 'Windows').toList();
        if (desktop.isNotEmpty) {
          deviceId = desktop.first['id'] as int;
          // Update status to online
          await http.put(
            Uri.parse('$baseUrl/devices/$deviceId'),
            headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
            body: jsonEncode({'status': 'online'}),
          );
        }
      }

      if (deviceId == null) {
        // Register this desktop
        final regResp = await http.post(
          Uri.parse('$baseUrl/devices/register'),
          headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
          body: jsonEncode({'device_name': 'NeuroDesk Agent', 'os': 'Windows', 'status': 'online'}),
        );
        if (regResp.statusCode == 200) {
          deviceId = jsonDecode(regResp.body)['id'] as int;
        }
      }

      if (deviceId != null) {
        // Save device id for other features
        await prefs.setInt('device_id', deviceId);
        // Connect WebSocket and start listening for remote commands
        ref.read(agentProvider.notifier).connectToBackend(deviceId);
      }
    } catch (e) {
      debugPrint('[Bootstrap] Error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final goRouter = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'NeuroDesk AI',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      routerConfig: goRouter,
    );
  }
}
