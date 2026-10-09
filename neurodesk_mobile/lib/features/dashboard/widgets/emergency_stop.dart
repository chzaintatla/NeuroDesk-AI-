import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/i18n.dart';

/// Confirms, then tells the PC's agent to cancel everything and stop taking new work.
Future<void> confirmEmergencyStop(BuildContext context, int deviceId) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Emergency Stop')),
      content: Text(tr('This cancels every queued/running command on your desktop agent and '
        'stops it from accepting new work until you resume it from the '
        'desktop app. Continue?'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'))),
        TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(tr('Stop Now'), style: TextStyle(color: Colors.red))),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;

  try {
    await apiClient.post('/devices/$deviceId/stop');
    if (context.mounted) showStatusSnackBar(context, tr('Emergency stop sent to your desktop agent.'));
  } catch (e) {
    if (context.mounted) showStatusSnackBar(context, tr('Could not send the stop. Check your connection.'), kind: StatusKind.failed);
  }
}
