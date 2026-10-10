import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/dashboard/views/main_layout.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/widgets/double_back_exit_wrapper.dart';
import 'package:neurodesk/core/i18n.dart';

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
            Text(tr('Connect Your Desktop'),
              style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 32),
            ),
            const SizedBox(height: 8),
            Text(tr('Make sure your Desktop Agent\nis running.'),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 16),
            ),
            const SizedBox(height: 32),
            devicesState.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, stack) => Center(child: Text('Error: $err', style: const TextStyle(color: Colors.red))),
              data: (devices) {
                if (devices.isEmpty) {
                  return Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppTheme.border),
                    ),
                    child: Center(
                      child: Text(tr('No desktop devices found for this account. Please login on your desktop agent first.'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textDark)),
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
                color: AppTheme.bg,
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
                          color: AppTheme.primaryBlue.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.desktop_windows_outlined, color: AppTheme.primaryBlue),
                      ),
                      const SizedBox(width: 16),
                      Text(tr('How to connect?'), style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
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
                label: Text(tr('Scan QR to Connect'), style: TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold, fontSize: 16)),
              ),
            ),
          ],
        ),
      ),
    ));
  }

  Widget _buildDeviceCard(BuildContext context, WidgetRef ref, DeviceModel device) {
    final pc = PcStatus(device.status.toLowerCase(), DateTime.tryParse(device.lastSeen));
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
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
                Text(tr(device.deviceName), style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
                const SizedBox(height: 4),
                Text(tr(device.os), style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 14)),
                const SizedBox(height: 4),
                Text('Last seen: ${_lastSeen(device.lastSeen)}', style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 14)),
              ],
            ),
          ),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: pc.color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: pc.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(tr(pc.label),
                      style: TextStyle(color: pc.color, fontSize: 12, fontWeight: FontWeight.bold),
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
                child: Text(tr('Connect')),
              ),
              TextButton.icon(
                onPressed: () => _confirmRemove(context, ref, device),
                style: TextButton.styleFrom(foregroundColor: Colors.red, padding: const EdgeInsets.symmetric(horizontal: 8)),
                icon: const Icon(Icons.link_off, size: 18),
                label: Text(tr('Remove'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _confirmRemove(BuildContext context, WidgetRef ref, DeviceModel device) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.link_off, color: Colors.red),
        title: Text('Remove ${device.deviceName}?'),
        content: Text(tr('This PC will be disconnected and can no longer be controlled from NeuroDesk. '
            'Any tasks waiting for it are cancelled. To use it again, pair it with a new QR code.')),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(tr('Remove PC')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final ws = ref.read(webSocketServiceProvider);
    final error = await ref.read(deviceViewModelProvider.notifier).removeDevice(device.id);
    if (error == null && ws.deviceId == device.id) ws.disconnect();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(error ?? '${device.deviceName} was removed.'),
      backgroundColor: error == null ? null : Colors.red,
    ));
  }

  Widget _buildInstructionStep(int step, String text) {
    return Row(
      children: [
        Container(
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppTheme.primaryBlue.withValues(alpha: 0.1),
            shape: BoxShape.circle,
          ),
          child: Text(
            '$step',
            style: const TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold, fontSize: 12),
          ),
        ),
        const SizedBox(width: 16),
        Text(tr(text),
          style: const TextStyle(fontSize: 14, color: AppTheme.textDark),
        ),
      ],
    );
  }
}

/// "Today 14:05", "Yesterday 09:30" or "3 Oct, 18:20" in the phone's time (the server sends UTC).
String _lastSeen(String raw) {
  final d = DateTime.tryParse(raw.isEmpty ? '' : (raw.endsWith('Z') ? raw : '${raw}Z'))?.toLocal();
  if (d == null) return 'Unknown';
  final now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
  final time = DateFormat('HH:mm').format(d);
  if (days == 0) return 'Today $time';
  if (days == 1) return 'Yesterday $time';
  return DateFormat('d MMM, HH:mm').format(d);
}
