import 'dart:ui' show ImageFilter;
import 'package:neurodesk/core/widgets/approval_card.dart';
import 'package:flutter/material.dart';
import 'package:neurodesk/features/dashboard/widgets/app_drawer.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/dashboard/widgets/emergency_stop.dart';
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
import 'package:neurodesk/features/history/views/history_screen.dart' show statusLook, openTask;
import 'package:neurodesk/features/tools/views/create_task_screen.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/tools/views/apps_screen.dart';
import 'package:neurodesk/features/files/pc_files_screen.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/dashboard/widgets/ask_ai_fab.dart';

String _ago(String createdAt) {
  final d = DateTime.tryParse(createdAt.endsWith('Z') ? createdAt : '${createdAt}Z')?.toLocal();
  if (d == null) return '';
  final diff = DateTime.now().difference(d);
  if (lang == 'ur') return ago(diff);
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
  bool _fabExtended = true; // pill while idle or scrolling up, icon-only while scrolling down
  bool _habitDismissed = false;

  bool _onScroll(ScrollNotification n) {
    bool? extended;
    if (n is UserScrollNotification) {
      extended = n.direction != ScrollDirection.reverse; // idle or forward (up)
    }
    if (extended != null && extended != _fabExtended) setState(() => _fabExtended = extended!);
    return false;
  }

  void _openDesktopSheet(BuildContext context, int? deviceId, PcStatus pc, String name, String os) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 5,
                  decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
                    child: const Icon(Icons.desktop_windows, color: AppTheme.primaryBlue, size: 28),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr(name),
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppTheme.textDark),
                        ),
                        Text(
                          '$os · ${pc.label}',
                          style: TextStyle(color: pc.color, fontWeight: FontWeight.w600),
                        ),
                        if (pc.locked) Text(tr('Unlock the PC to run tasks; they wait until then.'), style: TextStyle(color: AppTheme.textLight, fontSize: 12.5)),
                        if (pc.lastSeenText.isNotEmpty) Text(tr(pc.lastSeenText), style: TextStyle(color: AppTheme.textLight, fontSize: 12.5)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DesktopPairingScreen()));
                },
                icon: const Icon(Icons.devices),
                label: Text(tr('My Devices')),
              ),
              const SizedBox(height: 10),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const QRScannerScreen()));
                },
                icon: const Icon(Icons.qr_code_scanner),
                label: Text(tr('Scan QR to pair')),
              ),
              if (deviceId != null) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                    foregroundColor: Colors.red,
                    side: const BorderSide(color: Colors.red),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    confirmEmergencyStop(context, deviceId);
                  },
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: Text(tr('Emergency Stop')),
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
        ref.read(historyViewModelProvider.notifier).refresh();
      });
    });

    final profile = ref.watch(profileViewModelProvider).value;
    final devicesState = ref.watch(deviceViewModelProvider);
    final historyState = ref.watch(historyViewModelProvider);
    final pc = ref.watch(pcStatusProvider); // the PC itself, not this phone's connection
    final habitSuggestion = ref.watch(habitSuggestionProvider);
    final unread = ref.watch(unreadNotificationsProvider);

    final devices = devicesState.value ?? const [];
    final deviceName = devices.isNotEmpty ? devices.first.deviceName : 'No device';
    final deviceOs = devices.isNotEmpty ? devices.first.os : '-';
    final deviceId = devices.isNotEmpty ? devices.first.id : null;

    final hour = DateTime.now().hour;
    final greeting = hour < 12
        ? 'Good Morning'
        : hour < 18
        ? 'Good Afternoon'
        : 'Good Evening';
    final first = (profile?.name.split(' ').first ?? '').trim();

    final tiles = <_Tile>[
      _Tile('Automate', Icons.auto_awesome, const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)], (c, r) => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const SchedulesScreen()))),
      // Starts browser automation in the chat: the PC lists its browsers and profiles as choice cards there, and every
      // command after that ("search …", "close the YouTube tab", "full screen") drives the PC's browser, not this phone.
      _Tile('Browser', Icons.language, const [Color(0xFF38BDF8), Color(0xFF2563EB)], (c, r) {
        r.read(mainTabProvider.notifier).go(MainTab.chat);
        r.read(chatViewModelProvider.notifier).sendToDesktop('browser automation');
      }),
      _Tile('File Management', Icons.folder_rounded, const [Color(0xFF34D399), Color(0xFF059669)], (c, r) => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const PcFilesScreen()))),
      _Tile('App Control', Icons.apps_rounded, const [Color(0xFFFBBF24), Color(0xFFF97316)], (c, r) => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const AppsScreen()))),
      _Tile('System Tasks', Icons.settings_rounded, const [Color(0xFFF472B6), Color(0xFFDB2777)], (c, r) => r.read(mainTabProvider.notifier).go(MainTab.tools)),
      _Tile('Custom Tasks', Icons.tune_rounded, const [Color(0xFF2DD4BF), Color(0xFF0D9488)], (c, r) => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const CreateTaskScreen()))),
    ];

    return Stack(
      fit: StackFit.expand,
      children: [
        const _HomeBackground(), // outside the scroll view, so it stays put
        SafeArea(
          bottom: false,
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: RefreshIndicator(
              onRefresh: () async {
                ref.read(deviceViewModelProvider.notifier).refresh();
                ref.read(historyViewModelProvider.notifier).refresh();
              },
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 16 + 60 + 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: staggerList([
                    Row(
                      children: [
                        Builder(
                          builder: (context) => Container(
                            decoration: BoxDecoration(
                              color: AppTheme.surface.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppTheme.border),
                            ),
                            child: IconButton(tooltip: tr('Menu'), icon: const Icon(Icons.menu_rounded, size: 26), onPressed: () => SideMenu.of(context).open()),
                          ),
                        ),
                        const Spacer(),
                        const PendingApprovalsButton(),
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Container(
                              decoration: BoxDecoration(
                                color: AppTheme.surface.withValues(alpha: 0.85),
                                shape: BoxShape.circle,
                                border: Border.all(color: AppTheme.border),
                              ),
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
                                  child: Text(
                                    badgeCount(unread),
                                    style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${tr(greeting)} 👋${first.isEmpty ? '' : '\n$first'}',
                                style: TextStyle(fontSize: 30, height: 1.15, fontWeight: FontWeight.w800, color: AppTheme.textDark),
                              ),
                              const SizedBox(height: 6),
                              Text(tr('Ready to automate your day?'), style: TextStyle(fontSize: 15.5, color: AppTheme.textLight)),
                              const SizedBox(height: 10),
                              GestureDetector(
                                onTap: () => _openDesktopSheet(context, deviceId, pc, deviceName, deviceOs),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(color: pc.color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.circle, size: 9, color: pc.color),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          tr(deviceId == null ? 'No PC paired' : '$deviceName · ${pc.label}'),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: pc.color),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(Icons.keyboard_arrow_down, size: 16, color: AppTheme.textLight),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    if (!_habitDismissed)
                      habitSuggestion.when(
                        loading: () => const SizedBox.shrink(),
                        error: (_, _) => const SizedBox.shrink(),
                        data: (habit) => habit == null
                            ? const SizedBox.shrink()
                            : Padding(
                                padding: const EdgeInsets.only(bottom: 24),
                                child: _SuggestionCard(
                                  text: 'You usually $habit at this time.',
                                  onDismiss: () => setState(() => _habitDismissed = true),
                                  onDoIt: deviceId == null
                                      ? null
                                      : () {
                                          ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, habit);
                                          showStatusSnackBar(context, tr('Sent to your PC.'));
                                        },
                                ),
                              ),
                      ),
                    GridView.count(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisCount: 3,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 14,
                      childAspectRatio: MediaQuery.sizeOf(context).width < 360 ? 0.7 : 0.88, // taller tiles on narrow phones
                      children: [
                        for (var i = 0; i < tiles.length; i++)
                          FadeSlideIn.stagger(
                            index: i,
                            child: PressScale(
                              child: Material(
                                color: AppTheme.surface.withValues(alpha: dark ? 0.82 : 0.78),
                                borderRadius: BorderRadius.circular(20),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(20),
                                  onTap: () => tiles[i].onTap(context, ref),
                                  child: Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(color: AppTheme.border),
                                    ),
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Container(
                                          width: 52,
                                          height: 52,
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(colors: tiles[i].colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
                                            borderRadius: BorderRadius.circular(16),
                                            boxShadow: [BoxShadow(color: tiles[i].colors.last.withValues(alpha: 0.4), blurRadius: 12, offset: const Offset(0, 5))],
                                          ),
                                          child: Icon(tiles[i].icon, color: Colors.white, size: 28),
                                        ),
                                        const SizedBox(height: 10),
                                        Text(
                                          tr(tiles[i].label),
                                          textAlign: TextAlign.center,
                                          maxLines: 2,
                                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppTheme.textDark, height: 1.2),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          tr('Recent Tasks'),
                          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: AppTheme.textDark),
                        ),
                        GestureDetector(
                          onTap: () => ref.read(mainTabProvider.notifier).go(MainTab.history),
                          child: Row(
                            children: [
                              Text(
                                tr('See all'),
                                style: TextStyle(color: dark ? const Color(0xFFB9A6FF) : AppTheme.primaryBlue, fontWeight: FontWeight.w700),
                              ),
                              Icon(Icons.chevron_right, size: 18, color: dark ? const Color(0xFFB9A6FF) : AppTheme.primaryBlue),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _Glass(
                      child: historyState.when(
                        loading: () => const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                        error: (e, s) => Padding(
                          padding: const EdgeInsets.all(20),
                          child: Center(
                            child: Text(tr('Could not load tasks'), style: TextStyle(color: AppTheme.textLight)),
                          ),
                        ),
                        data: (commands) {
                          if (commands.isEmpty) {
                            return Padding(
                              padding: const EdgeInsets.all(24),
                              child: Center(
                                child: Text(tr('No recent tasks yet.'), style: TextStyle(color: AppTheme.textLight)),
                              ),
                            );
                          }
                          final recent = commands.take(3).toList();
                          return Column(
                            children: [
                              for (var i = 0; i < recent.length; i++) ...[_TaskRow(command: recent[i], deviceId: deviceId), if (i < recent.length - 1) Divider(height: 1, color: AppTheme.border)],
                            ],
                          );
                        },
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: 16, // Home's body ends at the navigation bar
          child: AskAiFab(extended: _fabExtended, onOpen: () => ref.read(mainTabProvider.notifier).go(MainTab.chat)),
        ),
      ],
    );
  }
}

/// White glass card: 85% fill, 16px backdrop blur, 1px #E0E7FF border.
class _Glass extends StatelessWidget {
  const _Glass({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = isDarkTheme(context);
    final radius = BorderRadius.circular(20);
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          decoration: BoxDecoration(
            color: (dark ? const Color(0xFF17153B) : Colors.white).withValues(alpha: 0.85),
            borderRadius: radius,
            border: Border.all(color: dark ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF)),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Gradient-border glass card for the habit suggestion.
class _SuggestionCard extends StatelessWidget {
  const _SuggestionCard({required this.text, required this.onDismiss, required this.onDoIt});
  final String text;
  final VoidCallback onDismiss;
  final VoidCallback? onDoIt;

  @override
  Widget build(BuildContext context) {
    final dark = isDarkTheme(context);
    return Container(
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF22D3EE)]),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16.5),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            color: (dark ? const Color(0xFF17153B) : Colors.white).withValues(alpha: 0.9),
            padding: const EdgeInsets.fromLTRB(14, 14, 6, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(colors: [Color(0xFFA78BFA), Color(0xFF7C3AED)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                  ),
                  child: const Icon(Icons.lightbulb_outline_rounded, color: Colors.white, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 2),
                      Text(
                        tr(text),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: dark ? AppTheme.textDark : const Color(0xFF1F2937), fontWeight: FontWeight.w600, fontSize: 14, height: 1.3),
                      ),
                      const SizedBox(height: 10),
                      Opacity(
                        opacity: onDoIt == null ? 0.5 : 1,
                        child: PressScale(
                          child: GestureDetector(
                            onTap: onDoIt,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                gradient: const LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF4F46E5)]),
                              ),
                              child: Text(
                                tr('Do it'),
                                style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: tr('Dismiss'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: onDismiss,
                  icon: Icon(Icons.close_rounded, color: AppTheme.textLight),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Code-drawn background: three-stop gradient plus three slowly drifting orbs.
class _HomeBackground extends StatefulWidget {
  const _HomeBackground();

  @override
  State<_HomeBackground> createState() => _HomeBackgroundState();
}

class _HomeBackgroundState extends State<_HomeBackground> with SingleTickerProviderStateMixin {
  late final _drift = AnimationController(vsync: this, duration: const Duration(seconds: 6)); // 12s round trip

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _drift.stop();
    } else if (!_drift.isAnimating) {
      _drift.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDarkTheme(context);
    final size = MediaQuery.sizeOf(context);
    // Radial gradients fading to transparent stand in for blurred circles:
    // the visible size is the stated size plus roughly the blur radius.
    Widget orb(Color c, double d, double blur, double opacity) => Container(
      width: d + blur * 2,
      height: d + blur * 2,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [
            c.withValues(alpha: opacity),
            c.withValues(alpha: opacity * 0.5),
            c.withValues(alpha: 0),
          ],
          stops: const [0, 0.45, 1],
        ),
      ),
    );

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark ? const [Color(0xFF0A0618), Color(0xFF140B33), Color(0xFF0B1730)] : const [Color(0xFFF5F3FF), Color(0xFFEEF2FF), Color(0xFFF0F9FF)],
          ),
        ),
        child: AnimatedBuilder(
          animation: _drift,
          builder: (_, _) {
            final o = -15 + 30 * Curves.easeInOut.transform(_drift.value);
            return Stack(
              children: [
                Positioned(right: -150 + o, top: -110 - o * 0.5, child: orb(const Color(0xFFA78BFA), 280, 90, 0.30)),
                Positioned(left: -170 - o * 0.7, top: size.height * 0.38 + o, child: orb(const Color(0xFF60A5FA), 220, 100, 0.20)),
                Positioned(right: -170 - o, bottom: -60 + o * 0.6, child: orb(const Color(0xFF67E8F9), 260, 100, 0.22)),
              ],
            );
          },
        ),
      ),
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
      onTap: () => openTask(context, command),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(color: look.color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(13)),
              child: Icon(look.icon, color: look.color, size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr(command.command),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppTheme.textDark, height: 1.25),
                  ),
                  const SizedBox(height: 2),
                  Text('${look.label} · ${_ago(command.createdAt)}', style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
                ],
              ),
            ),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert, color: AppTheme.textLight),
              onSelected: (v) {
                if (v == 'details') {
                  openTask(context, command);
                } else if (v == 'again' && deviceId != null) {
                  ref.read(historyViewModelProvider.notifier).sendCommand(deviceId!, command.command);
                  showStatusSnackBar(context, tr('Sent to your PC.'));
                }
              },
              itemBuilder: (_) => [PopupMenuItem(value: 'details', child: Text(tr('View details'))), if (deviceId != null) PopupMenuItem(value: 'again', child: Text(tr('Run again')))],
            ),
          ],
        ),
      ),
    );
  }
}
