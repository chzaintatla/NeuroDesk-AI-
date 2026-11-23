import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:neurodesk/features/remote_desktop/presentation/controllers/remote_desktop_controller.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_gestures.dart';

/// The PC's screen, live. Its shape is kept; pinch zooms it on the phone only. While the live video is not up (a slow or blocked
/// network) the latest small picture is shown instead (the controller asks for them), so there is something to see and use.
class RemoteScreenViewer extends ConsumerStatefulWidget {
  const RemoteScreenViewer({super.key, required this.deviceId});
  final int deviceId;

  @override
  ConsumerState<RemoteScreenViewer> createState() => RemoteScreenViewerState();
}

class RemoteScreenViewerState extends ConsumerState<RemoteScreenViewer> {
  var _view = const ViewTransform(viewport: Size.zero, aspect: 16 / 9);
  late final RemoteDesktopController _controller = ref.read(remoteDesktopProvider(widget.deviceId).notifier);
  late final _gestures = GestureInterpreter(
    emit: (e) => _controller.input(e),
    mode: () => ref.read(remoteDesktopProvider(widget.deviceId)).pointer,
    dragLock: () => ref.read(remoteDesktopProvider(widget.deviceId)).dragLock,
    view: () => _view,
    setView: _set,
    onHold: HapticFeedback.mediumImpact,
  );

  @override
  void initState() {
    super.initState();
    _controller.cursor.addListener(_follow);
  }

  @override
  void dispose() {
    _controller.cursor.removeListener(_follow);
    _gestures.dispose();
    super.dispose();
  }

  void _set(ViewTransform v) {
    if (mounted) setState(() => _view = v);
  }

  void _follow() {
    if (!mounted || _view.scale <= 1.01) return;
    final at = _controller.cursor.value;
    if (at != null && ref.read(remoteDesktopProvider(widget.deviceId)).pointer == PointerMode.touchpad) _set(_view.following(at));
  }

  void zoomBy(double factor) {
    final centre = _view.viewport.center(Offset.zero);
    _set(_view.zoomed(factor, centre, centre));
  }

  @override
  Widget build(BuildContext context) {
    final provider = remoteDesktopProvider(widget.deviceId);
    // only what changes the picture: not the once-a-second numbers
    final s = ref.watch(provider.select((s) => (aspect: s.aspect, video: s.video, secure: s.secureScreen, trouble: s.videoTrouble)));
    return LayoutBuilder(builder: (context, box) {
      final size = box.biggest;
      if (size != _view.viewport || s.aspect != _view.aspect) {
        _view = ViewTransform(viewport: size, aspect: s.aspect, scale: _view.scale, pan: _view.pan).clamped();
      }
      final rect = _view.rect;
      final video = _controller.buildVideo();
      return Listener(
        key: const ValueKey('rd_surface'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _gestures.down(e.pointer, e.localPosition),
        onPointerMove: (e) => _gestures.move(e.pointer, e.localPosition),
        onPointerUp: (e) => _gestures.up(e.pointer, e.localPosition),
        onPointerCancel: (_) => _gestures.cancel(),
        child: ValueListenableBuilder<Uint8List?>(
          valueListenable: _controller.snapshot,
          builder: (context, snap, _) => ClipRect(
            child: Stack(children: [
              const Positioned.fill(child: ColoredBox(color: Colors.black)),
              if (video != null) Positioned.fromRect(rect: rect, child: IgnorePointer(child: RepaintBoundary(child: video))),
              // no live video yet: the latest small picture
              if (video == null && snap != null)
                Positioned.fromRect(rect: rect, child: IgnorePointer(child: Image.memory(snap, gaplessPlayback: true, fit: BoxFit.fill, filterQuality: FilterQuality.low))),
              if (video == null && snap != null)
                Positioned(
                  right: 8,
                  top: 8,
                  child: IgnorePointer(
                    child: Container(
                      key: const ValueKey('rd_low_bandwidth'),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                      child: Text(tr('Low-bandwidth view'), style: const TextStyle(color: Colors.white, fontSize: 12)),
                    ),
                  ),
                ),
              if (!s.video && snap == null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const CircularProgressIndicator(color: Colors.white70),
                      const SizedBox(height: 14),
                      Text(
                        tr(s.trouble
                            ? 'The video cannot get through this network. Still trying. Another network may work, or the server needs a TURN relay.'
                            : 'Connecting the video…'),
                        key: const ValueKey('rd_video_status'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ]),
                  ),
                ),
              if (s.secure)
                Center(
                  child: Container(
                    margin: const EdgeInsets.all(20),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: const Color(0xE6111827), borderRadius: BorderRadius.circular(12)),
                    child: Text(
                      tr('Windows is showing a protected screen (for example an administrator prompt). Someone at the PC has to answer it.'),
                      key: const ValueKey('rd_secure'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              if (_view.scale > 1.01)
                Positioned(
                  left: 8,
                  top: 8,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                      child: Text('${_view.scale.toStringAsFixed(1)}×', style: const TextStyle(color: Colors.white, fontSize: 12)),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      );
    });
  }
}
