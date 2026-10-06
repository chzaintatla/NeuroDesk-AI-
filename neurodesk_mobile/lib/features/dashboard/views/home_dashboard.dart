import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart' show isDarkTheme;
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/notifications_screen.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/desktop_pairing_screen.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/dashboard/viewmodels/dashboard_viewmodel.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/history/views/history_screen.dart' show statusLook;
import 'package:neurodesk/features/history/views/task_detail_screen.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/tools/views/apps_screen.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';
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
        TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Stop Now', style: TextStyle(color: Colors.red))),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;

  try {
    await apiClient.post('/devices/$deviceId/stop');
    if (context.mounted) showStatusSnackBar(context, 'Emergency stop sent to your desktop agent.');
  } catch (e) {
    if (context.mounted) showStatusSnackBar(context, 'Could not send the stop. Check your connection.', kind: StatusKind.failed);
  }
}

String _ago(String createdAt) {
  final d = DateTime.tryParse(createdAt.endsWith('Z') ? createdAt : '${createdAt}Z')?.toLocal();
  if (d == null) return '';
  final diff = DateTime.now().difference(d);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24) return '${diff.inHours} hour${diff.inHours == 1 ? '' : 's'} ago';
  return '${diff.inDays} day${diff.inDays == 1 ? '' : 's'} ago';
}

class _Tile {
  final String label;
  final IconData icon;
  final List<Color> colors;
  final void Function(BuildContext, WidgetRef) onTap;
  const _Tile(this.label, this.icon, this.colors, this.onTap);
}

class HomeDashboard extends ConsumerStatefulWidget {
  const HomeDashboard({super.key});

