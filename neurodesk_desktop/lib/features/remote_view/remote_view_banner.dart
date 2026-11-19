import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/i18n.dart';
import 'remote_view_relay.dart';

/// Shown across the top of the app for as long as the phone is viewing the browser; never hidden by the user's page. One tap ends it.
class RemoteViewBanner extends ConsumerWidget {
  const RemoteViewBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(remoteViewProvider);
    if (!s.active) return const SizedBox.shrink();
    return Material(
      key: const ValueKey('remote_view_banner'),
      color: const Color(0xFFB91C1C),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(children: [
            const Icon(Icons.visibility_rounded, color: Colors.white, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                s.windowTitle.isEmpty ? tr('Your phone is viewing and controlling your browser') : '${tr('Your phone is viewing and controlling your browser')}: ${s.windowTitle}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ),
            TextButton(
              key: const ValueKey('remote_view_stop'),
              style: TextButton.styleFrom(backgroundColor: Colors.white, foregroundColor: const Color(0xFFB91C1C), padding: const EdgeInsets.symmetric(horizontal: 14)),
              onPressed: () => ref.read(remoteViewProvider.notifier).stop(reason: 'You stopped it on this PC.'),
              child: Text(tr('Stop'), style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ]),
        ),
      ),
    );
  }
}
