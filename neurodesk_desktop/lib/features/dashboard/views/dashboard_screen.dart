import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/network/websocket_service.dart';
import '../viewmodels/dashboard_viewmodel.dart';
import '../../agent/viewmodels/agent_provider.dart';
import '../../chat/viewmodels/chat_viewmodel.dart';

Future<void> _confirmStop(BuildContext context, WidgetRef ref) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Emergency Stop')),
      content: Text(tr('This cancels every queued or running task on this PC and stops the agent from accepting new work until you resume it. Continue?')),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'))),
        TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(tr('Stop Now'), style: const TextStyle(color: Colors.red))),
      ],
    ),
  );
  if (confirmed == true) await ref.read(agentProvider.notifier).emergencyStop();
}

/// Things worth one click, sent as plain requests through the chat (the same path as typing them).
const _quick = <(String, IconData)>[
  ('Open Chrome', Icons.web),
  ('Open VS Code', Icons.code),
  ('Open my email', Icons.email_outlined),
  ('Show system info', Icons.info_outline),
  ('Take a screenshot', Icons.screenshot_monitor),
  ('Open Task Manager', Icons.task_alt),
];

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(screenWidth: MediaQuery.of(context).size.width, screenHeight: MediaQuery.of(context).size.height);
    final agent = ref.watch(agentProvider);
    final statsAsync = ref.watch(dashboardViewModelProvider);
    final stats = statsAsync.value;
    final ws = ref.read(desktopWsServiceProvider);

    final subtitle = agent.stopped
        ? tr('Emergency stop is on: tasks are refused until you resume.')
        : !agent.isRunning
            ? tr('The local executor is not running, so tasks cannot run on this PC.')
            : (stats != null && !stats.agentReachable)
                ? tr('The NeuroDesk agent service is not reachable; some tasks may fail.')
                : tr('Ready to run tasks from your phone and from chat.');

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        onRefresh: () => ref.read(dashboardViewModelProvider.notifier).refresh(),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(responsive.paddingMargin30),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: staggerList([
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: 12,
                spacing: 12,
                children: [
                  Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(tr('NeuroDesk AI Dashboard'), style: TextStyle(fontSize: responsive.fontTitle * 0.5, fontWeight: FontWeight.bold, color: AppTheme.textDark)),
                    const SizedBox(height: 4),
                    Text(subtitle, style: TextStyle(fontSize: responsive.baseFontSize, color: AppTheme.textLight)),
                  ]),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    _badge(agent.isRunning && !agent.stopped ? tr('Agent running') : (agent.stopped ? tr('Agent stopped') : tr('Agent not running')),
                        agent.isRunning && !agent.stopped ? AppTheme.successGreen : Colors.red),
                    const SizedBox(width: 12),
                    if (agent.stopped)
                      ElevatedButton.icon(
                        onPressed: () => ref.read(agentProvider.notifier).resumeAgent(),
                        icon: const Icon(Icons.play_arrow, size: 16),
                        label: Text(tr('Resume Agent')),
                        style: ElevatedButton.styleFrom(backgroundColor: AppTheme.successGreen, foregroundColor: Colors.white),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: () => _confirmStop(context, ref),
                        icon: const Icon(Icons.stop_circle_outlined, size: 16, color: Colors.red),
                        label: Text(tr('Emergency Stop'), style: const TextStyle(color: Colors.red)),
                        style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.red)),
                      ),
                  ]),
                ],
              ),
              SizedBox(height: responsive.paddingMargin30),
              if (stats == null)
                statsAsync.hasError
                    ? Text(tr('Could not load the dashboard.'), style: const TextStyle(color: AppTheme.errorRed))
                    : const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))
              else ...[
                if (stats.locked)
                  _banner(Icons.lock_outline, tr('This PC is locked. Tasks that need the screen wait until you unlock it.'), AppTheme.warningYellow),
                LayoutBuilder(builder: (context, c) {
                  final cols = c.maxWidth > 900 ? 4 : c.maxWidth > 560 ? 2 : 1;
                  return GridView.count(
                    crossAxisCount: cols,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 2.4,
                    children: [
                      HoverLift(child: _metric(tr('CPU'), stats.agentReachable ? '${(stats.cpuPercent * 100).toStringAsFixed(0)}%' : '—', Icons.memory, AppTheme.primaryBlue, stats.agentReachable ? stats.cpuPercent : null)),
                      HoverLift(child: _metric(tr('Memory'), stats.memoryLabel, Icons.storage, Colors.purple, stats.agentReachable ? stats.memoryPercent : null)),
                      HoverLift(child: _metric(tr('Disk'), stats.diskLabel ?? '—', Icons.sd_storage_outlined, Colors.teal, stats.diskPercent)),
                      HoverLift(child: _metric(tr('Tasks today'), trf('{done} done · {failed} failed', {'done': stats.completedToday, 'failed': stats.failedToday}),
                          Icons.task_alt, AppTheme.successGreen, null)),
                    ],
                  );
                }),
                SizedBox(height: responsive.paddingMargin30),
                LayoutBuilder(builder: (context, c) {
                  final left = Column(children: [
                    _card(tr('This PC'), [
                      ValueListenableBuilder<String>(
                        valueListenable: ws.status,
                        builder: (_, s, __) => _row(tr('Server connection'), s == 'online' ? tr('Connected') : s == 'connecting' ? tr('Connecting…') : tr('Offline')),
                      ),
                      _row(tr('Active app'), stats.activeApp ?? tr('Not known yet')),
                      _row(tr('Tasks in progress'), '${stats.runningNow}'),
                      if (stats.uptimeHours != null) _row(tr('Up for'), trf('{h} hours', {'h': stats.uptimeHours!.toStringAsFixed(1)})),
                      if (stats.openApps.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Wrap(spacing: 6, runSpacing: 6, children: [for (final a in stats.openApps) Chip(label: Text(a, style: const TextStyle(fontSize: 12)), visualDensity: VisualDensity.compact)]),
                      ],
                    ]),
                    const SizedBox(height: 20),
                    _card(tr('Quick Actions'), [
                      Wrap(spacing: 10, runSpacing: 10, children: [
                        for (final q in _quick)
                          ElevatedButton.icon(
                            onPressed: () {
                              ref.read(chatViewModelProvider.notifier).sendCommand(q.$1);
                              context.go('/chat');
                            },
                            icon: Icon(q.$2, size: 16),
                            label: Text(tr(q.$1)),
                            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.secondaryBlue, foregroundColor: AppTheme.accent, elevation: 0,
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12)),
                          ),
                      ]),
                    ]),
                  ]);
                  final right = _card(tr('Recent tasks'), [
                    if (stats.recent.isEmpty) Text(tr('No tasks yet. Ask something in Chat Assistant.'), style: TextStyle(color: AppTheme.textLight)),
                    for (final t in stats.recent)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: AnimatedStatusIcon(kind: statusKindOf(taskStatusLabel(t.status)), size: 18),
                        title: Text(t.command, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: AppTheme.textDark)),
                        subtitle: Text('${tr(taskStatusLabel(t.status))} · ${_clock(t.createdAt)}', style: TextStyle(color: AppTheme.textLight, fontSize: 11)),
                        onTap: () => context.go('/history'),
                      ),
                    Align(alignment: AlignmentDirectional.centerEnd, child: TextButton(onPressed: () => context.go('/history'), child: Text(tr('See all')))),
                  ]);
                  if (c.maxWidth < 900) return Column(children: [left, const SizedBox(height: 20), right]);
                  return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(flex: 3, child: left),
                    const SizedBox(width: 20),
                    Expanded(flex: 2, child: right),
                  ]);
                }),
              ],
            ]),
          ),
        ),
      ),
    );
  }

  static String _clock(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20), border: Border.all(color: color)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.circle, size: 10, color: color),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.bold)),
        ]),
      );

  Widget _banner(IconData icon, String text, Color color) => Container(
        margin: const EdgeInsets.only(bottom: 20),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10), border: Border.all(color: color.withValues(alpha: 0.5))),
        child: Row(children: [Icon(icon, color: color), const SizedBox(width: 10), Expanded(child: Text(text, style: TextStyle(color: AppTheme.textDark)))]),
      );

  Widget _card(String title, List<Widget> children) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: AppTheme.textDark)),
          const SizedBox(height: 14),
          ...children,
        ]),
      );

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(color: AppTheme.textLight, fontSize: 13))),
          Flexible(child: Text(value, textAlign: TextAlign.end, style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w600, fontSize: 13))),
        ]),
      );

  Widget _metric(String title, String value, IconData icon, Color color, double? progress) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.textDark)),
              Text(title, style: TextStyle(fontSize: 11, color: AppTheme.textLight)),
              if (progress != null) ...[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress.clamp(0.0, 1.0),
                    minHeight: 4,
                    backgroundColor: AppTheme.borderGrey,
                    valueColor: AlwaysStoppedAnimation(progress > 0.85 ? Colors.red : progress > 0.65 ? Colors.orange : color),
                  ),
                ),
              ],
            ]),
          ),
        ]),
      );
}
