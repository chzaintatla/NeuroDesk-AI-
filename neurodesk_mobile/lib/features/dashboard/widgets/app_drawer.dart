import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/auth/sign_out.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/desktop_pairing_screen.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/dashboard/views/notifications_screen.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/dashboard/widgets/emergency_stop.dart';
import 'package:neurodesk/features/profile/profile_local.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart';
import 'package:neurodesk/features/profile/views/help_screen.dart';
import 'package:neurodesk/features/profile/views/settings_screens.dart';
import 'package:neurodesk/features/tools/views/create_task_screen.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';
import 'package:neurodesk/features/tools/views/tools_screen.dart' show HabitsScreen;

/// How many schedules are switched on, for the drawer's "2 active" badge. Refetched each time the drawer opens.
final _activeSchedulesProvider = FutureProvider.autoDispose<int>((ref) async {
  final res = await apiClient.get('/schedules/');
  return (res.data as List).where((s) => s['enabled'] == true).length;
});

/// Wraps the main screen with the side menu: swipe from the left edge (when [edgeSwipe]) or call
/// `SideMenu.of(context).open()` to open it. Opening slides the menu in over a dimmed, blurred scrim while the
/// screen behind shrinks to 0.94 and shifts right with rounded corners.
class SideMenu extends StatefulWidget {
  const SideMenu({super.key, required this.child, this.edgeSwipe = true});
  final Widget child;
  final bool edgeSwipe;

  static SideMenuState of(BuildContext context) => context.findAncestorStateOfType<SideMenuState>()!;

  @override
  State<SideMenu> createState() => SideMenuState();
}

