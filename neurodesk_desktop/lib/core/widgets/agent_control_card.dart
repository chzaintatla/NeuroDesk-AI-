import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../features/agent/services/agent_process_controller.dart';
import '../animations.dart';
import 'auth_widgets.dart';
import '../i18n.dart';

/// Shows whether the NeuroDesk agent is running, with Start / Stop and a "start with Windows" switch.
class AgentControlCard extends ConsumerWidget {
  final AuthPalette p;
  final bool compact; // single tight row: status, switch and Start / Stop
  const AgentControlCard({super.key, required this.p, this.compact = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(agentProcessProvider);
    final c = ref.read(agentProcessProvider.notifier);
    final color = s.busy ? const Color(0xFFF59E0B) : (s.running ? p.ok : const Color(0xFFEF4444));
    final label = s.busy ? 'Working...' : (s.running ? 'Agent is running' : 'Agent is stopped');

    return AnimatedContainer(
      duration: kAnimMedium,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.softCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            s.running && !s.busy
                ? PulseGlow(color: color, radius: 10, child: Container(width: 12, height: 12, decoration: BoxDecoration(color: color, shape: BoxShape.circle)))
                : Container(width: 12, height: 12, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: TextStyle(color: p.title, fontWeight: FontWeight.w700, fontSize: 15)),
                if (!compact)
                  Text(
                    s.running ? 'Your phone can run tasks on this PC.' : 'Start it so your phone can run tasks on this PC.',
                    style: TextStyle(color: p.body, fontSize: 12.5),
                  ),
              ]),
            ),
            if (s.busy)
              const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
            else ...[
              if (s.running)
                IconButton(tooltip: tr('Restart agent'), onPressed: c.restart, icon: Icon(Icons.restart_alt_rounded, color: p.icon)),
              s.running
                  ? OutlinedButton.icon(
                      onPressed: c.stop,
                      icon: const Icon(Icons.stop_circle_outlined, size: 18),
                      label: Text(tr('Stop')),
                      style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFEF4444), side: const BorderSide(color: Color(0xFFEF4444))),
                    )
                  : ElevatedButton.icon(
                      onPressed: c.start,
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: Text(tr('Start')),
                      style: ElevatedButton.styleFrom(backgroundColor: kPurple, foregroundColor: Colors.white),
                    ),
            ],
          ]),
          SizedBox(height: compact ? 0 : 10),
          Row(children: [
            Expanded(child: Text(tr('Start with Windows'), style: TextStyle(color: p.label, fontSize: 13.5))),
            Transform.scale(scale: compact ? 0.8 : 1, child: Switch(value: s.autostart, activeThumbColor: kPurple, onChanged: c.setAutostart)),
          ]),
          if (s.message != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(s.message!, style: const TextStyle(color: Color(0xFFEF4444), fontSize: 12.5))),
        ],
      ),
    );
  }
}
