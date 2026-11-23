import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:neurodesk/core/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/auth/views/onboarding_screen.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/dashboard/views/main_layout.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:neurodesk/features/premium/paywall_screen.dart';
import 'package:neurodesk/features/premium/premium_service.dart';
import 'package:neurodesk/features/profile/views/settings_screens.dart' show LanguageScreen;

const _purple = Color(0xFF7C3AED);
const _cyan = Color(0xFF22D3EE);
const _visor = Color(0xFF0B0820);
const _appVersion = 'v1.0.0';

/// Intro timeline is 2.8s; [_iv] maps a slice of it (in ms) to a curved 0..1.
const _introMs = 2800;
Animation<double> _iv(AnimationController c, int startMs, int endMs, [Curve curve = Curves.linear]) =>
    CurvedAnimation(parent: c, curve: Interval(startMs / _introMs, endMs / _introMs, curve: curve));

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with TickerProviderStateMixin {
  late final _intro = AnimationController(vsync: this, duration: const Duration(milliseconds: _introMs));
  late final _exit = AnimationController(vsync: this, duration: const Duration(milliseconds: 400));
  // Looping ambient motion.
  late final _drift = AnimationController(vsync: this, duration: const Duration(seconds: 9));
  late final _float = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));
  late final _twinkle = AnimationController(vsync: this, duration: const Duration(seconds: 3));

  Widget? _destination;
  bool _started = false;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _resolveDestination();
    _intro.addStatusListener((s) {
      if (s == AnimationStatus.completed) _maybeExit();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      // Static layout, simple fade only.
      _intro.duration = const Duration(milliseconds: 300);
      _exit.duration = const Duration(milliseconds: 200);
    } else {
      _drift.repeat(reverse: true);
      _float.repeat(reverse: true);
      _twinkle.repeat();
    }
    _intro.forward();
  }

  @override
  void dispose() {
    for (final c in [_intro, _exit, _drift, _float, _twinkle]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<bool> _validateToken() async {
    try {
      final response = await apiClient.get('/auth/profile');
      return response.statusCode == 200;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) return false;
      // Network error — assume token might be valid; let the app proceed
      return true;
    } catch (_) {
      return true;
    }
  }

  /// Runs in parallel with the intro; the splash leaves once both are done.
  Future<void> _resolveDestination() async {
    final prefs = await SharedPreferences.getInstance();
    final isFirstOpen = prefs.getBool('first_open') ?? true;
    final token = prefs.getString('access_token');
    final isLoggedIn = token != null && token.isNotEmpty;
    final isPaired = prefs.getInt('paired_device_id') != null;

    Widget destination;
    if (isFirstOpen) {
      await prefs.setBool('first_open', false);
      // first launch: language, then onboarding, then the paywall (see OnboardingScreen), then sign-in
      destination = LanguageScreen(onContinue: (ctx) => Navigator.of(ctx).pushReplacement(MaterialPageRoute(builder: (_) => const OnboardingScreen())));
    } else if (!isLoggedIn) {
      destination = const LoginScreen();
    } else if (!await _validateToken()) {
      await prefs.remove('access_token');
      destination = const LoginScreen();
    } else if (!isPaired) {
      destination = const QRScannerScreen();
    } else {
      destination = const MainLayout();
    }

    // A returning, signed-in user who has no plan sees the paywall before Home; a premium user goes straight in.
    if (!isFirstOpen && isLoggedIn && destination is! LoginScreen && mounted) {
      final premium = await ProviderScope.containerOf(context, listen: false).read(premiumProvider.notifier).refresh();
      if (!premium) destination = PaywallScreen(next: destination);
    }

    if (!mounted) return;
    setState(() => _destination = destination);
    _maybeExit();
  }

  Future<void> _maybeExit() async {
    final destination = _destination;
    if (destination == null || !_intro.isCompleted || _exit.isAnimating || _exit.isCompleted) return;
    await _exit.forward();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (_, _, _) => destination,
      transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final bgIn = _iv(_intro, 0, 300);
    final exitT = CurvedAnimation(parent: _exit, curve: Curves.easeIn);

    // The same dark artwork is used in light and dark mode.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.overlayFor(Brightness.dark), // dark artwork: light status bar icons in both themes
      child: Scaffold(
      backgroundColor: Colors.black,
      body: AnimatedBuilder(
        animation: Listenable.merge([bgIn, exitT]),
        builder: (_, child) => Opacity(
          opacity: (_reduceMotion ? 1.0 : bgIn.value) * (1 - exitT.value),
          child: Transform.scale(scale: 1 + 0.05 * exitT.value, child: child),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF0A0618), Color(0xFF120A2E)],
                ),
              ),
            ),
            _GlowBlobs(drift: _drift),
            RepaintBoundary(child: CustomPaint(painter: _ParticlePainter(_twinkle))),
            SafeArea(child: _content()),
          ],
        ),
      ),
    ));
  }

  Widget _content() {
    final rm = _reduceMotion;
    final logo = _iv(_intro, 300, 900, Curves.easeOutBack);
    final logoGlow = _iv(_intro, 900, 1400);
    final title = _iv(_intro, 700, 1200, Curves.easeOut);
    final shimmer = _iv(_intro, 1200, 1800, Curves.easeInOut);
    final tagline = _iv(_intro, 900, 1300, Curves.easeOut);
    final bar = _iv(_intro, 1800, 2800, Curves.easeInOut);
    final barIn = _iv(_intro, 1800, 1950);

    return LayoutBuilder(builder: (context, box) {
      final h = box.maxHeight;
      final w = box.maxWidth;
      return Column(
        children: [
          SizedBox(height: h * 0.18),
          // Logo: 0.6 -> 1.0 with overshoot, then one glow pulse.
          AnimatedBuilder(
            animation: Listenable.merge([logo, logoGlow]),
            builder: (_, child) {
              final v = rm ? 1.0 : logo.value;
              final pulse = rm ? 0.0 : math.sin(math.pi * logoGlow.value);
              return Opacity(
                opacity: v.clamp(0.0, 1.0),
                child: Transform.scale(
                  scale: 0.6 + 0.4 * v,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: [
                        BoxShadow(color: _purple.withValues(alpha: 0.5 + 0.3 * pulse), blurRadius: 24 + 12 * pulse),
                      ],
                    ),
                    child: child,
                  ),
                ),
              );
            },
            child: Image.asset(
              'assets/images/applogo.png',
              height: 76,
              errorBuilder: (_, _, _) => const Icon(Icons.psychology, size: 72, color: Colors.white),
            ),
          ),
          const SizedBox(height: 16),
          _slideFade(title, 16, _Title(shimmer: shimmer, reduceMotion: rm)),
          const SizedBox(height: 8),
          _slideFade(
            tagline,
            8,
            Text(
              tr('Your AI-Powered Desktop Assistant'),
              style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14, letterSpacing: 0.3),
            ),
          ),
          Expanded(
            child: Center(
              child: _Robot(
                width: w * 0.58,
                intro: _intro,
                float: _float,
                exit: _exit,
                reduceMotion: rm,
              ),
            ),
          ),
          // Loading bar: fills over 1s, then sweeps until the app is ready.
          AnimatedBuilder(
            animation: Listenable.merge([bar, barIn, _twinkle]),
            builder: (_, _) => Opacity(
              opacity: rm ? 1.0 : barIn.value,
              child: _LoadingBar(
                progress: rm ? 1.0 : bar.value,
                waiting: _intro.isCompleted && _destination == null && !rm,
                sweep: _twinkle.value,
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(_appVersion, style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 11)),
          const SizedBox(height: 14),
        ],
      );
    });
  }

  Widget _slideFade(Animation<double> a, double dy, Widget child) {
    if (_reduceMotion) return child;
    return AnimatedBuilder(
      animation: a,
      builder: (_, c) => Opacity(
        opacity: a.value,
        child: Transform.translate(offset: Offset(0, dy * (1 - a.value)), child: c),
      ),
      child: child,
    );
  }
}

