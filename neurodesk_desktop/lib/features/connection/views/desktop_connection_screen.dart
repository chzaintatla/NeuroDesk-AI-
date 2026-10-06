import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'dart:io';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:network_info_plus/network_info_plus.dart';
import '../../../core/theme.dart';
import '../../../core/config/app_config.dart';
import '../../../core/responsive_layout.dart';
import '../../agent/viewmodels/agent_provider.dart';

class DesktopConnectionScreen extends ConsumerStatefulWidget {
  const DesktopConnectionScreen({super.key});

  @override
  ConsumerState<DesktopConnectionScreen> createState() => _DesktopConnectionScreenState();
}

class _DesktopConnectionScreenState extends ConsumerState<DesktopConnectionScreen> {
  static const _baseUrl = AppConfig.backendUrl;

  String? _error;
  String _deviceName = 'Desktop Agent';
  String _osInfo = 'Windows';
  String? _localIp;
  int? _deviceId;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _setup();
  }

  Future<void> _setup() async {
    setState(() { _loading = true; _error = null; });

    try {
      // 1. Get local IP
      final info = NetworkInfo();
      _localIp = await info.getWifiIP() ?? '127.0.0.1';

      // 2. Get device info
      try {
        final plugin = DeviceInfoPlugin();
        if (Platform.isWindows) {
          final w = await plugin.windowsInfo;
          _deviceName = w.computerName;
          _osInfo = 'Windows ${w.productName}';
        }
      } catch (_) {}

      // 3. Start local agent server
      await ref.read(agentProvider.notifier).startServer(_localIp!);

      // 4. Register / fetch device from backend
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('auth_token') ?? '';

      final deviceId = await _registerDevice(token);
      if (deviceId == null) {
        setState(() { _error = 'Could not register device with backend.\nMake sure the backend is running.'; _loading = false; });
        return;
      }

      // 5. Connect WebSocket
      await prefs.setInt('device_id', deviceId);
      ref.read(agentProvider.notifier).connectToBackend(deviceId);

      setState(() { _deviceId = deviceId; _loading = false; });
    } catch (e) {
      setState(() { _error = 'Setup failed: $e'; _loading = false; });
    }
  }

  Future<int?> _registerDevice(String token) async {
    final headers = {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };

    // Try to find existing Windows desktop device
    try {
      final listResp = await http.get(Uri.parse('$_baseUrl/devices/'), headers: headers);
      if (listResp.statusCode == 200) {
        final devices = jsonDecode(listResp.body) as List;
        final desktop = devices.where((d) => d['os'] == 'Windows').toList();
        if (desktop.isNotEmpty) {
          final id = desktop.first['id'] as int;
          // Mark online
          await http.put(
            Uri.parse('$_baseUrl/devices/$id'),
            headers: headers,
            body: jsonEncode({'status': 'online'}),
          );
          return id;
        }
      }
    } catch (_) {}

    // Register new device
    try {
      final regResp = await http.post(
        Uri.parse('$_baseUrl/devices/register'),
        headers: headers,
        body: jsonEncode({'device_name': _deviceName, 'os': 'Windows', 'status': 'online'}),
      );
      if (regResp.statusCode == 200) {
        return jsonDecode(regResp.body)['id'] as int?;
      }
    } catch (_) {}

    return null;
  }

  String get _qrData => jsonEncode({
    'server_url': AppConfig.publicBackendUrl(_localIp),
    'device_id': _deviceId,
  });

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    return Scaffold(
      backgroundColor: AppTheme.backgroundWhite,
      body: Center(
        child: Container(
          width: responsive.isWeb ? 500 : double.infinity,
          padding: EdgeInsets.all(responsive.paddingMargin40),
          child: SingleChildScrollView(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Image.asset('assets/images/applogo.png', width: 40, height: 40),
                    SizedBox(width: responsive.paddingMargin8),
                    Text('NeuroDesk AI', style: TextStyle(fontSize: responsive.fontTitle * 0.5, fontWeight: FontWeight.bold, color: AppTheme.textDark)),
                  ],
                ),
                SizedBox(height: responsive.paddingMargin8),
                Text(
                  'Scan QR with your mobile app to connect',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: responsive.baseFontSize, color: AppTheme.textLight),
                ),
                SizedBox(height: responsive.paddingMargin40),

                if (_error != null) ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(color: Colors.red.withOpacity(0.08), borderRadius: BorderRadius.circular(12)),
                    child: Text(_error!, style: const TextStyle(color: Colors.red), textAlign: TextAlign.center),
                  ),
                  SizedBox(height: responsive.paddingMargin20),
                  Center(
                    child: OutlinedButton.icon(
                      onPressed: _setup,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ),
                ] else if (_loading) ...[
                  const Center(child: CircularProgressIndicator()),
                  SizedBox(height: responsive.paddingMargin15),
                  const Text('Setting up desktop agent...', textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
                ] else ...[
                  // Device status card
                  Container(
                    padding: EdgeInsets.all(responsive.paddingMargin20),
                    decoration: BoxDecoration(
                      color: AppTheme.secondaryBlue.withOpacity(0.4),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.desktop_windows, size: 48, color: AppTheme.primaryBlue),
                        SizedBox(width: responsive.paddingMargin15),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_deviceName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize, color: AppTheme.textDark)),
                              Text(_osInfo, style: TextStyle(color: AppTheme.textLight, fontSize: responsive.baseFontSize * 0.9)),
                              Text('IP: ${_localIp ?? "-"}', style: TextStyle(color: AppTheme.textLight, fontSize: responsive.baseFontSize * 0.85)),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: AppTheme.successGreen.withOpacity(0.12), borderRadius: BorderRadius.circular(12)),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(width: 8, height: 8, decoration: const BoxDecoration(color: AppTheme.successGreen, shape: BoxShape.circle)),
                              const SizedBox(width: 6),
                              const Text('Online', style: TextStyle(color: AppTheme.successGreen, fontSize: 12, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  SizedBox(height: responsive.paddingMargin30),

                  // QR Code
                  Text('Scan with NeuroDesk Mobile', textAlign: TextAlign.center,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize * 1.1, color: AppTheme.textDark)),
                  SizedBox(height: responsive.paddingMargin15),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.1), blurRadius: 24, offset: const Offset(0, 6))],
                        border: Border.all(color: AppTheme.borderGrey),
                      ),
                      child: QrImageView(
                        data: _qrData,
                        version: QrVersions.auto,
                        size: 240,
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
                  SizedBox(height: responsive.paddingMargin15),
                  Text(
                    'Server: ${AppConfig.publicBackendUrl(_localIp)}  •  Device: #$_deviceId',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppTheme.textLight, fontSize: responsive.baseFontSize * 0.85),
                  ),
                ],

                SizedBox(height: responsive.paddingMargin40),

                SizedBox(
                  height: responsive.buttonStyle,
                  child: ElevatedButton(
                    onPressed: () => context.go('/dashboard'),
                    child: Text('Go to Dashboard', style: TextStyle(fontSize: responsive.fontButton)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
