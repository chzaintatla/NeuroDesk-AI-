import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';

/// Confirms, then tells the PC's agent to cancel everything and stop taking new work.
Future<void> confirmEmergencyStop(BuildContext context, int deviceId) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Emergency Stop'),
      content: const Text(
        'This cancels every queued/running command on your desktop agent and '
        'stops it from accepting new work until you resume it from the '
        'desktop app. Continue?',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Stop Now', style: TextStyle(color: Colors.red))),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;

  try {
    await apiClient.post('/devices/$deviceId/stop');
    if (context.mounted) showStatusSnackBar(context, 'Emergency stop sent to your desktop agent.');
  } catch (e) {
    if (context.mounted) showStatusSnackBar(context, 'Could not send the stop. Check your connection.', kind: StatusKind.failed);
  }
}
