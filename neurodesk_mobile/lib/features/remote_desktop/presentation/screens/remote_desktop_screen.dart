import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:neurodesk/features/remote_desktop/presentation/controllers/remote_desktop_controller.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/agent_activity_panel.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/connection_status.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_keyboard.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_more_controls.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_screen_viewer.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_toolbar.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_touchpad.dart';

/// The whole PC on the phone. Leaving the screen ends remote access.
class RemoteDesktopScreen extends ConsumerStatefulWidget {
  const RemoteDesktopScreen({super.key, required this.deviceId});
  final int deviceId;

  @override
  ConsumerState<RemoteDesktopScreen> createState() => _RemoteDesktopScreenState();
}

class _RemoteDesktopScreenState extends ConsumerState<RemoteDesktopScreen> with WidgetsBindingObserver {
  final _viewer = GlobalKey<RemoteScreenViewerState>();
  StreamSubscription<String>? _notices;
  bool _keyboard = false, _agent = false, _fullscreen = false, _landscape = false;

  RemoteDesktopController get _c => ref.read(remoteDesktopProvider(widget.deviceId).notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _notices = _c.notices.listen((m) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(tr(m)), duration: const Duration(seconds: 3), behavior: SnackBarBehavior.floating, margin: const EdgeInsets.fromLTRB(12, 0, 12, 64)));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.paused) _c.onAppPaused();
    if (state == AppLifecycleState.resumed) _c.onAppResumed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notices?.cancel();
    if (_fullscreen || _landscape) {
      _fullscreen = false;
      _landscape = false;
      _systemUi();
    }
    super.dispose();
  }

  /// Fullscreen hides the system bars and turns the phone sideways; rotate only turns it sideways.
  void _systemUi() {
    SystemChrome.setEnabledSystemUIMode(_fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    // the app is portrait everywhere else (main.dart)
    SystemChrome.setPreferredOrientations(
        _fullscreen || _landscape ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : [DeviceOrientation.portraitUp]);
  }

  void _setFullscreen(bool on) {
    setState(() => _fullscreen = on);
    _systemUi();
  }

  void _setLandscape(bool on) {
    setState(() => _landscape = on);
    _systemUi();
  }

  Future<void> _disconnect() async {
    final navigator = Navigator.of(context);
    if (_fullscreen) _setFullscreen(false);
    if (_landscape) _setLandscape(false);
    unawaited(_c.disconnect());
    navigator.pop();
  }

  Widget _waiting(RemoteSession s) {
    final asking = s.phase == RemotePhase.awaitingApproval;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (s.over)
            Icon(s.phase == RemotePhase.error ? Icons.error_outline_rounded : Icons.stop_screen_share_outlined, color: Colors.white70, size: 48)
          else
            const CircularProgressIndicator(color: Colors.white),
          const SizedBox(height: 16),
          Text(
            s.over ? tr(s.message ?? 'Remote access ended.') : asking ? tr('Approve the request on your PC. Check that it shows this code:') : tr('Connecting…'),
            key: const ValueKey('rd_status'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4),
          ),
          if (asking && s.code.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(s.code, key: const ValueKey('rd_code'), style: const TextStyle(color: Colors.white, fontSize: 36, fontWeight: FontWeight.w800, letterSpacing: 8)),
          ],
          const SizedBox(height: 20),
          Wrap(spacing: 10, children: [
            if (s.over) FilledButton(key: const ValueKey('rd_retry'), onPressed: () => _c.connect(), child: Text(tr('Connect again'))),
            TextButton(key: const ValueKey('rd_close'), onPressed: _disconnect, child: Text(tr(s.over ? 'Close' : 'Cancel'), style: const TextStyle(color: Colors.white))),
          ]),
        ]),
      ),
    );
  }

  Widget _confirmation(PendingConfirmation c) => Container(
        key: const ValueKey('rd_confirmation'),
        margin: const EdgeInsets.all(8),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        decoration: BoxDecoration(color: const Color(0xFF7C2D12), borderRadius: BorderRadius.circular(12)),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr(c.reason), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
          if (c.window.isNotEmpty) Text(c.window, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(key: const ValueKey('rd_confirm_no'), onPressed: () => _c.confirm(c, false), child: Text(tr('Cancel'), style: const TextStyle(color: Colors.white))),
            FilledButton(key: const ValueKey('rd_confirm_yes'), onPressed: () => _c.confirm(c, true), child: Text(tr('Do it'))),
          ]),
        ]),
      );

  /// Always in sight while the AI works or waits: the user can pause, resume or stop it without opening the panel.
  Widget _aiStrip(RemoteSession s) => Container(
        key: const ValueKey('rd_ai_strip'),
        color: s.paused ? const Color(0xFF78350F) : const Color(0xFF064E3B),
        padding: const EdgeInsets.only(left: 12),
        height: 38,
        child: Row(children: [
          Expanded(
            child: Text(
              s.paused ? tr('The AI is paused while you control the PC') : '${tr('The AI is working')}: ${s.tasks.map((t) => t.action.isEmpty ? t.title : t.action).where((t) => t.isNotEmpty).firstOrNull ?? ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
          TextButton(
            key: ValueKey(s.paused ? 'rd_strip_resume' : 'rd_strip_pause'),
            onPressed: s.paused ? _c.resumeAi : _c.pauseAi,
            child: Text(tr(s.paused ? 'Resume' : 'Pause'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
          ),
          TextButton(key: const ValueKey('rd_strip_stop'), onPressed: _c.stopAi, child: Text(tr('Stop'), style: const TextStyle(color: Color(0xFFFCA5A5), fontWeight: FontWeight.w800))),
        ]),
      );

  /// The toolbar's buttons. [rail] ('left' / 'right') gives only that half, for the side rails used when the phone is sideways.
  Widget _toolbar({String? rail}) => RemoteToolbar(
        deviceId: widget.deviceId,
        keyboard: _keyboard,
        fullscreen: _fullscreen,
        landscape: _landscape || _fullscreen,
        rail: rail,
        onRotate: _fullscreen ? null : () => _setLandscape(!_landscape),
        onZoomIn: () => _viewer.currentState?.zoomBy(1.4),
        onZoomOut: () => _viewer.currentState?.zoomBy(1 / 1.4),
        onKeyboard: () => setState(() {
          _keyboard = !_keyboard;
          if (_keyboard) _agent = false;
        }),
        onFullscreen: () => _setFullscreen(!_fullscreen),
        onAgent: () => setState(() {
          _agent = !_agent;
          if (_agent) _keyboard = false;
        }),
        onMore: () => showRemoteMoreControls(context, widget.deviceId, onZoom: (f) => _viewer.currentState?.zoomBy(f)),
      );

  /// Sideways the top bar (PC name, signal, quality, reconnect, disconnect) and the bottom bar (the buttons) are each split in two and
  /// stand down the left and right edges, so the PC's picture gets the phone's whole height and as much width as the picture can use.
  Widget _rail(String side) => Container(
        key: ValueKey('rd_rail_$side'),
        width: 56,
        color: const Color(0xFF111827),
        child: Column(children: [
          ConnectionStatusBar(deviceId: widget.deviceId, onDisconnect: _disconnect, rail: side),
          Expanded(child: SingleChildScrollView(child: _toolbar(rail: side))),
        ]),
      );

  Widget _live(RemoteSession s) => LayoutBuilder(builder: (context, box) {
        // the panels take their share of whatever height is left above the phone's keyboard
        final panel = math.min(260.0, box.maxHeight * 0.45);
        final sideways = _landscape || _fullscreen;
        final picture = Stack(children: [
          Positioned.fill(child: RemoteScreenViewer(key: _viewer, deviceId: widget.deviceId)),
          if (s.confirmations.isNotEmpty) Positioned(top: 0, left: 0, right: 0, child: _confirmation(s.confirmations.first)),
          if (_fullscreen)
            Positioned(
              top: 4,
              right: 4,
              child: IconButton(
                key: const ValueKey('rd_exit_fullscreen'),
                tooltip: tr('Exit fullscreen'),
                style: IconButton.styleFrom(backgroundColor: Colors.black54),
                onPressed: () => _setFullscreen(false),
                icon: const Icon(Icons.fullscreen_exit_rounded, color: Colors.white),
              ),
            ),
          // upright: one bar along the bottom over the picture; sideways the buttons are in the two rails instead
          if (!sideways) Positioned(left: 4, right: 4, bottom: 6, child: Center(child: _toolbar())),
        ]);
        return Column(children: [
          Expanded(child: sideways ? Row(children: [_rail('left'), Expanded(child: picture), _rail('right')]) : picture),
          if (!_agent && s.tasks.any((t) => t.status != 'failed') && (s.working || s.paused)) _aiStrip(s),
          // sideways there is no height to spare for the touchpad: the screen itself is touched
          if (s.pointer == PointerMode.touchpad && !_keyboard && !_agent && !_fullscreen && !_landscape) SizedBox(height: panel, child: RemoteTouchpad(deviceId: widget.deviceId)),
          if (_agent) SizedBox(height: panel, child: AgentActivityPanel(deviceId: widget.deviceId, onClose: () => setState(() => _agent = false))),
          if (_keyboard) RemoteKeyboard(deviceId: widget.deviceId, onClose: () => setState(() => _keyboard = false)),
        ]);
      });

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(remoteDesktopProvider(widget.deviceId));
    final live = !s.over && (s.phase == RemotePhase.active || s.phase == RemotePhase.reconnecting);
    ref.listen(remoteDesktopProvider(widget.deviceId).select((s) => s.over), (_, over) {
      if (over && (_fullscreen || _landscape)) {
        setState(() => _fullscreen = _landscape = false);
        _systemUi();
      }
    });
    return PopScope(
      // Back first leaves fullscreen / the keyboard, then the screen
      canPop: !_fullscreen && !_keyboard,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_fullscreen) {
          _setFullscreen(false);
        } else {
          setState(() => _keyboard = false);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          top: !_fullscreen,
          bottom: !_fullscreen,
          left: !_fullscreen,
          right: !_fullscreen,
          child: Column(children: [
            if (!_fullscreen && !(_landscape && live)) ConnectionStatusBar(deviceId: widget.deviceId, onDisconnect: _disconnect),
            Expanded(child: live ? _live(s) : _waiting(s)),
          ]),
        ),
      ),
    );
  }
}
