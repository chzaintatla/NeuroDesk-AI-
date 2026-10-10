import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:neurodesk/core/i18n.dart';

/// Shared motion kit for NeuroDesk AI (identical in the mobile and desktop apps).
/// Everything respects the OS "reduce motion" setting.

const Duration kAnimFast = Duration(milliseconds: 200);
const Duration kAnimMedium = Duration(milliseconds: 450);
const Duration kAnimSlow = Duration(milliseconds: 700);
const Curve kAnimCurve = Curves.easeOutCubic;

bool _reduceMotion(BuildContext context) => MediaQuery.maybeOf(context)?.disableAnimations ?? false;

/// Fades a child in while sliding it up (or from any [offset]). Use [FadeSlideIn.stagger]
/// for list items / form fields so they cascade in one after another.
class FadeSlideIn extends StatefulWidget {
  final Widget child;
  final Duration delay;
  final Duration duration;
  final Offset offset;
  final Curve curve;

  const FadeSlideIn({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = kAnimMedium,
    this.offset = const Offset(0, 24),
    this.curve = kAnimCurve,
  });

  /// Delay grows with [index] (capped, so long lists don't make users wait).
  factory FadeSlideIn.stagger({
    Key? key,
    required int index,
    required Widget child,
    Duration step = const Duration(milliseconds: 70),
    Offset offset = const Offset(0, 24),
  }) {
    return FadeSlideIn(
      key: key,
      delay: step * math.min(index, 10),
      offset: offset,
      child: child,
    );
  }

  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: widget.duration);
  late final CurvedAnimation _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (_reduceMotion(context)) {
      _controller.value = 1;
    } else if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      Future.delayed(widget.delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _curved,
      child: widget.child,
      builder: (context, child) => Opacity(
        opacity: _curved.value.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(widget.offset.dx * (1 - _curved.value), widget.offset.dy * (1 - _curved.value)),
          child: child,
        ),
      ),
    );
  }
}

/// Pops a child in with a springy scale (logos, icons, success states).
class ScaleIn extends StatelessWidget {
  final Widget child;
  final Duration delay;
  final Duration duration;

  const ScaleIn({super.key, required this.child, this.delay = Duration.zero, this.duration = kAnimSlow});

  @override
  Widget build(BuildContext context) {
    return FadeSlideInScale(delay: delay, duration: duration, child: child);
  }
}

class FadeSlideInScale extends StatefulWidget {
  final Widget child;
  final Duration delay;
  final Duration duration;
  const FadeSlideInScale({super.key, required this.child, required this.delay, required this.duration});

  @override
  State<FadeSlideInScale> createState() => _FadeSlideInScaleState();
}

class _FadeSlideInScaleState extends State<FadeSlideInScale> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: widget.duration);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (_reduceMotion(context)) {
      _c.value = 1;
    } else {
      Future.delayed(widget.delay, () {
        if (mounted) _c.forward();
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = CurvedAnimation(parent: _c, curve: Curves.elasticOut);
    final fade = CurvedAnimation(parent: _c, curve: const Interval(0, 0.4, curve: Curves.easeOut));
    return FadeTransition(opacity: fade, child: ScaleTransition(scale: scale, child: widget.child));
  }
}

/// Gentle endless up/down float.
class Floating extends StatefulWidget {
  final Widget child;
  final double distance;
  final Duration period;
  const Floating({super.key, required this.child, this.distance = 8, this.period = const Duration(seconds: 3)});

  @override
  State<Floating> createState() => _FloatingState();
}

class _FloatingState extends State<Floating> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: widget.period);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started && !_reduceMotion(context)) {
      _started = true;
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, math.sin(_c.value * math.pi) * -widget.distance),
        child: child,
      ),
    );
  }
}

/// A soft breathing glow behind its child (status dots, the logo).
class PulseGlow extends StatefulWidget {
  final Widget child;
  final Color color;
  final double radius;
  const PulseGlow({super.key, required this.child, required this.color, this.radius = 36});

  @override
  State<PulseGlow> createState() => _PulseGlowState();
}

class _PulseGlowState extends State<PulseGlow> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started && !_reduceMotion(context)) {
      _started = true;
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: widget.color.withValues(alpha: 0.18 + 0.22 * _c.value),
              blurRadius: widget.radius * (0.8 + 0.6 * _c.value),
              spreadRadius: 2 + 6 * _c.value,
            ),
          ],
        ),
        child: child,
      ),
    );
  }
}

/// Shrinks slightly while pressed. Wraps buttons/cards without taking over their taps.
class PressScale extends StatefulWidget {
  final Widget child;
  final double scale;
  const PressScale({super.key, required this.child, this.scale = 0.96});

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => setState(() => _down = true),
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Lifts and brightens on mouse hover (desktop cards and tiles).
class HoverLift extends StatefulWidget {
  final Widget child;
  final double lift;
  const HoverLift({super.key, required this.child, this.lift = 4});