/// "NeuroDesk" in white, "AI" in a purple -> cyan gradient with one shimmer sweep.
class _Title extends StatelessWidget {
  const _Title({required this.shimmer, required this.reduceMotion});
  final Animation<double> shimmer;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(fontSize: 30, fontWeight: FontWeight.w700, letterSpacing: 0.5, color: Colors.white);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('NeuroDesk ', style: style),
        AnimatedBuilder(
          animation: shimmer,
          builder: (_, child) {
            // Band travels from off-left to off-right.
            final s = reduceMotion ? 2.0 : -0.5 + 2.0 * shimmer.value;
            return ShaderMask(
              blendMode: BlendMode.srcIn,
              shaderCallback: (r) => LinearGradient(
                colors: const [_purple, _cyan, Colors.white, _cyan],
                stops: [0, (s - 0.25).clamp(0.0, 1.0), s.clamp(0.0, 1.0), (s + 0.25).clamp(0.0, 1.0)],
              ).createShader(r),
              child: child,
            );
          },
          child: const Text('AI', style: style),
        ),
      ],
    );
  }
}

/// Two soft glow blobs drifting ±20px. Radial gradients instead of blur
/// filters, so this stays cheap on low-end phones.
class _GlowBlobs extends StatelessWidget {
  const _GlowBlobs({required this.drift});
  final AnimationController drift;

