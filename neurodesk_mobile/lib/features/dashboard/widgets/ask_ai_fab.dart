import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neurodesk/core/i18n.dart';

const _fabGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [Color(0xFF7C3AED), Color(0xFF4F46E5), Color(0xFF06B6D4)],
);

/// Home's "Ask AI" button: a gradient squircle that breathes, shrinks to the
/// icon while scrolling down, and morphs into the full screen when tapped.
class AskAiFab extends StatefulWidget {
  const AskAiFab({super.key, required this.extended, required this.onOpen, this.unread = false});

  final bool extended;
  final bool unread;

  /// Called once the morph covers the screen; switch to Chat here.
  final VoidCallback onOpen;

  @override
  State<AskAiFab> createState() => _AskAiFabState();
}

class _AskAiFabState extends State<AskAiFab> with TickerProviderStateMixin {
  late final _breath = AnimationController(vsync: this, duration: const Duration(milliseconds: 2500));
  late final _sparkle = AnimationController(vsync: this, duration: const Duration(seconds: 4));
  bool _pressed = false;
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      _breath.stop();
      _sparkle.stop();
    } else if (!_breath.isAnimating) {
      _breath.repeat(reverse: true);
      _sparkle.repeat();
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    _sparkle.dispose();
    super.dispose();
  }

  void _open() {
    HapticFeedback.lightImpact();
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || _reduceMotion) return widget.onOpen();
    final from = box.localToGlobal(Offset.zero) & box.size;
    _MorphOverlay.show(context, from, widget.onOpen);
  }

  @override
  Widget build(BuildContext context) {
    final extended = widget.extended;
    return Semantics(
      button: true,
      label: tr('Ask AI'),
      child: GestureDetector(
        onTapDown: (_) {
          HapticFeedback.selectionClick();
          setState(() => _pressed = true);
        },
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: _open,
        child: AnimatedScale(
          scale: _pressed ? 0.92 : 1,
          duration: const Duration(milliseconds: 120),
          curve: _pressed ? Curves.easeOut : Curves.easeOutBack,
          child: AnimatedBuilder(
            animation: Listenable.merge([_breath, _sparkle]),
            builder: (_, _) {
              final glow = 0.45 + 0.20 * Curves.easeInOut.transform(_breath.value);
              // Sparkle twinkles in the first ~0.6s of every 4s cycle.
              final s = _sparkle.value < 0.15 ? math.sin(math.pi * _sparkle.value / 0.15) : 0.0;
              return Stack(clipBehavior: Clip.none, children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOutBack,
                  width: extended ? 120 : 60,
                  height: 60,
                  decoration: BoxDecoration(
                    gradient: _fabGradient,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [BoxShadow(color: const Color(0xFF7C3AED).withValues(alpha: glow), blurRadius: 28, offset: const Offset(0, 10))],
                  ),
                  // Glossy top highlight. (A top-only Border can't be combined with
                  // borderRadius: Flutter throws while painting and the icon vanishes.)
                  foregroundDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x59FFFFFF), Color(0x00FFFFFF)],
                      stops: [0, 0.06],
                    ),
                  ),
                  child: ClipRect(
                    child: OverflowBox(
                      minWidth: 0,
                      maxWidth: double.infinity,
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
                        CustomPaint(size: const Size.square(26), painter: AiChatIconPainter(sparkle: s)),
                        AnimatedSize(
                          duration: const Duration(milliseconds: 250),
                          curve: Curves.easeOut,
                          child: extended
                              ? Padding(
                                  padding: const EdgeInsets.only(left: 8),
                                  child: Text(tr('Ask AI'), maxLines: 1, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
                                )
                              : const SizedBox.shrink(),
                        ),
                      ]),
                    ),
                  ),
                ),
                if (widget.unread)
                  Positioned(
                    top: -3,
                    right: -3,
                    child: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: const Color(0xFF22D3EE),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: [BoxShadow(color: const Color(0xFF22D3EE).withValues(alpha: glow), blurRadius: 8)],
                      ),
                    ),
                  ),
              ]);
            },
          ),
        ),
      ),
    );
  }
}