  @override
  State<HoverLift> createState() => _HoverLiftState();
}

class _HoverLiftState extends State<HoverLift> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: kAnimFast,
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(0, _hover ? -widget.lift : 0, 0),
        child: widget.child,
      ),
    );
  }
}

/// Three bouncing dots: "the AI is thinking".
class TypingDots extends StatefulWidget {
  final Color color;
  final double size;
  const TypingDots({super.key, this.color = const Color(0xFF6B7280), this.size = 8});

  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(3, (i) {
          final t = (_c.value - i * 0.18) % 1.0;
          final bounce = t < 0.4 ? math.sin(t / 0.4 * math.pi) : 0.0;
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: widget.size * 0.25),
            child: Transform.translate(
              offset: Offset(0, -widget.size * 0.9 * bounce),
              child: Container(
                width: widget.size,
                height: widget.size,
                decoration: BoxDecoration(
                  color: widget.color.withValues(alpha: 0.45 + 0.55 * bounce),
                  shape: BoxShape.circle,
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

/// Slowly drifting colour blobs behind a screen. Put it first in a [Stack].
class AnimatedBackdrop extends StatefulWidget {
  final List<Color> colors;
  final Color? base;
  const AnimatedBackdrop({super.key, this.colors = const [Color(0xFF0052FF), Color(0xFF7C3AED), Color(0xFF06B6D4)], this.base});

  @override
  State<AnimatedBackdrop> createState() => _AnimatedBackdropState();
}

class _AnimatedBackdropState extends State<AnimatedBackdrop> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 14));
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started && !_reduceMotion(context)) {
      _started = true;
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => CustomPaint(
          painter: _BlobPainter(_c.value, widget.colors, widget.base),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _BlobPainter extends CustomPainter {
  final double t;
  final List<Color> colors;
  final Color? base;
  _BlobPainter(this.t, this.colors, this.base);

  @override
  void paint(Canvas canvas, Size size) {
    if (base != null) canvas.drawRect(Offset.zero & size, Paint()..color = base!);
    final shortest = math.min(size.width, size.height);
    for (var i = 0; i < colors.length; i++) {
      final phase = t * 2 * math.pi + i * 2.1;
      final cx = size.width * (0.5 + 0.38 * math.cos(phase + i));
      final cy = size.height * (0.5 + 0.38 * math.sin(phase * 0.8 + i * 1.7));
      final radius = shortest * (0.45 + 0.1 * math.sin(phase));
      final paint = Paint()
        ..shader = RadialGradient(colors: [colors[i].withValues(alpha: 0.22), colors[i].withValues(alpha: 0)])
            .createShader(Rect.fromCircle(center: Offset(cx, cy), radius: radius));
      canvas.drawCircle(Offset(cx, cy), radius, paint);
    }
  }

  @override
  bool shouldRepaint(_BlobPainter old) => old.t != t;
}

/// Counts a number up from zero (stat cards).
class CountUp extends StatelessWidget {
  final num value;
  final TextStyle? style;
  final String suffix;
  final int decimals;
  const CountUp({super.key, required this.value, this.style, this.suffix = '', this.decimals = 0});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: value.toDouble()),
      duration: kAnimSlow,
      curve: kAnimCurve,
      builder: (context, v, _) => Text('${v.toStringAsFixed(decimals)}$suffix', style: style),
    );
  }
}

/// Page transition for every route: fade + slight rise + tiny scale.
class NeuroPageTransitionsBuilder extends PageTransitionsBuilder {
  const NeuroPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    if (_reduceMotion(context)) return child;
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 0.04), end: Offset.zero).animate(curved),
        child: ScaleTransition(scale: Tween<double>(begin: 0.98, end: 1).animate(curved), child: child),
      ),
    );
  }
}

const PageTransitionsTheme kNeuroPageTransitions = PageTransitionsTheme(builders: {
  TargetPlatform.android: NeuroPageTransitionsBuilder(),
  TargetPlatform.iOS: NeuroPageTransitionsBuilder(),
  TargetPlatform.windows: NeuroPageTransitionsBuilder(),
  TargetPlatform.macOS: NeuroPageTransitionsBuilder(),
  TargetPlatform.linux: NeuroPageTransitionsBuilder(),
});

/// Wraps each child in a staggered [FadeSlideIn] so a column cascades in.
/// Spacers and anything that must stay a direct child of the Column (`SizedBox` without a
/// child, `Expanded`/`Flexible`/`Spacer`, `Positioned`) are left alone: wrapping those
/// breaks Flutter's layout (ParentData) and doesn't add delay.
List<Widget> staggerList(List<Widget> children, {int start = 0, Duration step = const Duration(milliseconds: 70)}) {
  var i = start;
  return [
    for (final w in children)
      if ((w is SizedBox && w.child == null) || w is Flexible || w is Spacer || w is Positioned)
        w
      else
        FadeSlideIn.stagger(index: i++, step: step, child: w),
  ];
}

// ---------------------------------------------------------------------------
// Loading / success / failed states
// ---------------------------------------------------------------------------

enum StatusKind { loading, success, failed }

