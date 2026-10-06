import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/dashboard/views/notifications_screen.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/desktop_pairing_screen.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/dashboard/viewmodels/dashboard_viewmodel.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/core/network/websocket_service.dart';

Future<void> _confirmEmergencyStop(BuildContext context, int deviceId) async {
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
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Stop Now', style: TextStyle(color: Colors.red)),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  if (!context.mounted) return;

  try {
    await apiClient.post('/devices/$deviceId/stop');
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Emergency stop sent to desktop agent.')),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to send stop: $e')),
      );
    }
  }
}

class HomeDashboard extends ConsumerWidget {
  const HomeDashboard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Listen for WebSocket messages to refresh the state automatically
    ref.listen(webSocketServiceProvider, (previous, next) {
      next.messages.listen((event) {
        ref.read(dashboardViewModelProvider.notifier).refresh();
        ref.read(historyViewModelProvider.notifier).refresh();
      });
    });

    final statsState = ref.watch(dashboardViewModelProvider);
    final profileState = ref.watch(profileViewModelProvider);
    final devicesState = ref.watch(deviceViewModelProvider);
    final historyState = ref.watch(historyViewModelProvider);
    final wsConnected = ref.watch(webSocketServiceProvider).isConnected;
    final habitSuggestion = ref.watch(habitSuggestionProvider);

    // Get primary device
    final deviceName = devicesState.maybeWhen(
      data: (devices) => devices.isNotEmpty ? devices.first.deviceName : 'No Device',
      orElse: () => 'Loading...',
    );
    final deviceOs = devicesState.maybeWhen(
      data: (devices) => devices.isNotEmpty ? devices.first.os : '-',
      orElse: () => '',
    );
    final deviceId = devicesState.maybeWhen(
      data: (devices) => devices.isNotEmpty ? devices.first.id : null,
      orElse: () => null,
    );