  @override
  ConsumerState<HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends ConsumerState<HomeDashboard> {
  final _askController = TextEditingController();

  @override
  void dispose() {
    _askController.dispose();
    super.dispose();
  }

  void _ask() {
    final text = _askController.text.trim();
    if (text.isEmpty) return;
    FocusScope.of(context).unfocus();
    _askController.clear();
    ref.read(chatViewModelProvider.notifier).sendToDesktop(text);
    ref.read(mainTabProvider.notifier).go(MainTab.chat);
  }

  void _openDesktopSheet(BuildContext context, int? deviceId, bool connected, String name, String os) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
              const SizedBox(height: 18),
              Row(children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: AppTheme.primaryBlue.withOpacity(0.12), borderRadius: BorderRadius.circular(14)),
                  child: const Icon(Icons.desktop_windows, color: AppTheme.primaryBlue, size: 28),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                    Text('$os · ${connected ? 'Connected' : 'Not connected'}', style: TextStyle(color: connected ? AppTheme.successGreen : Colors.red, fontWeight: FontWeight.w600)),
                  ]),
                ),
              ]),
              const SizedBox(height: 20),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DesktopPairingScreen()));
                },
                icon: const Icon(Icons.devices),
                label: const Text('My Devices'),
              ),
              const SizedBox(height: 10),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const QRScannerScreen()));
                },
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan QR to pair'),
              ),
              if (deviceId != null) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50), foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _confirmEmergencyStop(context, deviceId);
                  },
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('Emergency Stop'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDarkTheme(context);
    ref.listen(webSocketServiceProvider, (previous, next) {
      next.messages.listen((event) {
        ref.read(dashboardViewModelProvider.notifier).refresh();
        ref.read(historyViewModelProvider.notifier).refresh();
      });
    });

    final profile = ref.watch(profileViewModelProvider).value;
    final devicesState = ref.watch(deviceViewModelProvider);
    final historyState = ref.watch(historyViewModelProvider);
    final wsConnected = ref.watch(webSocketServiceProvider).isConnected;
    final habitSuggestion = ref.watch(habitSuggestionProvider);
    final unread = ref.watch(unreadNotificationsProvider);

    final devices = devicesState.value ?? const [];
    final deviceName = devices.isNotEmpty ? devices.first.deviceName : 'No device';
    final deviceOs = devices.isNotEmpty ? devices.first.os : '-';
    final deviceId = devices.isNotEmpty ? devices.first.id : null;

    final hour = DateTime.now().hour;
    final greeting = hour < 12 ? 'Good Morning' : hour < 18 ? 'Good Afternoon' : 'Good Evening';
    final first = (profile?.name.split(' ').first ?? '').trim();

    final tiles = <_Tile>[
      _Tile('Automate', Icons.auto_awesome, const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)], (c, r) => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const SchedulesScreen()))),
      _Tile('Web Research', Icons.language, const [Color(0xFF38BDF8), Color(0xFF2563EB)], (c, r) => r.read(mainTabProvider.notifier).go(MainTab.chat)),
      _Tile('File Management', Icons.folder_rounded, const [Color(0xFF34D399), Color(0xFF059669)], (c, r) => r.read(mainTabProvider.notifier).go(MainTab.tools)),
      _Tile('App Control', Icons.apps_rounded, const [Color(0xFFFBBF24), Color(0xFFF97316)], (c, r) => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const AppsScreen()))),
      _Tile('System Tasks', Icons.settings_rounded, const [Color(0xFFF472B6), Color(0xFFDB2777)], (c, r) => r.read(mainTabProvider.notifier).go(MainTab.tools)),
      _Tile('Custom Tasks', Icons.tune_rounded, const [Color(0xFF2DD4BF), Color(0xFF0D9488)], (c, r) => r.read(mainTabProvider.notifier).go(MainTab.chat)),
    ];

    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset('assets/images/home_bg.png', fit: BoxFit.cover),
        if (dark) Container(color: const Color(0xF2090820)), // the artwork is light; in dark mode it shows through only faintly
        SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: () async {
              ref.read(dashboardViewModelProvider.notifier).refresh();
              ref.read(deviceViewModelProvider.notifier).refresh();
              ref.read(historyViewModelProvider.notifier).refresh();
            },
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(22, 18, 22, 96),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: staggerList([
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('$greeting 👋${first.isEmpty ? '' : '\n$first'}', style: TextStyle(fontSize: 30, height: 1.15, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                            const SizedBox(height: 6),
                            Text('Ready to automate your day?', style: TextStyle(fontSize: 15.5, color: AppTheme.textLight)),
                            const SizedBox(height: 10),
                            GestureDetector(
                              onTap: () => _openDesktopSheet(context, deviceId, wsConnected, deviceName, deviceOs),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(color: (wsConnected ? AppTheme.successGreen : Colors.red).withOpacity(0.14), borderRadius: BorderRadius.circular(20)),
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  Icon(Icons.circle, size: 9, color: wsConnected ? AppTheme.successGreen : Colors.red),
                                  const SizedBox(width: 6),
                                  Flexible(child: Text(wsConnected ? '$deviceName connected' : 'PC not connected', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: wsConnected ? AppTheme.successGreen : Colors.red))),
                                  const SizedBox(width: 4),
                                  Icon(Icons.keyboard_arrow_down, size: 16, color: AppTheme.textLight),
                                ]),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            decoration: BoxDecoration(color: AppTheme.surface.withOpacity(0.85), shape: BoxShape.circle, border: Border.all(color: AppTheme.border)),
                            child: IconButton(
                              icon: const Icon(Icons.notifications_none_rounded, size: 26),
                              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsScreen())),
                            ),
                          ),
                          Positioned(
                            top: -2,
                            right: -2,
                            child: AnimatedScale(
                              scale: unread > 0 ? 1 : 0,
                              duration: kAnimFast,
                              curve: Curves.easeOutBack,
                              child: Container(
                                constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(9)),
                                child: Text(unread > 9 ? '9+' : '$unread', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  Container(
                    padding: const EdgeInsets.fromLTRB(18, 6, 8, 6),
                    decoration: BoxDecoration(
                      color: AppTheme.surface.withOpacity(0.9),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppTheme.border),
                      boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withOpacity(0.12), blurRadius: 20, offset: const Offset(0, 8))],
                    ),
                    child: Row(children: [
                      Icon(Icons.search, color: AppTheme.textLight),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _askController,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _ask(),
                          style: TextStyle(color: AppTheme.textDark),
                          decoration: InputDecoration(
                            hintText: 'Ask anything...',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding: EdgeInsets.zero,
                            hintStyle: TextStyle(color: AppTheme.textLight),
                          ),
                        ),
                      ),
                      PressScale(
                        child: GestureDetector(
                          onTap: _ask,
                          child: Container(
                            width: 46,
                            height: 46,
                            decoration: const BoxDecoration(gradient: AppTheme.brandGradient, shape: BoxShape.circle),
                            child: const Icon(Icons.arrow_forward, color: Colors.white),
                          ),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 22),
                  GridView.count(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisCount: 3,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    childAspectRatio: 0.88,
                    children: [
                      for (var i = 0; i < tiles.length; i++)
                        FadeSlideIn.stagger(
                          index: i,
                          child: PressScale(
                            child: Material(
                              color: AppTheme.surface.withOpacity(dark ? 0.82 : 0.78),
                              borderRadius: BorderRadius.circular(20),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(20),
                                onTap: () => tiles[i].onTap(context, ref),
                                child: Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), border: Border.all(color: AppTheme.border)),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Container(
                                        width: 52,
                                        height: 52,
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(colors: tiles[i].colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
                                          borderRadius: BorderRadius.circular(16),
                                          boxShadow: [BoxShadow(color: tiles[i].colors.last.withOpacity(0.4), blurRadius: 12, offset: const Offset(0, 5))],
                                        ),
                                        child: Icon(tiles[i].icon, color: Colors.white, size: 28),
                                      ),
                                      const SizedBox(height: 10),
                                      Text(tiles[i].label, textAlign: TextAlign.center, maxLines: 2, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppTheme.textDark, height: 1.2)),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 26),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Recent Tasks', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                      GestureDetector(
                        onTap: () => ref.read(mainTabProvider.notifier).go(MainTab.history),
                        child: Row(children: [
                          Text('See all', style: TextStyle(color: dark ? const Color(0xFFB9A6FF) : AppTheme.primaryBlue, fontWeight: FontWeight.w700)),
                          Icon(Icons.chevron_right, size: 18, color: dark ? const Color(0xFFB9A6FF) : AppTheme.primaryBlue),
                        ]),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    decoration: BoxDecoration(color: AppTheme.surface.withOpacity(0.88), borderRadius: BorderRadius.circular(20), border: Border.all(color: AppTheme.border)),
                    child: historyState.when(
                      loading: () => const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
                      error: (e, s) => Padding(padding: const EdgeInsets.all(20), child: Center(child: Text('Could not load tasks', style: TextStyle(color: AppTheme.textLight)))),
                      data: (commands) {
                        if (commands.isEmpty) {
                          return Padding(padding: const EdgeInsets.all(24), child: Center(child: Text('No recent tasks yet.', style: TextStyle(color: AppTheme.textLight))));
                        }
                        final recent = commands.take(3).toList();
                        return Column(children: [
                          for (var i = 0; i < recent.length; i++) ...[
                            _TaskRow(command: recent[i], deviceId: deviceId),
                            if (i < recent.length - 1) Divider(height: 1, color: AppTheme.border),
                          ],
                        ]);
                      },
                    ),
                  ),
                  const SizedBox(height: 22),
                  habitSuggestion.when(
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => const SizedBox.shrink(),
                    data: (habit) {
                      if (habit == null) return const SizedBox.shrink();
                      return Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(color: AppTheme.primaryBlue.withOpacity(dark ? 0.2 : 0.1), borderRadius: BorderRadius.circular(18)),
                        child: Row(children: [
                          const Icon(Icons.psychology, color: AppTheme.primaryBlue, size: 30),
                          const SizedBox(width: 12),
                          Expanded(child: Text('You usually $habit at this time.', style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w700, fontSize: 14))),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed: deviceId == null
                                ? null
                                : () {
                                    ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, habit);
                                    showStatusSnackBar(context, 'Sent to your PC.');
                                  },
                            style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12)),
                            child: const Text('Do it'),
                          ),
                        ]),
                      );
                    },
                  ),
                ]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TaskRow extends ConsumerWidget {
  final CommandModel command;
  final int? deviceId;
  const _TaskRow({required this.command, required this.deviceId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = statusLook(command.status);
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(command: command))),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        child: Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: look.color.withOpacity(0.16), borderRadius: BorderRadius.circular(13)),
            child: Icon(look.icon, color: look.color, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(command.command, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppTheme.textDark, height: 1.25)),
              const SizedBox(height: 2),
              Text('${look.label} · ${_ago(command.createdAt)}', style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
            ]),
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, color: AppTheme.textLight),
            onSelected: (v) {
              if (v == 'details') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(command: command)));
              } else if (v == 'again' && deviceId != null) {
                ref.read(historyViewModelProvider.notifier).sendCommand(deviceId!, command.command);
                showStatusSnackBar(context, 'Sent to your PC.');
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'details', child: Text('View details')),
              if (deviceId != null) const PopupMenuItem(value: 'again', child: Text('Run again')),
            ],
          ),
        ]),
      ),
    );
  }
}