/// Maps a task/command status string from the backend to a [StatusKind].
StatusKind statusKindOf(String? status) {
  switch ((status ?? '').toLowerCase()) {
    case 'completed':
    case 'success':
    case 'done':
      return StatusKind.success;
    case 'failed':
    case 'error':
    case 'cancelled':
    case 'canceled':
    case 'interrupted':
    case 'denied':
      return StatusKind.failed;
    default:
      return StatusKind.loading; // pending, running, queued, waiting...
  }
}

/// Spinner while loading; a ring that draws itself and then a check (success) or
/// cross (failed) with a springy pop. Re-animates whenever [kind] changes.
class AnimatedStatusIcon extends StatefulWidget {
  final StatusKind kind;
  final double size;
  final Color? color;
  const AnimatedStatusIcon({super.key, required this.kind, this.size = 24, this.color});

  @override
  State<AnimatedStatusIcon> createState() => _AnimatedStatusIconState();
}

class _AnimatedStatusIconState extends State<AnimatedStatusIcon> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 700));

  static const _green = Color(0xFF1EC971);
  static const _red = Color(0xFFEF4444);
  static const _blue = Color(0xFF0052FF);

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void didUpdateWidget(AnimatedStatusIcon old) {
    super.didUpdateWidget(old);
    if (old.kind != widget.kind) _run();
  }

  void _run() {
    if (widget.kind == StatusKind.loading) {
      _c.stop();
    } else {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.kind == StatusKind.loading) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: Padding(
          padding: EdgeInsets.all(widget.size * 0.12),
          child: CircularProgressIndicator(strokeWidth: math.max(2, widget.size / 10), color: widget.color ?? _blue),
        ),
      );
    }
    final color = widget.color ?? (widget.kind == StatusKind.success ? _green : _red);
    final reduce = _reduceMotion(context);
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = reduce ? 1.0 : _c.value;
        final pop = reduce ? 1.0 : 0.6 + 0.4 * Curves.elasticOut.transform(math.min(1, t * 1.2));
        var dx = 0.0;
        if (widget.kind == StatusKind.failed && !reduce) dx = math.sin(t * math.pi * 6) * (1 - t) * widget.size * 0.18;
        return Transform.translate(
          offset: Offset(dx, 0),
          child: Transform.scale(
            scale: pop,
            child: CustomPaint(
              size: Size.square(widget.size),
              painter: _StatusPainter(t, widget.kind == StatusKind.success, color),
            ),
          ),
        );
      },
    );
  }
}

class _StatusPainter extends CustomPainter {
  final double t;
  final bool success;
  final Color color;
  _StatusPainter(this.t, this.success, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = math.max(2.0, size.width / 11);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final rect = Offset(stroke / 2, stroke / 2) & Size(size.width - stroke, size.height - stroke);

    final ringT = Curves.easeOut.transform((t / 0.55).clamp(0.0, 1.0));
    canvas.drawArc(rect, -math.pi / 2, 2 * math.pi * ringT, false, paint);
    canvas.drawCircle(rect.center, rect.width / 2, Paint()..color = color.withValues(alpha: 0.12 * ringT));

    final glyphT = Curves.easeOut.transform(((t - 0.45) / 0.55).clamp(0.0, 1.0));
    if (glyphT <= 0) return;
    final w = size.width, h = size.height;
    final strokes = success
        ? [Path()..moveTo(w * 0.29, h * 0.53)..lineTo(w * 0.44, h * 0.67)..lineTo(w * 0.72, h * 0.37)]
        : [Path()..moveTo(w * 0.34, h * 0.34)..lineTo(w * 0.66, h * 0.66), Path()..moveTo(w * 0.66, h * 0.34)..lineTo(w * 0.34, h * 0.66)];
    for (final path in strokes) {
      for (final metric in path.computeMetrics()) {
        canvas.drawPath(metric.extractPath(0, metric.length * glyphT), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_StatusPainter old) => old.t != t || old.color != color || old.success != success;
}

/// Shakes horizontally each time [trigger] increases (wrong password / wrong code).
class Shake extends StatefulWidget {
  final Widget child;
  final int trigger;
  const Shake({super.key, required this.child, required this.trigger});

  @override
  State<Shake> createState() => _ShakeState();
}

class _ShakeState extends State<Shake> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 500));

  @override
  void didUpdateWidget(Shake old) {
    super.didUpdateWidget(old);
    if (widget.trigger > old.trigger && !_reduceMotion(context)) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => Transform.translate(
        offset: Offset(math.sin(_c.value * math.pi * 6) * 10 * (1 - _c.value), 0),
        child: child,
      ),
    );
  }
}

/// Floating snackbar with an animated check / cross / spinner.
void showStatusSnackBar(BuildContext context, String message, {StatusKind kind = StatusKind.success}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: Duration(seconds: kind == StatusKind.failed ? 5 : 3),
      content: Row(
        children: [
          Container(
            decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
            child: AnimatedStatusIcon(kind: kind, size: 26),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(tr(message))),
        ],
      ),
    ),
  );
}
