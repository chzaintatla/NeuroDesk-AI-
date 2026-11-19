import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/profile_provider.dart';
import '../../../core/network/websocket_service.dart';
import '../../../core/widgets/nd_components.dart';
import '../viewmodels/dashboard_viewmodel.dart';
import '../../agent/viewmodels/agent_provider.dart';
import '../../../core/task_format.dart';

Future<void> _confirmStop(BuildContext context, WidgetRef ref) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(children: [
        const NdIconTile(Icons.stop_circle_outlined, color: AppTheme.errorRed),
        const SizedBox(width: 12),
        Text(tr('Emergency Stop')),
      ]),
      content: Text(tr('This cancels every queued or running task on this PC and stops the agent from accepting new work until you resume it. Continue?')),
      actions: [
        OutlinedButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'))),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppTheme.errorRed),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(tr('Stop Now')),
        ),
      ],
    ),
  );
  if (confirmed == true) await ref.read(agentProvider.notifier).emergencyStop();
}

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(screenWidth: MediaQuery.of(context).size.width, screenHeight: MediaQuery.of(context).size.height);
    final agent = ref.watch(agentProvider);
    final statsAsync = ref.watch(dashboardViewModelProvider);
    final stats = statsAsync.value;
    final ws = ref.read(desktopWsServiceProvider);
    final profile = ref.watch(profileProvider).value;

    final now = DateTime.now();
    final hello = now.hour < 12 ? tr('Good morning') : now.hour < 17 ? tr('Good afternoon') : tr('Good evening');
    final first = (profile?.name ?? '').trim().split(' ').first;
    final subtitle = agent.stopped
        ? tr('Emergency stop is on: tasks are refused until you resume.')
        : !agent.isRunning
            ? tr('The local executor is not running, so tasks cannot run on this PC.')
            : (stats != null && !stats.agentReachable)
                ? tr('The NeuroDesk agent service is not reachable; some tasks may fail.')
                : null;

    return Scaffold(
      backgroundColor: Colors.transparent,
      // no pull-to-refresh on desktop: the numbers update every 5 seconds by themselves
      body: Scrollbar(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin30, vertical: 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: staggerList([
                  // ── Greeting + agent control ──
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.end,
                    runSpacing: 12,
                    spacing: 12,
                    children: [
                      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${tr(_days[now.weekday - 1])}, ${now.day} ${tr(_months[now.month - 1])}', style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
                        const SizedBox(height: 2),
                        Text(first.isEmpty ? hello : '$hello, $first',
                            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600, letterSpacing: -0.3, color: AppTheme.textDark)),
                      ]),
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        if (agent.stopped)
                          FilledButton.icon(
                            onPressed: () => ref.read(agentProvider.notifier).resumeAgent(),
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: Text(tr('Resume Agent')),
                          )
                        else
                          OutlinedButton.icon(
                            onPressed: () => _confirmStop(context, ref),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppTheme.errorRed,
                              backgroundColor: AppTheme.errorRed.withValues(alpha: AppTheme.dark ? 0.14 : 0.08),
                              side: BorderSide.none,
                            ),
                            icon: const Icon(Icons.stop_circle_outlined, size: 18),
                            label: Text(tr('Emergency Stop')),
                          ),
                      ]),
                    ],
                  ),
                  const SizedBox(height: 20),
                  if (subtitle != null) _banner(agent.stopped ? Icons.pause_circle_outline : Icons.error_outline, subtitle, agent.stopped ? AppTheme.accent : AppTheme.warningYellow),
                  if (stats?.locked == true) _banner(Icons.lock_outline, tr('This PC is locked. Tasks that need the screen wait until you unlock it.'), AppTheme.warningYellow),

                  const SizedBox(height: 28),

                  if (stats == null)
                    statsAsync.hasError
                        ? _banner(Icons.cloud_off_outlined, tr('Could not load the dashboard.'), AppTheme.errorRed)
                        : const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))
                  else ...[
                    // ── Stats ──
                    LayoutBuilder(builder: (context, c) {
                      final cols = c.maxWidth > 900 ? 4 : c.maxWidth > 560 ? 2 : 1;
                      final w = (c.maxWidth - 14 * (cols - 1)) / cols;
                      final tiles = [
                        _stat(tr('CPU'), stats.agentReachable ? '${(stats.cpuPercent * 100).toStringAsFixed(0)}%' : '—', Icons.memory_rounded,
                            stats.agentReachable ? stats.cpuPercent : null, tr('Processor load')),
                        _stat(tr('Memory'), stats.memoryLabel, Icons.developer_board_outlined, stats.agentReachable ? stats.memoryPercent : null, tr('In use')),
                        _stat(tr('Disk'), stats.diskLabel ?? '—', Icons.storage_rounded, stats.diskPercent, tr('System drive')),
                        _stat(tr('Tasks today'), '${stats.completedToday}', Icons.task_alt_rounded, null,
                            trf('{failed} failed · {running} running', {'failed': stats.failedToday, 'running': stats.runningNow})),
                      ];
                      return Wrap(spacing: 14, runSpacing: 14, children: [for (final t in tiles) SizedBox(width: w, child: HoverLift(child: t))]);
                    }),
                    const SizedBox(height: 20),
                    LayoutBuilder(builder: (context, c) {
                      final recent = NdCard(
                        title: tr('Recent tasks'),
                        trailing: TextButton(onPressed: () => context.go('/history'), child: Text(tr('View all'))),
                        children: [
                          if (stats.recent.isEmpty)
                            _empty(Icons.bolt_outlined, tr('No tasks yet'), tr('Describe a task above and NeuroDesk will run it on this PC.'))
                          else
                            for (var i = 0; i < stats.recent.length; i++) ...[
                              if (i > 0) Divider(height: 1, color: AppTheme.borderGrey),
                              _taskRow(context, stats.recent[i]),
                            ],
                        ],
                      );
                      final pc = NdCard(title: tr('This PC'), children: [
                        ValueListenableBuilder<String>(
                          valueListenable: ws.status,
                          builder: (_, s, _) => _row(
                            tr('Server connection'),
                            NdBadge(s == 'online' ? tr('Connected') : s == 'connecting' ? tr('Connecting…') : tr('Offline'),
                                s == 'online' ? AppTheme.successGreen : s == 'connecting' ? AppTheme.warningYellow : AppTheme.errorRed),
                          ),
                        ),
                        _row(tr('Local agent'),
                            NdBadge(agent.stopped ? tr('Paused') : agent.isRunning ? tr('Online') : tr('Offline'),
                                agent.stopped ? AppTheme.accent : agent.isRunning ? AppTheme.successGreen : AppTheme.textLight)),
                        _row(tr('Active app'), _value(stats.activeApp ?? tr('Not known yet'))),
                        if (stats.uptimeHours != null) _row(tr('Up for'), _value(trf('{h} hours', {'h': stats.uptimeHours!.toStringAsFixed(1)}))),
                        if (stats.openApps.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          const NdEyebrow('Open apps'),
                          const SizedBox(height: 8),
                          Wrap(spacing: 6, runSpacing: 6, children: [
                            for (final a in stats.openApps)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(6)),
                                child: Text(a, style: TextStyle(fontSize: 12, color: AppTheme.textDark)),
                              ),
                          ]),
                        ],
                      ]);
                      if (c.maxWidth < 900) return Column(children: [recent, const SizedBox(height: 20), pc]);
                      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Expanded(flex: 3, child: recent),
                        const SizedBox(width: 20),
                        Expanded(flex: 2, child: pc),
                      ]);
                    }),
                  ],
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _clock(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  Widget _taskRow(BuildContext context, dynamic t) {
    final label = taskStatusLabel(t.status);
    final kind = statusKindOf(label);
    final color = switch (kind) {
      StatusKind.success => AppTheme.successGreen,
      StatusKind.failed => AppTheme.errorRed,
      StatusKind.loading => AppTheme.cyan,
    };
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => context.go('/history'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(children: [
          SizedBox(width: 32, height: 32, child: Center(child: AnimatedStatusIcon(kind: kind, size: 18))),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t.command, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppTheme.textDark)),
              Text(_clock(t.createdAt), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
            ]),
          ),
          const SizedBox(width: 8),
          NdBadge(tr(label), color),
        ]),
      ),
    );
  }

  Widget _banner(IconData icon, String text, Color color) => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(color: color.withValues(alpha: AppTheme.dark ? 0.14 : 0.08), borderRadius: BorderRadius.circular(AppTheme.rMd), border: Border.all(color: color.withValues(alpha: 0.5))),
        child: Row(children: [Icon(icon, color: color, size: 18), const SizedBox(width: 10), Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: AppTheme.textDark)))]),
      );

  Widget _empty(IconData icon, String title, String body) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(AppTheme.rLg), border: Border.all(color: AppTheme.borderGrey)),
        child: Column(children: [
          NdIconTile(icon, color: AppTheme.accent, size: 40),
          const SizedBox(height: 10),
          Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark)),
          const SizedBox(height: 4),
          Text(body, textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
        ]),
      );

  Widget _value(String v) => Text(v, textAlign: TextAlign.end, overflow: TextOverflow.ellipsis, style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w500, fontSize: 13));

  Widget _row(String label, Widget value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(color: AppTheme.textLight, fontSize: 13))),
          Flexible(child: Align(alignment: Alignment.centerRight, child: value)),
        ]),
      );

  Widget _stat(String title, String value, IconData icon, double? progress, String caption) {
    final p = progress?.clamp(0.0, 1.0);
    final barColor = p == null ? AppTheme.accent : p > 0.85 ? AppTheme.errorRed : p > 0.65 ? AppTheme.warningYellow : AppTheme.accent;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(AppTheme.rLg), border: Border.all(color: AppTheme.borderGrey)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: NdEyebrow(title)),
          Icon(icon, size: 16, color: AppTheme.textLight),
        ]),
        const SizedBox(height: 8),
        Text(value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: AppTheme.textDark, fontFeatures: const [FontFeature.tabularFigures()])),
        const SizedBox(height: 4),
        if (p != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(value: p, minHeight: 5, backgroundColor: AppTheme.fill, valueColor: AlwaysStoppedAnimation(barColor)),
          )
        else
          Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
      ]),
    );
  }
}
