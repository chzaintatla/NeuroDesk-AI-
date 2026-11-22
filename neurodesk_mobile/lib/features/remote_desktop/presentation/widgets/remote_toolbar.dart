import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:neurodesk/features/remote_desktop/presentation/controllers/remote_desktop_controller.dart';

/// The floating toolbar: mouse, keyboard, scroll, fullscreen, screenshot, AI agent, more.
class RemoteToolbar extends ConsumerWidget {
  const RemoteToolbar({
    super.key,
    required this.deviceId,
    required this.keyboard,
    required this.fullscreen,
    required this.onKeyboard,
    required this.onFullscreen,
    required this.onAgent,
    required this.onMore,
  });

  final int deviceId;
  final bool keyboard;
  final bool fullscreen;
  final VoidCallback onKeyboard, onFullscreen, onAgent, onMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = remoteDesktopProvider(deviceId);
    final s = ref.watch(provider.select((s) => (pointer: s.pointer, working: s.working, paused: s.paused, enabled: s.controllable)));
    final c = ref.read(provider.notifier);

    Widget button(String id, IconData icon, String tip, VoidCallback onTap, {bool on = false, Color? colour}) => IconButton(
          key: ValueKey('rd_tool_$id'),
          tooltip: tr(tip),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 42, minHeight: 44),
          onPressed: s.enabled ? onTap : null,
          disabledColor: Colors.white24,
          color: colour ?? (on ? const Color(0xFF60A5FA) : Colors.white),
          icon: Icon(icon, size: 22),
        );

    final touchpad = s.pointer == PointerMode.touchpad;
    return Material(
      key: const ValueKey('rd_toolbar'),
      color: const Color(0xE6111827),
      elevation: 6,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            // the mouse button switches between pointing with the finger and the touchpad
            button('mouse', touchpad ? Icons.touch_app_rounded : Icons.mouse_rounded, touchpad ? 'Touchpad' : 'Mouse',
                () => c.setPointer(s.pointer == PointerMode.mouse ? PointerMode.touchpad : PointerMode.mouse),
                on: touchpad || s.pointer == PointerMode.mouse),
            button('keyboard', Icons.keyboard_rounded, 'Keyboard', onKeyboard, on: keyboard),
            button('scroll', Icons.swap_vert_rounded, 'Scroll',
                () => c.setPointer(s.pointer == PointerMode.scroll ? PointerMode.mouse : PointerMode.scroll),
                on: s.pointer == PointerMode.scroll),
            button('fullscreen', fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded, 'Fullscreen', onFullscreen, on: fullscreen),
            button('screenshot', Icons.photo_camera_rounded, 'Screenshot', c.screenshot),
            button('agent', Icons.smart_toy_rounded, 'AI Agent', onAgent,
                colour: s.working ? (s.paused ? Colors.amber : Colors.greenAccent) : null),
            button('more', Icons.more_horiz_rounded, 'More controls', onMore),
          ]),
        ),
      ),
    );
  }
}
