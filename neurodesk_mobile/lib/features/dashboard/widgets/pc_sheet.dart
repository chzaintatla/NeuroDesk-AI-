import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/desktop_pairing_screen.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/dashboard/widgets/emergency_stop.dart';

/// The connected PC: its name and state, My Devices, Scan QR and Emergency Stop. Every screen's subtitle (the PC's name) opens it.
Future<void> showPcSheet(BuildContext context, WidgetRef ref) {
  final devices = ref.read(deviceViewModelProvider).value ?? const [];
  final pc = ref.read(pcStatusProvider);
  final name = devices.isNotEmpty ? devices.first.deviceName : 'No device';
  final os = devices.isNotEmpty ? devices.first.os : '-';
  final deviceId = devices.isNotEmpty ? devices.first.id : null;
  return AppSheet.show<void>(
    context,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
            child: const Icon(Icons.desktop_windows, color: AppTheme.primaryBlue, size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(name), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
              Text('$os · ${pc.label}', style: TextStyle(color: pc.color, fontWeight: FontWeight.w600)),
              if (pc.locked) Text(tr('Unlock the PC to run tasks; they wait until then.'), style: TextStyle(color: AppTheme.textLight, fontSize: 12.5)),
              if (pc.lastSeenText.isNotEmpty) Text(tr(pc.lastSeenText), style: TextStyle(color: AppTheme.textLight, fontSize: 12.5)),
            ]),
          ),
        ]),
        const SizedBox(height: 20),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          onPressed: () {
            Navigator.pop(ctx);
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DesktopPairingScreen()));
          },
          icon: const Icon(Icons.devices),
          label: Text(tr('My Devices')),
        ),
        const SizedBox(height: 10),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          onPressed: () {
            Navigator.pop(ctx);
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const QRScannerScreen()));
          },
          icon: const Icon(Icons.qr_code_scanner),
          label: Text(tr('Scan QR to pair')),
        ),
        if (deviceId != null) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50), foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)),
            onPressed: () {
              Navigator.pop(ctx);
              confirmEmergencyStop(context, deviceId);
            },
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(tr('Emergency Stop')),
          ),
        ],
      ],
    ),
  );
}