  @override
  Widget build(BuildContext context) {
    final t = CurvedAnimation(parent: drift, curve: Curves.easeInOut);
    final size = MediaQuery.sizeOf(context);
    final d = size.width * 1.1;
    Widget blob(Color c, double opacity) => Container(
          width: d,
          height: d,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [c.withValues(alpha: opacity), c.withValues(alpha: 0)]),
          ),
        );
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: t,
        builder: (_, _) {
          final o = -20 + 40 * t.value;
          return Stack(children: [
            Positioned(left: -d * 0.45 + o, top: -d * 0.4 + o * 0.6, child: blob(_purple, 0.38)),
            Positioned(right: -d * 0.45 + o, bottom: -d * 0.4 - o * 0.6, child: blob(_cyan, 0.32)),
          ]);
        },
      ),
    );
  }
}

class _ParticlePainter extends CustomPainter {
  _ParticlePainter(this.twinkle) : super(repaint: twinkle);
  final Animation<double> twinkle;

  static final _dots = () {
    final r = math.Random(7);
    return List.generate(16, (_) => (
          x: r.nextDouble(),
          y: r.nextDouble(),
          radius: 0.6 + r.nextDouble() * 1.2,
          base: 0.25 + r.nextDouble() * 0.55,
          phase: r.nextDouble(),
          speed: 1 + r.nextInt(2),
        ));
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (final p in _dots) {
      final pulse = 0.5 + 0.5 * math.sin(2 * math.pi * (twinkle.value * p.speed + p.phase));
      paint.color = Colors.white.withValues(alpha: p.base * (0.35 + 0.65 * pulse));
      canvas.drawCircle(Offset(p.x * size.width, p.y * size.height), p.radius, paint);
    }
  }

  @override
  bool shouldRepaint(_ParticlePainter old) => false;
}

/// The mascot: drop-in with bounce, light ring, blink + antenna/core glow,
/// idle float with a synced shadow, and a head tilt on exit.
class _Robot extends StatelessWidget {
  const _Robot({
    required this.width,
    required this.intro,
    required this.float,
    required this.exit,
    required this.reduceMotion,
  });
  final double width;
  final AnimationController intro, float, exit;
  final bool reduceMotion;

  // Feature centres in Robot.png (1271 x 1238), as fractions.
  static const _aspect = 1238 / 1271;
  static const _eyes = [Offset(0.382, 0.50), Offset(0.633, 0.50)];
  static const _eyeSize = Size(0.085, 0.105);
  static const _antenna = Offset(0.48, 0.075);
  static const _core = Offset(0.50, 0.852);

