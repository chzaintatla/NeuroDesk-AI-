import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart';

/// Shown once the emailed code has been accepted.
class EmailVerifiedScreen extends StatefulWidget {
  const EmailVerifiedScreen({super.key});

  @override
  State<EmailVerifiedScreen> createState() => _EmailVerifiedScreenState();
}

class _EmailVerifiedScreenState extends State<EmailVerifiedScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _confetti = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..forward();

  @override
  void dispose() {
    _confetti.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: AuthBackground(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                children: [
                  const Spacer(flex: 2),
                  SizedBox(
                    width: 260,
                    height: 220,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        AnimatedBuilder(animation: _confetti, builder: (_, __) => CustomPaint(size: const Size(260, 220), painter: _ConfettiPainter(_confetti.value))),
                        ScaleIn(
                          child: Container(
                            width: 120,
                            height: 120,
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(colors: [Color(0xFF34D399), Color(0xFF10B981)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                              borderRadius: BorderRadius.circular(34),
                              boxShadow: [BoxShadow(color: const Color(0xFF10B981).withOpacity(0.45), blurRadius: 30, offset: const Offset(0, 12))],
                            ),
                            child: const Icon(Icons.check_rounded, color: Colors.white, size: 76),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  FadeSlideIn(delay: const Duration(milliseconds: 250), child: Text('Email Verified!', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                  const SizedBox(height: 12),
                  FadeSlideIn(
                    delay: const Duration(milliseconds: 380),
                    child: Text('Your email has been successfully verified. You can now sign in to your account.', textAlign: TextAlign.center, style: TextStyle(fontSize: 16, height: 1.45, color: AppTheme.textLight)),
                  ),
                  const Spacer(flex: 3),
                  GradientButton(label: 'Continue to Sign In', onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()))),
                  const SizedBox(height: 28),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConfettiPainter extends CustomPainter {
  final double t;
  _ConfettiPainter(this.t);

  static const _colors = [Color(0xFFF472B6), Color(0xFFFBBF24), Color(0xFF60A5FA), Color(0xFF34D399), Color(0xFFA78BFA), Color(0xFFFB7185)];

  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(7);
    final c = Offset(size.width / 2, size.height / 2);
    final eased = Curves.easeOutCubic.transform(t.clamp(0, 1));
    for (var i = 0; i < 26; i++) {
      final angle = rnd.nextDouble() * math.pi * 2;
      final dist = 70 + rnd.nextDouble() * 80;
      final p = c + Offset(math.cos(angle), math.sin(angle)) * dist * eased + Offset(0, 14 * t * t);
      final paint = Paint()..color = _colors[i % _colors.length].withOpacity((1 - t * 0.35).clamp(0, 1));
      canvas.save();
      canvas.translate(p.dx, p.dy);
      canvas.rotate(angle + t * 3);
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 8 + rnd.nextDouble() * 5, height: 5), const Radius.circular(2)), paint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => old.t != t;
}