/// Rounded chat bubble with a 4-point sparkle at the top-right, 2px rounded stroke.
class AiChatIconPainter extends CustomPainter {
  AiChatIconPainter({required this.sparkle, this.color = Colors.white, this.strokeWidth = 2});
  final double sparkle; // 0..1 twinkle
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 24;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Bubble with a gap at the top-right where the sparkle sits, and a tail at bottom-left.
    final bubble = Path()
      ..moveTo(14 * u, 4 * u)
      ..lineTo(7 * u, 4 * u)
      ..arcToPoint(Offset(3 * u, 8 * u), radius: Radius.circular(4 * u), clockwise: false)
      ..lineTo(3 * u, 14 * u)
      ..arcToPoint(Offset(7 * u, 18 * u), radius: Radius.circular(4 * u), clockwise: false)
      ..lineTo(8 * u, 18 * u)
      ..lineTo(8 * u, 21 * u)
      ..lineTo(12 * u, 18 * u)
      ..lineTo(17 * u, 18 * u)
      ..arcToPoint(Offset(21 * u, 14 * u), radius: Radius.circular(4 * u), clockwise: false)
      ..lineTo(21 * u, 11 * u);
    canvas.drawPath(bubble, stroke);

    // Two "robot eyes" inside the bubble.
    final fill = Paint()..color = color;
    canvas.drawCircle(Offset(9 * u, 11 * u), 1.3 * u, fill);
    canvas.drawCircle(Offset(15 * u, 11 * u), 1.3 * u, fill);

    // 4-point sparkle, grows and rotates slightly when it twinkles.
    final r = (3.2 + 1.2 * sparkle) * u;
    canvas.save();
    canvas.translate(19.5 * u, 4.5 * u);
    canvas.rotate(sparkle * math.pi / 8);
    final star = Path()
      ..moveTo(0, -r)
      ..quadraticBezierTo(0, 0, r, 0)
      ..quadraticBezierTo(0, 0, 0, r)
      ..quadraticBezierTo(0, 0, -r, 0)
      ..quadraticBezierTo(0, 0, 0, -r)
      ..close();
    canvas.drawPath(star, fill);
    canvas.restore();
  }

  @override
  bool shouldRepaint(AiChatIconPainter old) => old.sparkle != sparkle || old.color != color || old.strokeWidth != strokeWidth;
}

/// Container-transform style morph: the button's gradient grows from its
/// rect to the full screen (350ms), the destination is shown underneath,
/// then the overlay fades away.
class _MorphOverlay {
  static void show(BuildContext context, Rect from, VoidCallback onCovered) {
    final overlay = Overlay.of(context);
    final controller = AnimationController(vsync: overlay, duration: const Duration(milliseconds: 350));
    final fade = AnimationController(vsync: overlay, duration: const Duration(milliseconds: 180), value: 1);
    final bg = Theme.of(context).scaffoldBackgroundColor;
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (ctx) {
        final screen = Offset.zero & MediaQuery.sizeOf(ctx);
        final t = CurvedAnimation(parent: controller, curve: Curves.easeInOutCubic);
        return IgnorePointer(
          child: AnimatedBuilder(
            animation: Listenable.merge([t, fade]),
            builder: (_, _) {
              final rect = Rect.lerp(from, screen, t.value)!;
              return Opacity(
                opacity: fade.value,
                child: Stack(children: [
                  Positioned.fromRect(
                    rect: rect,
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20 * (1 - t.value)),
                        gradient: _fabGradient,
                      ),
                      // Gradient gives way to the screen colour as it fills.
                      foregroundDecoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20 * (1 - t.value)),
                        color: bg.withValues(alpha: Curves.easeIn.transform(t.value)),
                      ),
                    ),
                  ),
                ]),
              );
            },
          ),
        );
      },
    );
    overlay.insert(entry);
    controller.forward().then((_) async {
      onCovered();
      await fade.reverse();
      entry.remove();
      controller.dispose();
      fade.dispose();
    });
  }
}

/// The Ask AI button's icon (chat bubble with robot eyes and a sparkle) at icon size, in [color] or the
/// surrounding icon colour; the sparkle twinkles once when [active] turns on.
class AiChatIcon extends StatelessWidget {
  const AiChatIcon({super.key, this.color, this.size = 24, this.active = false});
  final Color? color;
  final double size;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = color ?? IconTheme.of(context).color ?? Colors.white;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: active ? 1 : 0),
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutBack,
      builder: (_, v, _) => CustomPaint(size: Size.square(size), painter: AiChatIconPainter(sparkle: v.clamp(0, 1), color: c, strokeWidth: size / 12)),
    );
  }
}