  @override
  Widget build(BuildContext context) {
    final drop = _iv(intro, 1100, 1800, Curves.easeOutBack);
    final dropFade = _iv(intro, 1100, 1450);
    final ring = _iv(intro, 1100, 1800, Curves.easeOutCubic);
    final blink = _iv(intro, 1600, 1750);
    final alive = _iv(intro, 1600, 2200);
    final floatT = CurvedAnimation(parent: float, curve: Curves.easeInOut);
    final h = width * _aspect;

    return AnimatedBuilder(
      animation: Listenable.merge([intro, float, exit]),
      builder: (_, _) {
        final rm = reduceMotion;
        final lift = rm ? 0.0 : floatT.value; // 0 = low, 1 = high
        final dy = rm ? 0.0 : 40 * (1 - drop.value) + 6 - 12 * lift;
        final glow = rm ? 0.0 : math.sin(math.pi * alive.value);
        final lid = rm ? 0.0 : math.sin(math.pi * blink.value); // 0 open, 1 closed
        final tilt = rm ? 0.0 : 0.12 * math.sin(math.pi * exit.value);
        final ringScale = (rm ? 1.0 : ring.value) * (1 - 0.2 * lift);

        return SizedBox(
          width: width,
          height: h + 40,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: [
              // Light ring / soft shadow under the robot.
              Positioned(
                bottom: 0,
                child: Transform.scale(
                  scale: ringScale,
                  child: Opacity(
                    opacity: (0.9 - 0.3 * lift).clamp(0.0, 1.0),
                    child: Container(
                      width: width * 0.8,
                      height: 34,
                      decoration: const BoxDecoration(
                        borderRadius: BorderRadius.all(Radius.elliptical(200, 17)),
                        gradient: RadialGradient(colors: [Color(0x9922D3EE), Color(0x447C3AED), Color(0x007C3AED)]),
                      ),
                    ),
                  ),
                ),
              ),
              Transform.translate(
                offset: Offset(0, dy),
                child: Opacity(
                  opacity: rm ? 1.0 : dropFade.value,
                  child: Transform.rotate(
                    angle: tilt,
                    alignment: const Alignment(0, 0.6),
                    child: SizedBox(
                      width: width,
                      height: h,
                      child: Stack(children: [
                        Positioned.fill(child: Image.asset('assets/images/Robot.png', fit: BoxFit.contain)),
                        _glowAt(_antenna, width * 0.14, glow),
                        _glowAt(_core, width * 0.16, 0.35 + 0.65 * glow),
                        if (lid > 0)
                          for (final e in _eyes) _lidAt(e, lid),
                      ]),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _glowAt(Offset c, double d, double strength) => Positioned(
        left: c.dx * width - d / 2,
        top: c.dy * width * _aspect - d / 2,
        child: IgnorePointer(
          child: Container(
            width: d,
            height: d,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [
                _cyan.withValues(alpha: 0.7 * strength.clamp(0.0, 1.0)),
                _cyan.withValues(alpha: 0),
              ]),
            ),
          ),
        ),
      );

  /// Visor-coloured eyelid that squashes the eye to ~10% height.
  Widget _lidAt(Offset c, double closed) {
    final ew = _eyeSize.width * width * 1.25;
    final eh = _eyeSize.height * width * _aspect * 1.25;
    return Positioned(
      left: c.dx * width - ew / 2,
      top: c.dy * width * _aspect - eh / 2,
      child: Container(
        width: ew,
        height: eh,
        alignment: Alignment.center,
        decoration: const BoxDecoration(color: _visor, shape: BoxShape.circle),
        transform: Matrix4.diagonal3Values(1, closed, 1),
        transformAlignment: Alignment.center,
        child: Container(width: ew * 0.8, height: 3, color: _cyan.withValues(alpha: closed)),
      ),
    );
  }
}

class _LoadingBar extends StatelessWidget {
  const _LoadingBar({required this.progress, required this.waiting, required this.sweep});
  final double progress, sweep;
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 120,
      height: 3,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(3)),
      child: Stack(fit: StackFit.expand, children: [
        FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: progress,
          child: const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: [_purple, _cyan]))),
        ),
        if (waiting)
          Align(
            alignment: Alignment(-1.6 + 3.2 * sweep, 0),
            child: Container(
              width: 36,
              height: 3,
              decoration: const BoxDecoration(
                gradient: LinearGradient(colors: [Color(0x00FFFFFF), Color(0xCCFFFFFF), Color(0x00FFFFFF)]),
              ),
            ),
          ),
      ]),
    );
  }
}
