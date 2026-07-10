import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk_mobile/core/theme.dart';
import 'package:neurodesk_mobile/features/dashboard/views/main_layout.dart';
import 'package:neurodesk_mobile/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk_mobile/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk_mobile/core/network/websocket_service.dart';
import 'package:neurodesk_mobile/core/widgets/double_back_exit_wrapper.dart';

class DesktopPairingScreen extends ConsumerWidget {
  const DesktopPairingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devicesState = ref.watch(deviceViewModelProvider);

    return DoubleBackExitWrapper(child: Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Connect Your Desktop',
              style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 32),
            ),
            const SizedBox(height: 8),
            Text(
              'Make sure your Desktop Agent\nis running.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 16),
            ),
            const SizedBox(height: 32),
            devicesState.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, stack) => Center(child: Text('Error: \$err', style: const TextStyle(color: Colors.red))),
              data: (devices) {
                if (devices.isEmpty) {
                  return Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: const Center(
                      child: Text('No desktop devices found for this account. Please login on your desktop agent first.', textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textDark)),
                    ),
                  );
                }

                return Column(
                  children: devices.map((device) => _buildDeviceCard(context, ref, device)).toList(),
                );
              },
            ),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppTheme.primaryBlue.withOpacity(0.1),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.desktop_windows_outlined, color: AppTheme.primaryBlue),
                      ),
                      const SizedBox(width: 16),
                      Text('How to connect?', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
                    ],
                  ),
                  const SizedBox(height: 24),
                  _buildInstructionStep(1, 'Download & Install Desktop Agent'),
                  const SizedBox(height: 16),
                  _buildInstructionStep(2, 'Login with same account'),
                  const SizedBox(height: 16),
                  _buildInstructionStep(3, 'Select your desktop from the list'),
                ],
              ),
            ),
            Center(
              child: TextButton.icon(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const QRScannerScreen()),
                  );
                },
                icon: const Icon(Icons.qr_code_scanner, color: AppTheme.primaryBlue),
                label: const Text('Scan QR to Connect', style: TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold, fontSize: 16)),
              ),
            ),
          ],
        ),
      ),
    ));
  }

  Widget _buildDeviceCard(BuildContext context, WidgetRef ref, DeviceModel device) {
    final bool isOnline = device.status.toLowerCase() == 'online';
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          const Icon(Icons.desktop_windows, size: 60, color: AppTheme.primaryBlue),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(device.deviceName, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
                const SizedBox(height: 4),
                Text(device.os, style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 14)),
                const SizedBox(height: 4),
                Text('Last seen: \${device.lastSeen.isNotEmpty ? device.lastSeen : "Unknown"}', style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 14)),
              ],
            ),
          ),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: isOnline ? AppTheme.successGreen.withOpacity(0.1) : Colors.red.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: isOnline ? AppTheme.successGreen : Colors.red,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isOnline ? 'Online' : 'Offline',
                      style: TextStyle(color: isOnline ? AppTheme.successGreen : Colors.red, fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () {
                  ref.read(webSocketServiceProvider).connect(device.id);
                  Navigator.of(context).pushReplacement(
                    MaterialPageRoute(builder: (_) => const MainLayout()),
                  );
                },
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  minimumSize: const Size(0, 0),
                  textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
                child: const Text('Connect'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInstructionStep(int step, String text) {
    return Row(
      children: [
        Container(
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppTheme.primaryBlue.withOpacity(0.1),
            shape: BoxShape.circle,
          ),
          child: Text(
            '\$step',
            style: const TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold, fontSize: 12),
          ),
        ),
        const SizedBox(width: 16),
        Text(
          text,
          style: const TextStyle(fontSize: 14, color: AppTheme.textDark),
        ),
      ],
    );
  }
}
