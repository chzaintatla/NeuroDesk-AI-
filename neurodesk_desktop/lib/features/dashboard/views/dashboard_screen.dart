import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../viewmodels/dashboard_viewmodel.dart';
import '../../agent/viewmodels/agent_provider.dart';
import '../../chat/viewmodels/chat_viewmodel.dart';

Future<void> _confirmStop(BuildContext context, WidgetRef ref) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Emergency Stop'),
      content: const Text(
        'This cancels every queued/running command for this device and stops '
        'the agent from accepting new work until you resume it. Continue?',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Stop Now', style: TextStyle(color: Colors.red)),
        ),
      ],
    ),
  );
  if (confirmed == true) {
    await ref.read(agentProvider.notifier).emergencyStop();
  }
}

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );
    final agentState = ref.watch(agentProvider);
    final statsAsync = ref.watch(dashboardViewModelProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SingleChildScrollView(
        padding: EdgeInsets.all(responsive.paddingMargin30),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: staggerList([
            // Header
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'NeuroDesk AI Dashboard',
                      style: TextStyle(
                        fontSize: responsive.fontTitle * 0.5,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.textDark,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Desktop agent running — ready to execute commands.',
                      style: TextStyle(fontSize: responsive.baseFontSize, color: AppTheme.textLight),
                    ),
                  ],
                ),
                // Agent status badge + Emergency Stop
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: agentState.isRunning
                            ? AppTheme.successGreen.withOpacity(0.1)
                            : Colors.red.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: agentState.isRunning ? AppTheme.successGreen : Colors.red,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            agentState.isRunning ? Icons.circle : Icons.circle_outlined,
                            size: 10,
                            color: agentState.isRunning ? AppTheme.successGreen : Colors.red,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            agentState.isRunning
                                ? 'Agent Running (:${agentState.port})'
                                : 'Agent Stopped',
                            style: TextStyle(
                              color: agentState.isRunning ? AppTheme.successGreen : Colors.red,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    if (agentState.stopped)
                      ElevatedButton.icon(
                        onPressed: () => ref.read(agentProvider.notifier).resumeAgent(),
                        icon: const Icon(Icons.play_arrow, size: 16),
                        label: const Text('Resume Agent'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppTheme.successGreen,
                          foregroundColor: Colors.white,
                        ),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: () => _confirmStop(context, ref),
                        icon: const Icon(Icons.stop_circle_outlined, size: 16, color: Colors.red),
                        label: const Text('Emergency Stop', style: TextStyle(color: Colors.red)),
                        style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.red)),
                      ),
                  ],
                ),
              ],
            ),
            SizedBox(height: responsive.paddingMargin30),

            // Metrics Row
            statsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, __) => const SizedBox.shrink(),
              data: (stats) => LayoutBuilder(
                builder: (context, constraints) {
                  final cols = constraints.maxWidth > 900 ? 4 : constraints.maxWidth > 600 ? 2 : 1;
                  return GridView.count(
                    crossAxisCount: cols,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 2.5,
                    children: [
                      FadeSlideIn.stagger(index: 1, child: HoverLift(child: _metricCard('CPU Usage', stats.cpuUsage, Icons.memory, AppTheme.primaryBlue))),
                      FadeSlideIn.stagger(index: 2, child: HoverLift(child: _metricCard('Memory', stats.memoryUsage, Icons.storage, Colors.purple))),
                      FadeSlideIn.stagger(index: 3, child: HoverLift(child: _metricCard('Agent Status', agentState.isRunning ? 'Running' : 'Stopped',
                          Icons.bolt, agentState.isRunning ? AppTheme.successGreen : Colors.red))),
                      FadeSlideIn.stagger(index: 4, child: HoverLift(child: _metricCard('WS Connected', agentState.deviceId != null ? 'Yes' : 'No',
                          Icons.wifi, agentState.deviceId != null ? AppTheme.successGreen : Colors.orange))),
                    ],
                  );
                },
              ),
            ),

            SizedBox(height: responsive.paddingMargin30),

            // Quick test commands
            responsive.screenWidth > 1000
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 3, child: FadeSlideIn(delay: const Duration(milliseconds: 350), child: _quickActions(context, ref))),
                      SizedBox(width: responsive.paddingMargin30),
                      Expanded(flex: 2, child: FadeSlideIn(delay: const Duration(milliseconds: 450), child: _systemOverview(ref, responsive))),
                    ],
                  )
                : Column(children: [
                    FadeSlideIn(delay: const Duration(milliseconds: 350), child: _quickActions(context, ref)),
                    SizedBox(height: responsive.paddingMargin30),
                    FadeSlideIn(delay: const Duration(milliseconds: 450), child: _systemOverview(ref, responsive)),
                  ]),
          ]),
        ),
      ),
    );
  }

  Widget _metricCard(String title, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderGrey),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(value,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.textDark)),
                Text(title, style: const TextStyle(fontSize: 11, color: AppTheme.textLight)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _quickActions(BuildContext context, WidgetRef ref) {
    final actions = [
      ('Open Chrome', Icons.web, 'Open Chrome browser'),
      ('Open VS Code', Icons.code, 'Open Visual Studio Code'),
      ('Read Emails', Icons.email, 'Open Outlook email client'),
      ('System Info', Icons.info_outline, 'Get-ComputerInfo | Select-Object WindowsProductName, TotalPhysicalMemory'),
      ('List Files', Icons.folder_open, r'Get-ChildItem $env:USERPROFILE\Desktop | Select-Object Name'),
      ('Task Manager', Icons.task_alt, 'Start-Process taskmgr'),
    ];

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderGrey),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Quick Actions', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: actions.map((a) {
              return ElevatedButton.icon(
                onPressed: () {
                  ref.read(chatViewModelProvider.notifier).sendCommand(a.$1);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Running: ${a.$1}'), duration: const Duration(seconds: 2)),
                  );
                },
                icon: Icon(a.$2, size: 16),
                label: Text(a.$1),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.secondaryBlue,
                  foregroundColor: AppTheme.primaryBlue,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _systemOverview(WidgetRef ref, ResponsiveLayout responsive) {
    final statsAsync = ref.watch(dashboardViewModelProvider);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderGrey),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('System Overview', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              TextButton(
                onPressed: () => ref.read(dashboardViewModelProvider.notifier).refresh(),
                child: const Text('Refresh', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 16),
          statsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, __) => const Text('Could not load system stats'),
            data: (stats) => Column(
              children: [
                _progressRow('CPU Usage', stats.cpuUsage, stats.cpuPercent),
                const SizedBox(height: 16),
                _progressRow('Memory', stats.memoryUsage, stats.memoryPercent),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _progressRow(String label, String value, double progress) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: progress.clamp(0.0, 1.0),
            backgroundColor: AppTheme.borderGrey,
            valueColor: AlwaysStoppedAnimation<Color>(
              progress > 0.8 ? Colors.red : progress > 0.6 ? Colors.orange : AppTheme.primaryBlue,
            ),
          ),
        ),
      ],
    );
  }
}
