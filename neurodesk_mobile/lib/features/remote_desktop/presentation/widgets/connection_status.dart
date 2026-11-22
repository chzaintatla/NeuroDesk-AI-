import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:neurodesk/features/remote_desktop/presentation/controllers/remote_desktop_controller.dart';

/// Device, connection, resolution, frame rate, delay, quality, and the Reconnect and Disconnect buttons.
class ConnectionStatusBar extends ConsumerWidget {
  const ConnectionStatusBar({super.key, required this.deviceId, required this.onDisconnect});
  final int deviceId;
  final VoidCallback onDisconnect;

  static const qualities = [('auto', 'Auto'), ('low', 'Low'), ('balanced', 'Balanced'), ('high', 'High')];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(remoteDesktopProvider(deviceId));
    final c = ref.read(remoteDesktopProvider(deviceId).notifier);
    final (label, colour) = switch (s.phase) {
      RemotePhase.active => s.video ? ('Connected', Colors.greenAccent) : ('Connecting video', Colors.amber),
      RemotePhase.connecting => ('Connecting…', Colors.amber),
      RemotePhase.awaitingApproval => ('Waiting for approval', Colors.amber),
      RemotePhase.reconnecting => ('Reconnecting…', Colors.amber),
      RemotePhase.ended || RemotePhase.error => ('Not connected', Colors.redAccent),
    };
    final (bars, barColour) = switch (s.connectionQuality) {
      'good' => (Icons.signal_cellular_alt_rounded, Colors.greenAccent),
      'fair' => (Icons.signal_cellular_alt_2_bar_rounded, Colors.amber),
      'poor' => (Icons.signal_cellular_alt_1_bar_rounded, Colors.redAccent),
      _ => (Icons.signal_cellular_0_bar_rounded, Colors.white38),
    };
    final details = [
      tr(label),
      if (s.width > 0) '${s.width}×${s.height}',
      if (s.video) '${s.fps} FPS',
      if (s.rttMs != null) '${s.rttMs} ms',
    ].join(' · ');
    return Container(
      color: const Color(0xFF111827),
      padding: const EdgeInsets.only(left: 10),
      height: 52,
      child: Row(children: [
        Icon(Icons.circle, size: 10, color: colour),
        const SizedBox(width: 8),
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.device?.name ?? tr('Remote Desktop'), key: const ValueKey('rd_device'), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 14)),
            Text(details, key: const ValueKey('rd_details'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white60, fontSize: 11)),
          ]),
        ),
        Tooltip(message: tr('Connection quality'), child: Icon(bars, key: const ValueKey('rd_signal'), color: barColour, size: 20)),
        PopupMenuButton<String>(
          key: const ValueKey('rd_quality'),
          tooltip: tr('Streaming quality'),
          enabled: s.phase == RemotePhase.active,
          icon: const Icon(Icons.high_quality_rounded, color: Colors.white),
          initialValue: s.quality,
          onSelected: c.setQuality,
          itemBuilder: (_) => [for (final q in qualities) PopupMenuItem(value: q.$1, child: Text(tr(q.$2)))],
        ),
        IconButton(
          key: const ValueKey('rd_reconnect'),
          visualDensity: VisualDensity.compact,
          tooltip: tr('Reconnect'),
          onPressed: c.reconnect,
          icon: const Icon(Icons.refresh_rounded, color: Colors.white),
        ),
        IconButton(
          key: const ValueKey('rd_disconnect'),
          visualDensity: VisualDensity.compact,
          tooltip: tr('Disconnect'),
          onPressed: onDisconnect,
          icon: const Icon(Icons.call_end_rounded, color: Color(0xFFF87171)),
        ),
      ]),
    );
  }
}