class SideMenuState extends State<SideMenu> with TickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 300));
  late final _stagger = AnimationController(vsync: this, duration: const Duration(milliseconds: 700));
  double _width = 320;

  bool get isOpen => _c.value > 0;

  void open() {
    _c.animateTo(1, curve: Curves.easeOut);
    _stagger.forward(from: 0);
  }

  Future<void> close() => _c.animateBack(0, curve: Curves.easeOut);

  /// Closes the menu, then runs [action] (navigation), so the menu fades out before the next screen arrives.
  Future<void> closeThen(VoidCallback action) async {
    await close();
    if (mounted) action();
  }

  void _drag(DragUpdateDetails d) => _c.value += d.primaryDelta! / _width;

  void _dragEnd(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    if (v > 300 || (v.abs() <= 300 && _c.value > 0.5)) {
      if (_c.value < 1) _c.animateTo(1, curve: Curves.easeOut);
      if (_stagger.value == 0) _stagger.forward(from: 0);
    } else {
      close().then((_) => _stagger.value = 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _stagger.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    _width = math.min(size.width * 0.82, 320);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final t = _c.value;
        return PopScope(
          canPop: t == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) close();
          },
          child: Stack(
            children: [
              // The screen behind: "3D push".
              Transform(
                alignment: Alignment.centerLeft,
                transform: Matrix4.identity()
                  ..translateByDouble(_width * 0.35 * t, 0, 0, 1)
                  ..scaleByDouble(1 - 0.06 * t, 1 - 0.06 * t, 1, 1),
                child: ClipRRect(borderRadius: BorderRadius.circular(28 * t), child: child),
              ),
              if (t == 0 && widget.edgeSwipe)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: 20,
                  child: GestureDetector(behavior: HitTestBehavior.translucent, onHorizontalDragStart: (_) => _stagger.value = 0, onHorizontalDragUpdate: _drag, onHorizontalDragEnd: _dragEnd),
                ),
              if (t > 0) ...[
                Positioned.fill(
                  child: GestureDetector(
                    onTap: close,
                    onHorizontalDragUpdate: _drag,
                    onHorizontalDragEnd: _dragEnd,
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 3 * t, sigmaY: 3 * t),
                      child: ColoredBox(color: Colors.black.withValues(alpha: 0.4 * t)),
                    ),
                  ),
                ),
                Positioned(
                  left: -_width * (1 - t),
                  top: 0,
                  bottom: 0,
                  width: _width,
                  child: AnnotatedRegion<SystemUiOverlayStyle>(
                    value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(statusBarColor: Colors.transparent),
                    child: GestureDetector(
                      onHorizontalDragUpdate: _drag,
                      onHorizontalDragEnd: _dragEnd,
                      child: Opacity(
                        opacity: Curves.easeOut.transform(t.clamp(0.0, 1.0)),
                        child: _MenuPanel(stagger: _stagger),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
      child: widget.child,
    );
  }
}

class _MenuPanel extends ConsumerWidget {
  const _MenuPanel({required this.stagger});
  final AnimationController stagger;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final menu = SideMenu.of(context);
    final unread = ref.watch(unreadNotificationsProvider);
    final devices = ref.watch(deviceViewModelProvider).value ?? const [];
    final schedules = ref.watch(_activeSchedulesProvider).value ?? 0;
    final pad = MediaQuery.paddingOf(context);

    void push(Widget s) => menu.closeThen(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => s)));

    var n = 0; // stagger index
    Widget anim(Widget w) {
      final i = n++;
      final a = CurvedAnimation(
        parent: stagger,
        curve: Interval(math.min(i * 30 / 700, 0.6), math.min((i * 30 + 260) / 700, 1), curve: Curves.easeOutCubic),
      );
      return FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween(begin: const Offset(-0.08, 0), end: Offset.zero).animate(a),
          child: w,
        ),
      );
    }

    Widget header(String s) => anim(
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 16, 14, 6),
        child: Text(
          tr(s).toUpperCase(),
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.1, color: NeuroColors.muted(context)),
        ),
      ),
    );

    Widget item(IconData icon, List<Color> colors, String label, VoidCallback onTap, {String? badge, String? value}) =>
        anim(_MenuRow(icon: icon, colors: colors, label: label, onTap: onTap, badge: badge, value: value));

    return ClipRRect(
      borderRadius: const BorderRadius.horizontal(right: Radius.circular(28)),
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark ? const [Color(0xFF0A0618), Color(0xFF140B33)] : const [Color(0xFFF5F3FF), Color(0xFFEEF2FF), Color(0xFFF0F9FF)],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              top: -60,
              right: -60,
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 50, sigmaY: 50),
                child: Container(
                  width: 200,
                  height: 200,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: const Color(0xFF8B5CF6).withValues(alpha: 0.25)),
                ),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(12, pad.top + 8, 12, 12),
                      children: [
                        anim(_Header(onClose: menu.close)),
                        const SizedBox(height: 14),
                        anim(_ProfileCard(onTap: () => menu.closeThen(() => ref.read(mainTabProvider.notifier).go(MainTab.profile)))),
                        header('Quick access'),
                        item(Icons.auto_awesome, NeuroColors.habits, 'Smart Habits', () => push(const HabitsScreen())),
                        item(Icons.schedule_rounded, NeuroColors.schedules, 'Schedules', () => push(const SchedulesScreen()), badge: schedules > 0 ? '$schedules ${tr('active')}' : null),
                        item(Icons.playlist_add_check_rounded, const [Color(0xFFFB7185), Color(0xFFEA580C)], 'Custom Tasks', () => push(const CreateTaskScreen())),
                        item(Icons.notifications_rounded, NeuroColors.amber, 'Notifications', () => push(const NotificationsScreen()), badge: unread <= 0 ? null : badgeCount(unread)),
                        header('Devices'),
                        item(
                          Icons.devices_rounded,
                          NeuroColors.web,
                          'My Devices',
                          () => push(const DesktopPairingScreen()),
                          value: devices.isEmpty ? null : '${devices.length} ${devices.length == 1 ? 'PC' : 'PCs'}',
                        ),
                        item(Icons.qr_code_scanner_rounded, NeuroColors.system, 'Scan QR Code', () => push(const QRScannerScreen())),
                        header('App'),
                        item(Icons.settings_rounded, const [Color(0xFFA5A3C9), Color(0xFF6D6A9C)], 'Settings', () => push(const SettingsScreen())),
                        item(Icons.help_rounded, NeuroColors.files, 'Help & Support', () => push(const HelpScreen())),
                        item(Icons.info_rounded, const [Color(0xFF94A3B8), Color(0xFF475569)], 'About', () => push(const AboutScreen()), value: 'v$appVersion'),
                        const SizedBox(height: 18),
                        anim(const _ThemeSwitch()),
                        const SizedBox(height: 10),
                        anim(
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFFDC2626),
                                side: BorderSide(color: const Color(0xFFDC2626).withValues(alpha: 0.7)),
                                visualDensity: VisualDensity.compact,
                              ),
                              onPressed: devices.isEmpty ? null : () => confirmEmergencyStop(context, devices.first.id),
                              icon: const Icon(Icons.stop_circle_outlined, size: 18),
                              label: Text(tr('Emergency Stop'), style: const TextStyle(fontWeight: FontWeight.w700)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, indent: 16, endIndent: 16, color: NeuroColors.border(context)),
                  Padding(
                    padding: EdgeInsets.fromLTRB(12, 4, 12, pad.bottom + 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => confirmSignOut(context, ref),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                            child: Row(
                              children: [
                                const Icon(Icons.logout_rounded, color: Color(0xFFEF4444), size: 22),
                                const SizedBox(width: 14),
                                Text(
                                  tr('Log out'),
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Color(0xFFEF4444)),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(left: 12),
                          child: Text('NeuroDesk AI v$appVersion', style: TextStyle(fontSize: 11, color: NeuroColors.muted(context))),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.onClose});
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        // mascot peeking in, left of the close button
        const Positioned(right: 40, top: -14, child: _PeekingRobot()),
        Align(
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset('assets/images/applogo.png', height: 36, errorBuilder: (_, _, _) => const SizedBox(width: 36)),
              const SizedBox(width: 8),
              Text(
                'NeuroDesk ',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: NeuroColors.title(context)),
              ),
              ShaderMask(
                blendMode: BlendMode.srcIn,
                shaderCallback: (r) => const LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF3B82F6)]).createShader(r),
                child: const Text('AI', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ),
        Positioned(
          right: 0,
          top: 10,
          child: Tooltip(
            message: tr('Close'),
            triggerMode: TooltipTriggerMode.longPress,
            child: GestureDetector(
              onTap: onClose,
              child: ClipOval(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: NeuroColors.glass(context),
                      border: Border.all(color: NeuroColors.border(context)),
                    ),
                    child: Icon(Icons.close_rounded, size: 18, color: NeuroColors.title(context), semanticLabel: tr('Close')),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// 60px robot floating gently and blinking every few seconds.
class _PeekingRobot extends StatefulWidget {
  const _PeekingRobot();

  @override
  State<_PeekingRobot> createState() => _PeekingRobotState();
}

class _PeekingRobotState extends State<_PeekingRobot> with SingleTickerProviderStateMixin {
  late final _blink = AnimationController(vsync: this, duration: const Duration(milliseconds: 160));
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _timer?.cancel();
    if (!MediaQuery.disableAnimationsOf(context)) {
      _timer = Timer.periodic(const Duration(milliseconds: 3800), (_) => _blink.forward(from: 0).then((_) => _blink.reverse()));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Floating(
      distance: 4,
      child: AnimatedBuilder(
        animation: _blink,
        builder: (_, child) => Transform.scale(scaleY: 1 - 0.1 * _blink.value, child: child),
        child: Image.asset('assets/images/Robot.png', height: 60, errorBuilder: (_, _, _) => const SizedBox.shrink()),
      ),
    ),
  );
}

class _ProfileCard extends ConsumerWidget {
  const _ProfileCard({required this.onTap});
  final VoidCallback onTap;

  /// "averyveryl…@gmail.com": keeps the domain visible.
  static String _middle(String s, [int max = 26]) => s.length <= max ? s : '${s.substring(0, max - 12)}…${s.substring(s.length - 11)}';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(profileViewModelProvider).value;
    final name = user?.name ?? tr('Your account');
    final devices = ref.watch(deviceViewModelProvider).value ?? const [];
    final pc = ref.watch(pcStatusProvider);
    final (Color dot, String status) = devices.isEmpty
        ? (const Color(0xFFEF4444), tr('No PC paired'))
        : pc.reachable
        ? (const Color(0xFF10B981), '${devices.first.deviceName} · ${tr(pc.label)}')
        : pc.status == 'offline' || pc.status == 'revoked'
        ? (const Color(0xFFEF4444), '${devices.first.deviceName} · ${tr(pc.label)}')
        : (const Color(0xFFF59E0B), '${devices.first.deviceName} · ${tr('Connecting…')}');
    return GlassCard(
      radius: 18,
      padding: const EdgeInsets.all(12),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(2.5),
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF22D3EE)]),
            ),
            child: AvatarView(size: 43, name: name),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: NeuroColors.title(context)),
                ),
                if ((user?.email ?? '').isNotEmpty)
                  Text(
                    _middle(user!.email),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: NeuroColors.muted(context)),
                  ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    _PulseDot(color: dot, pulse: dot == const Color(0xFF10B981)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: NeuroColors.muted(context)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, color: NeuroColors.muted(context)),
        ],
      ),
    );
  }
}

