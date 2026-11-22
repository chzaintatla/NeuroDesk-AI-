import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_event.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:neurodesk/features/remote_desktop/presentation/controllers/remote_desktop_controller.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_gestures.dart';

/// A laptop-style pad: it moves the pointer from where it is, so fingers never hide what they point at.
class RemoteTouchpad extends ConsumerStatefulWidget {
  const RemoteTouchpad({super.key, required this.deviceId});
  final int deviceId;

  @override
  ConsumerState<RemoteTouchpad> createState() => _RemoteTouchpadState();
}

class _RemoteTouchpadState extends ConsumerState<RemoteTouchpad> {
  Size _size = Size.zero;
  late final RemoteDesktopController _controller = ref.read(remoteDesktopProvider(widget.deviceId).notifier);
  late final _gestures = GestureInterpreter(
    emit: (e) => _controller.input(e),
    mode: () => PointerMode.touchpad,
    dragLock: () => ref.read(remoteDesktopProvider(widget.deviceId)).dragLock,
    // one swipe across the pad's width crosses about one screen
    view: () {
      final aspect = ref.read(remoteDesktopProvider(widget.deviceId)).aspect;
      return ViewTransform(viewport: Size(_size.width, _size.width / aspect), aspect: aspect);
    },
    onHold: HapticFeedback.mediumImpact,
  );

  @override
  void dispose() {
    _gestures.dispose();
    super.dispose();
  }

  Widget _button(String label, Key key, RemoteEvent Function() event) => Expanded(
        child: TextButton(
          key: key,
          style: TextButton.styleFrom(foregroundColor: Colors.white, backgroundColor: const Color(0xFF1F2937), minimumSize: const Size(0, 42), shape: const RoundedRectangleBorder()),
          onPressed: () => _controller.input(event()),
          child: Text(tr(label), maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF0B1220),
      child: Column(children: [
        Expanded(
          child: LayoutBuilder(builder: (context, box) {
            _size = box.biggest;
            return Listener(
              key: const ValueKey('rd_touchpad'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _gestures.down(e.pointer, e.localPosition),
              onPointerMove: (e) => _gestures.move(e.pointer, e.localPosition),
              onPointerUp: (e) => _gestures.up(e.pointer, e.localPosition),
              onPointerCancel: (_) => _gestures.cancel(),
              child: const Center(child: Icon(Icons.touch_app_rounded, color: Colors.white24, size: 32)),
            );
          }),
        ),
        Row(children: [
          _button('Left click', const ValueKey('rd_pad_left'), RemoteEvent.click),
          const SizedBox(width: 2),
          _button('Middle', const ValueKey('rd_pad_middle'), () => RemoteEvent.click(button: 'middle')),
          const SizedBox(width: 2),
          _button('Right click', const ValueKey('rd_pad_right'), RemoteEvent.rightClick),
        ]),
      ]),
    );
  }
}
