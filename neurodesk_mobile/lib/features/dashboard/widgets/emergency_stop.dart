import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

/// A sheet asking "Stop all running tasks on your PC?" with a hold-to-confirm button (1.5 s), then tells
/// the PC's agent to cancel everything and stop taking new work.
Future<void> confirmEmergencyStop(BuildContext context, int deviceId) async {
  final confirmed = await showGlassSheet<bool>(
    context,
    builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Center(child: IconTile(icon: Icons.stop_circle_rounded, colors: NeuroColors.danger, size: 56)),
      const SizedBox(height: 14),
      Text(tr('Stop all running tasks on your PC?'), textAlign: TextAlign.center, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx))),
      const SizedBox(height: 8),
      Text(
        tr('Every queued and running task is cancelled, and your PC stops accepting new ones until you resume it from the desktop app.'),
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 14, height: 1.4, color: NeuroColors.muted(ctx)),
      ),
      const SizedBox(height: 22),
      HoldToConfirmButton(label: 'Hold to stop', onConfirmed: () => Navigator.of(ctx).pop(true)),
      const SizedBox(height: 8),
      TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'))),
    ]),
  );
  if (confirmed != true || !context.mounted) return;

  try {
    await apiClient.post('/devices/$deviceId/stop');
    if (context.mounted) showStatusSnackBar(context, tr('All tasks stopped on your PC.'));
  } catch (e) {
    if (context.mounted) showStatusSnackBar(context, tr('Could not send the stop. Check your connection.'), kind: StatusKind.failed);
  }
}
