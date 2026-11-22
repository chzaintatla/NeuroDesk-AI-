import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/i18n.dart';
import 'remote_desktop_bridge.dart';

/// Inside the app; the agent also keeps its own banner on top of every window.
class RemoteDesktopBanner extends ConsumerWidget {
  const RemoteDesktopBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(remoteDesktopProvider);
    if (!s.open && !s.aiPaused) return const SizedBox.shrink();
    final text = switch (s.phase) {
      'active' => tr('Your phone can see and control this whole PC'),
      'connecting' || 'awaiting_approval' => tr('A phone is asking for remote access. Answer the question on the screen.'),
      _ => tr('The AI is paused'),
    };
    final color = s.open ? const Color(0xFFB91C1C) : const Color(0xFF92400E);
    return Material(
      key: const ValueKey('remote_desktop_banner'),
      color: color,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(children: [
          Icon(s.open ? Icons.screen_share_rounded : Icons.pause_circle_rounded, color: Colors.white, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              s.requester.isEmpty ? text : '$text (${s.requester})',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ),
          TextButton(
            key: ValueKey(s.open ? 'remote_desktop_stop' : 'remote_desktop_resume'),
            style: TextButton.styleFrom(backgroundColor: Colors.white, foregroundColor: color, padding: const EdgeInsets.symmetric(horizontal: 14)),
            onPressed: () {
              final bridge = ref.read(remoteDesktopProvider.notifier);
              s.open ? bridge.stop() : bridge.resumeAi();
            },
            child: Text(s.open ? tr('Stop') : tr('Resume'), style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
        ]),
      ),
    );
  }
}
