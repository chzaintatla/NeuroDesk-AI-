import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';

/// The big rounded check (or cross) with confetti bursting out of it.
class SuccessBurst extends StatefulWidget {
  final bool failed;
  final double size;
  const SuccessBurst({super.key, this.failed = false, this.size = 120});

  @override
  State<SuccessBurst> createState() => _SuccessBurstState();
}

class _SuccessBurstState extends State<SuccessBurst> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.failed ? const [Color(0xFFFB7185), Color(0xFFE11D48)] : const [Color(0xFF34D399), Color(0xFF10B981)];
    final area = widget.size * 2.2;
    return SizedBox(
      width: area,
      height: widget.size * 1.8,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (!widget.failed)
            AnimatedBuilder(animation: _c, builder: (_, _) => CustomPaint(size: Size(area, widget.size * 1.8), painter: ConfettiPainter(_c.value))),
          ScaleIn(
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
                borderRadius: BorderRadius.circular(widget.size * 0.28),
                boxShadow: [BoxShadow(color: colors.last.withValues(alpha: 0.45), blurRadius: 30, offset: const Offset(0, 12))],
              ),
              child: Icon(widget.failed ? Icons.close_rounded : Icons.check_rounded, color: Colors.white, size: widget.size * 0.62),
            ),
          ),
        ],
      ),
    );
  }
}

class ConfettiPainter extends CustomPainter {
  final double t;
  ConfettiPainter(this.t);

  static const _colors = [Color(0xFFF472B6), Color(0xFFFBBF24), Color(0xFF60A5FA), Color(0xFF34D399), Color(0xFFA78BFA), Color(0xFFFB7185)];

  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(7);
    final c = Offset(size.width / 2, size.height / 2);
    final eased = Curves.easeOutCubic.transform(t.clamp(0, 1));
    for (var i = 0; i < 26; i++) {
      final angle = rnd.nextDouble() * math.pi * 2;
      final dist = size.height * 0.4 + rnd.nextDouble() * size.height * 0.28;
      final p = c + Offset(math.cos(angle), math.sin(angle)) * dist * eased + Offset(0, 14 * t * t);
      final paint = Paint()..color = _colors[i % _colors.length].withValues(alpha: (1 - t * 0.35).clamp(0, 1));
      canvas.save();
      canvas.translate(p.dx, p.dy);
      canvas.rotate(angle + t * 3);
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 8 + rnd.nextDouble() * 5, height: 5), const Radius.circular(2)), paint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(ConfettiPainter old) => old.t != t;
}
