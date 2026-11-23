import 'package:flutter/material.dart';

/// The premium mark: a king's crown in gold, drawn by hand (not an icon-font glyph), with three jewels on its points.
/// With [color] it is drawn in that one colour instead (a black crown on a gold chip), its jewels left light.
class CrownIcon extends StatelessWidget {
  const CrownIcon({super.key, this.size = 24, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(width: size, height: size, child: CustomPaint(painter: _CrownPainter(color)));
}

class _CrownPainter extends CustomPainter {
  const _CrownPainter(this.color);
  final Color? color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    Offset p(double x, double y) => Offset(x * w, y * h);
    final gold = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFFFEF3C7), Color(0xFFFBBF24), Color(0xFFD97706)])
        .createShader(Rect.fromLTWH(0, 0, w, h));
    // one colour (black on a gold chip) or the gold gradient
    Paint fill() => color == null ? (Paint()..shader = gold) : (Paint()..color = color!);

    // the body: three points rising from a band
    final body = Path()
      ..moveTo(p(0.10, 0.74).dx, p(0.10, 0.74).dy)
      ..lineTo(p(0.06, 0.28).dx, p(0.06, 0.28).dy)
      ..lineTo(p(0.30, 0.50).dx, p(0.30, 0.50).dy)
      ..lineTo(p(0.50, 0.14).dx, p(0.50, 0.14).dy)
      ..lineTo(p(0.70, 0.50).dx, p(0.70, 0.50).dy)
      ..lineTo(p(0.94, 0.28).dx, p(0.94, 0.28).dy)
      ..lineTo(p(0.90, 0.74).dx, p(0.90, 0.74).dy)
      ..close();
    canvas.drawPath(body, fill());
    canvas.drawPath(body, fill()..style = PaintingStyle.stroke..strokeJoin = StrokeJoin.round..strokeWidth = w * 0.06);

    // the band
    final band = RRect.fromRectAndRadius(Rect.fromLTRB(w * 0.10, h * 0.78, w * 0.90, h * 0.92), Radius.circular(h * 0.05));
    canvas.drawRRect(band, fill());

    // a darker line under the points and a gem on the band, for depth
    if (color == null) {
      canvas.drawLine(p(0.16, 0.66), p(0.84, 0.66), Paint()..color = const Color(0x33B45309)..strokeWidth = h * 0.03..strokeCap = StrokeCap.round);
      canvas.drawCircle(p(0.50, 0.85), h * 0.033, Paint()..color = const Color(0xFFB45309));
    }

    // jewels on the three points
    final jewel = Paint()..color = Colors.white;
    for (final c in [p(0.06, 0.26), p(0.50, 0.12), p(0.94, 0.26)]) {
      canvas.drawCircle(c, w * 0.075, Paint()..color = color ?? const Color(0xFFF59E0B));
      canvas.drawCircle(c, w * 0.05, jewel);
    }
  }

  @override
  bool shouldRepaint(covariant _CrownPainter oldDelegate) => oldDelegate.color != color;
}