    return SafeArea(
      child: RefreshIndicator(
        onRefresh: () async {
          ref.read(dashboardViewModelProvider.notifier).refresh();
          ref.read(deviceViewModelProvider.notifier).refresh();
          ref.read(historyViewModelProvider.notifier).refresh();
        },
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: staggerList([
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                profileState.when(
                  loading: () => const CircularProgressIndicator(),
                  error: (e, s) => const Text('Hello 👋'),
                  data: (user) => Expanded(
                    child: Text(
                      "${DateTime.now().hour < 12 ? "Good Morning" : DateTime.now().hour < 18 ? "Good Afternoon" : "Good Evening"}, ${user?.name.split(' ').first ?? 'User'} 👋",
                      style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 24),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                Stack(
                  alignment: Alignment.topRight,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.notifications_none, size: 28),
                      onPressed: () {
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsScreen()));
                      },
                    ),
                    Builder(builder: (context) {
                      final unread = ref.watch(unreadNotificationsProvider);
                      return AnimatedScale(
                        scale: unread > 0 ? 1 : 0,
                        duration: kAnimFast,
                        curve: Curves.easeOutBack,
                        child: Container(
                          margin: const EdgeInsets.only(top: 6, right: 6),
                          constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(9)),
                          child: Text(unread > 9 ? '9+' : '$unread', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                        ),
                      );
                    }),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Desktop Status', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: wsConnected ? AppTheme.successGreen.withOpacity(0.1) : Colors.red.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          children: [
                            Icon(wsConnected ? Icons.check_circle : Icons.error, color: wsConnected ? AppTheme.successGreen : Colors.red, size: 14),
                            const SizedBox(width: 4),
                            Text(wsConnected ? 'Connected' : 'Disconnected', style: TextStyle(color: wsConnected ? AppTheme.successGreen : Colors.red, fontSize: 12, fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      const Icon(Icons.desktop_windows, size: 60, color: AppTheme.primaryBlue),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(deviceName, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
                            const SizedBox(height: 4),
                            Text(deviceOs, style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 14)),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const DesktopPairingScreen()),
                          ),
                          icon: const Icon(Icons.devices, size: 18),
                          label: const Text('My Devices'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const QRScannerScreen()),
                          ),
                          icon: const Icon(Icons.qr_code_scanner, size: 18),
                          label: const Text('Scan QR'),
                        ),
                      ),
                    ],
                  ),
                  if (deviceId != null) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => _confirmEmergencyStop(context, deviceId),
                        icon: const Icon(Icons.stop_circle_outlined, size: 18, color: Colors.red),
                        label: const Text('Emergency Stop', style: TextStyle(color: Colors.red)),
                        style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.red)),
                      ),
                    ),
                  ],
                  // Stats removed to match mockup
                ],
              ),
            ),
            const SizedBox(height: 32),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Recent Tasks', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
                TextButton(
                  onPressed: () {},
                  child: const Text('View All', style: TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: historyState.when(
                loading: () => const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
                error: (e, s) => Padding(padding: const EdgeInsets.all(16), child: Center(child: Text('Error: $e', style: const TextStyle(color: Colors.red)))),
                data: (commands) {
                  if (commands.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.all(24.0),
                      child: Center(child: Text('No recent tasks.')),
                    );
                  }
                  
                  // Take top 3 tasks
                  final recentTasks = commands.take(3).toList();
                  return Column(
                    children: [
                      for (int i = 0; i < recentTasks.length; i++) ...[
                        FadeSlideIn.stagger(
                          index: i,
                          offset: const Offset(24, 0),
                          child: _buildTaskItem(
                            recentTasks[i].command,
                            recentTasks[i].formattedTime,
                            recentTasks[i].status == 'completed' ? Icons.check_circle : (recentTasks[i].status == 'failed' || recentTasks[i].status == 'cancelled' || recentTasks[i].status == 'denied') ? Icons.error_outline : Icons.access_time,
                            recentTasks[i].status == 'completed' ? AppTheme.successGreen : (recentTasks[i].status == 'failed' || recentTasks[i].status == 'cancelled' || recentTasks[i].status == 'denied') ? Colors.red : Colors.orange,
                          ),
                        ),
                        if (i < recentTasks.length - 1)
                          const Divider(height: 1, color: Color(0xFFE2E8F0)),
                      ]
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 32),
            Text('Quick Actions', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 18)),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _buildQuickAction('Open Chrome', Icons.web, Colors.orange, () {
                  if (deviceId != null) {
                    ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, "Open Chrome");
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Command sent!')));
                  }
                }),
                _buildQuickAction('Read Emails', Icons.email, Colors.blue, () {
                  if (deviceId != null) {
                    ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, "Read Emails");
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Command sent!')));
                  }
                }),
                _buildQuickAction('Open VS Code', Icons.code, AppTheme.primaryBlue, () {
                  if (deviceId != null) {
                    ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, "Open VS Code");
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Command sent!')));
                  }
                }),
                _buildQuickAction('Shutdown PC', Icons.power_settings_new, Colors.red, () {
                  if (deviceId != null) {
                    ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, "Shutdown PC");
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Command sent!')));
                  }
                }),
              ],
            ),
            const SizedBox(height: 32),
            habitSuggestion.when(
              loading: () => const SizedBox.shrink(),
              error: (_, __) => const SizedBox.shrink(),
              data: (habit) {
                if (habit == null) return const SizedBox.shrink();
                return Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF3E8FF),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('AI Suggestion', style: TextStyle(fontSize: 12, color: Color(0xFF7E22CE), fontWeight: FontWeight.bold)),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                            child: const Icon(Icons.psychology, color: Color(0xFF7E22CE)),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Text(
                              'You usually $habit at this time.',
                              style: const TextStyle(color: Color(0xFF4C1D95), fontWeight: FontWeight.bold, fontSize: 14),
                            ),
                          ),
                          ElevatedButton(
                            onPressed: () {
                              if (deviceId != null) {
                                ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, habit);
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Command sent!')));
                              }
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF7E22CE),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                            ),
                            child: const Text('Do It'),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 32),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _buildStatBox(BuildContext context, String title, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        children: [
          Icon(icon, color: color),
          const SizedBox(height: 8),
          Text(title, style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 12)),
          Text(value, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 16)),
        ],
      ),
    );
  }

  Widget _buildTaskItem(String title, String time, IconData icon, Color iconColor) {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Row(
        children: [
          Icon(icon, color: iconColor, size: 24),
          const SizedBox(width: 16),
          Expanded(child: Text(title, style: const TextStyle(fontSize: 16, color: AppTheme.textDark, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis)),
          Text(time, style: const TextStyle(color: AppTheme.textLight, fontSize: 14)),
        ],
      ),
    );
  }

  Widget _buildQuickAction(String title, IconData icon, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.05),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Icon(icon, color: color, size: 32),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: 72,
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: AppTheme.textDark, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