class _PulseDot extends StatefulWidget {
  const _PulseDot({required this.color, required this.pulse});
  final Color color;
  final bool pulse;

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_PulseDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.pulse && !MediaQuery.disableAnimationsOf(context)) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 14,
    height: 14,
    child: AnimatedBuilder(
      animation: _c,
      builder: (_, _) => Stack(
        alignment: Alignment.center,
        children: [
          if (widget.pulse)
            Container(
              width: 8 + 6 * _c.value,
              height: 8 + 6 * _c.value,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.color.withValues(alpha: 0.4 * (1 - _c.value)),
              ),
            ),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color),
          ),
        ],
      ),
    ),
  );
}

class _MenuRow extends StatefulWidget {
  const _MenuRow({required this.icon, required this.colors, required this.label, required this.onTap, this.badge, this.value});
  final IconData icon;
  final List<Color> colors;
  final String label;
  final VoidCallback onTap;
  final String? badge;
  final String? value;

  @override
  State<_MenuRow> createState() => _MenuRowState();
}

class _MenuRowState extends State<_MenuRow> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final purple = const Color(0xFF7C3AED);
    return AnimatedScale(
      scale: _down ? 0.98 : 1,
      duration: const Duration(milliseconds: 100),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        splashColor: purple.withValues(alpha: 0.12),
        highlightColor: purple.withValues(alpha: 0.06),
        onTap: widget.onTap,
        onHighlightChanged: (v) => setState(() => _down = v),
        child: SizedBox(
          height: 52,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                IconTile(icon: widget.icon, colors: widget.colors, size: 36),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    tr(widget.label),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.body(context)),
                  ),
                ),
                if (widget.value != null)
                  Text(
                    widget.value!,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: NeuroColors.muted(context)),
                  ),
                if (widget.badge != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0xFFEF4444), Color(0xFFEC4899)]),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      widget.badge!,
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Light / Dark / System with the sliding gradient pill.
class _ThemeSwitch extends ConsumerWidget {
  const _ThemeSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SegmentedPill<ThemeMode>(
    height: 40,
    options: const [(ThemeMode.light, '☀ Light'), (ThemeMode.dark, '☾ Dark'), (ThemeMode.system, 'System')],
    selected: ref.watch(themeModeProvider),
    onChanged: (m) => ref.read(themeModeProvider.notifier).set(m),
  );
}
