import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/premium/paywall_screen.dart';

/// First-launch onboarding: one PageView over a fixed, colour-shifting
/// background. The illustrations are built from layers (PNG + code-drawn
/// tiles, glows and sparkles) so each part can move on its own.
///
/// One 120 s looping clock drives every idle animation; all loop periods
/// divide 120 so nothing jumps when it wraps. With "reduce motion" the clock
/// stays still and parallax is off, leaving plain cross-fades.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

const _purple = Color(0xFF7C3AED);
const _blue = Color(0xFF3B82F6);
const _cyan = Color(0xFF06B6D4);
const _brand = LinearGradient(colors: [_purple, _blue, _cyan]);
const _clockSeconds = 120.0;

class _Page {
  final String title, keyword, body;
  const _Page(this.title, this.keyword, this.body);
}

const _pages = [
  _Page('Automate Your Desktop with AI', 'AI', 'Let AI handle your repetitive tasks, so you can focus on what matters.'),
  _Page('Work Across All Your Apps', 'All Your Apps', 'Control apps, files, the web and more using natural language.'),
  _Page('Secure & Private', 'Private', 'Your PC is paired securely and only you control what NeuroDesk can do.'),
];

const _lightBg = [
  [Color(0xFFF5F3FF), Color(0xFFEEF2FF)],
  [Color(0xFFEEF2FF), Color(0xFFECFEFF)],
  [Color(0xFFF0F9FF), Color(0xFFF5F3FF)],
];
const _darkBg = [
  [Color(0xFF0A0618), Color(0xFF140B33)],
  [Color(0xFF080B1F), Color(0xFF0B1636)],
  [Color(0xFF071222), Color(0xFF140B33)],
];

class _OnboardingScreenState extends State<OnboardingScreen> with TickerProviderStateMixin {
  final _pc = PageController();
  late final AnimationController _clock = AnimationController(vsync: this, duration: const Duration(seconds: 120));
  late final AnimationController _entry = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));
  // replays the lock "click" each time page 3 is entered
  late final AnimationController _lock = AnimationController(vsync: this, duration: const Duration(milliseconds: 700));
  bool _reduce = false, _started = false, _onLast = false;

  double get _page => _pc.hasClients && _pc.position.haveDimensions ? _pc.page ?? 0 : 0;
  double get _t => _clock.value * _clockSeconds;

  @override
  void initState() {
    super.initState();
    _pc.addListener(() {
      final last = _page > 1.5;
      if (last != _onLast) {
        setState(() => _onLast = last);
        if (last) _lock.forward(from: 0);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.of(context).disableAnimations;
    if (!_started) {
      _started = true;
      for (final a in ['onboarding1', 'onboarding2', 'onboarding3', 'Robot', 'applogo']) {
        precacheImage(AssetImage('assets/images/$a.png'), context);
      }
      if (_reduce) {
        _entry.value = 1;
        _lock.value = 1;
      } else {
        _entry.forward();
        _clock.repeat();
      }
    }
  }

  @override
  void dispose() {
    _pc.dispose();
    _clock.dispose();
    _entry.dispose();
    _lock.dispose();
    super.dispose();
  }

  void _skip() => _pc.animateToPage(_pages.length - 1, duration: const Duration(milliseconds: 700), curve: Curves.easeInOutCubic);

  void _next() {
    if (_page.round() < _pages.length - 1) {
      _pc.nextPage(duration: const Duration(milliseconds: 600), curve: Curves.easeInOutCubic);
      return;
    }
    Navigator.of(context).pushReplacement(PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 650),
      pageBuilder: (_, _, _) => const PaywallScreen(next: LoginScreen()),
      transitionsBuilder: (_, a, _, child) {
        final c = CurvedAnimation(parent: a, curve: Curves.easeOutCubic);
        return FadeTransition(opacity: c, child: ScaleTransition(scale: Tween(begin: 0.94, end: 1.0).animate(c), child: child));
      },
    ));
  }

  /// entry progress of a sub-step that starts at [startMs] and lasts [ms]
  double _e(int startMs, int ms, [Curve curve = Curves.easeOutCubic]) {
    final now = _entry.value * 1500;
    return curve.transform(((now - startMs) / ms).clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final anim = Listenable.merge([_clock, _entry, _pc, _lock]);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
        body: AnimatedBuilder(
          animation: anim,
          builder: (context, _) {
            final page = _page;
            return Stack(children: [
              Positioned.fill(child: Opacity(opacity: _e(0, 400), child: _background(page, dark))),
              SafeArea(
                child: Column(children: [
                  _topBar(page, dark),
                  Expanded(
                    child: LayoutBuilder(builder: (context, box) {
                      final maxH = MediaQuery.sizeOf(context).height * 0.5;
                      return Column(children: [
                        Expanded(child: Center(child: SizedBox(height: math.min(maxH, box.maxHeight), width: box.maxWidth, child: _illustrations(page, dark)))),
                        _texts(page, dark),
                      ]);
                    }),
                  ),
                  const SizedBox(height: 20),
                  _indicator(page),
                  const SizedBox(height: 20),
                  _button(page),
                ]),
              ),
              // swipe surface over the illustration/text area; top bar and button sit outside it
              Positioned.fill(
                top: MediaQuery.paddingOf(context).top + 56,
                bottom: 140 + MediaQuery.paddingOf(context).bottom,
                child: PageView.builder(
                  controller: _pc,
                  itemCount: _pages.length,
                  itemBuilder: (_, _) => const SizedBox.expand(),
                ),
              ),
            ]);
          },
        ),
      ),
    );
  }

  // ------------------------------------------------------------ background

  Widget _background(double page, bool dark) {
    final set = dark ? _darkBg : _lightBg;
    final i = page.floor().clamp(0, 2), f = page - i, j = math.min(i + 1, 2);
    final a = Color.lerp(set[i][0], set[j][0], f)!, b = Color.lerp(set[i][1], set[j][1], f)!;
    return DecoratedBox(
      decoration: BoxDecoration(gradient: LinearGradient(colors: [a, b], begin: Alignment.topCenter, end: Alignment.bottomCenter)),
      child: RepaintBoundary(child: CustomPaint(painter: _BackdropPainter(t: _t, page: _reduce ? 0 : page, dark: dark, sparkles: !_reduce))),
    );
  }

  // ------------------------------------------------------------ top bar

  Widget _topBar(double page, bool dark) {
    final skipOpacity = (1.5 - page).clamp(0.0, 1.0);
    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Row(children: [
          Image.asset('assets/images/applogo.png', width: 28, height: 28, errorBuilder: (_, _, _) => const Icon(Icons.memory, color: _purple)),
          const SizedBox(width: 10),
          Text('NeuroDesk Ai', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: dark ? Colors.white : const Color(0xFF1E1B4B))),
          const Spacer(),
          IgnorePointer(
            ignoring: skipOpacity < 0.5,
            child: Opacity(
              opacity: skipOpacity,
              child: TextButton(
                onPressed: _skip,
                style: TextButton.styleFrom(foregroundColor: const Color(0xFF6B7280)),
                child: Text(tr('Skip'), style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  // ------------------------------------------------------------ illustrations

  Widget _illustrations(double page, bool dark) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, s = math.min(w, box.maxHeight);
      final intro = _e(200, 700, Curves.easeOutBack);
      return Stack(clipBehavior: Clip.none, children: [
        for (var i = 0; i < _pages.length; i++)
          if ((i - page).abs() < 1)
            _layered(i, i - page, w, s, dark, 0.85 + 0.15 * intro),
      ]);
    });
  }

  /// One page's illustration. [d] is its distance from the current page
  /// (-1..1): it drives parallax, the 0.9 scale and the fade.
  Widget _layered(int i, double d, double w, double s, bool dark, double intro) {
    final k = _reduce ? 0.0 : 1.0;
    final scale = (1 - 0.1 * d.abs()) * intro;
    final layers = switch (i) {
      0 => _page1(s, d * w * k, d * w * 1.3 * k, dark),
      1 => _page2(s, d * w * k, d * w * 1.3 * k, dark),
      _ => _page3(s, d * w * k, dark),
    };
    return Positioned.fill(
      child: Opacity(
        opacity: (1 - d.abs()).clamp(0.0, 1.0),
        child: Transform.scale(scale: scale, child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: layers)),
      ),
    );
  }

  double _float(double period, [double phase = 0]) => math.sin((_t / period + phase) * 2 * math.pi);

  Widget _glowShadow(double s, double dx, bool dark, {double y = 0.44, double width = 0.7, Color color = _purple}) {
    final f = 1 - 0.06 * _float(2.4);
    return Transform.translate(
      offset: Offset(dx, s * y),
      child: Transform.scale(
        scaleX: f,
        child: Container(
          width: s * width,
          height: s * 0.09,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.all(Radius.elliptical(s * width, s * 0.09)),
            gradient: RadialGradient(colors: [color.withValues(alpha: dark ? 0.55 : 0.28), color.withValues(alpha: 0)]),
          ),
        ),
      ),
    );
  }

  /// diagonal light band, every [period] seconds, over [child]'s own pixels
  Widget _sweep(Widget child, {double period = 4, double strength = 0.45, double phase = 0}) {
    if (_reduce) return child;
    final p = ((_t + phase) % period) / 0.9; // the sweep takes 0.9 s, then rests
    if (p > 1) return child;
    final c = -0.6 + 2.2 * p;
    return ShaderMask(
      blendMode: BlendMode.srcATop,
      shaderCallback: (r) => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: strength), Colors.white.withValues(alpha: 0)],
        stops: [(c - 0.15).clamp(0.0, 1.0), c.clamp(0.0, 1.0), (c + 0.15).clamp(0.0, 1.0)],
      ).createShader(r),
      child: child,
    );
  }

  List<Widget> _page1(double s, double dx, double dxTiles, bool dark) {
    const tiles = [
      (Icons.folder_rounded, Color(0xFF3B82F6), -0.46, -0.30, 6.0),
      (Icons.image_rounded, Color(0xFFC026D3), 0.44, -0.40, 5.0),
      (Icons.cloud_rounded, Color(0xFFF97316), -0.50, 0.12, 4.0),
      (Icons.code_rounded, Color(0xFF7C3AED), 0.48, 0.10, 6.0),
      (Icons.rocket_launch_rounded, Color(0xFF10B981), 0.08, -0.50, 5.0),
    ];
    return [
      _glowShadow(s, dx, dark, width: 0.8),
      Transform.translate(
        offset: Offset(dx + s * 0.06, -s * 0.04 + 3 * _float(6)),
        child: _sweep(Image.asset('assets/images/onboarding1.png', width: s * 0.78, height: s * 0.78)),
      ),
      // the robot stands at the monitor's lower left, leaning towards the screen
      Transform.translate(
        offset: Offset(dx - s * 0.30, s * 0.20),
        child: Transform.rotate(angle: 0.12, child: _Robot(size: s * 0.36, t: _t, dark: dark)),
      ),
      for (var n = 0; n < tiles.length; n++)
        Transform.translate(
          offset: Offset(
            dxTiles + s * tiles[n].$3 + 6 * math.cos((_t / tiles[n].$5 + n * 0.2) * 2 * math.pi),
            s * tiles[n].$4 + 8 * _float(tiles[n].$5, n * 0.27),
          ),
          child: _GlassTile(icon: tiles[n].$1, color: tiles[n].$2, size: s * 0.12, dark: dark),
        ),
    ];
  }

  List<Widget> _page2(double s, double dx, double dxTiles, bool dark) {
    // 5 s chat loop: type the command (0â€“2.4 s), then the folder tile lights up
    const command = 'Open my project folder';
    final loop = _reduce ? 4.0 : _t % 5;
    final typed = command.substring(0, (command.length * (loop / 2.4)).clamp(0, command.length).floor());
    final folderLit = loop > 2.5;
    final tiles = [
      (Icons.public_rounded, const Color(0xFF3B82F6), -0.36, -0.28, false),
      (Icons.code_rounded, const Color(0xFF7C3AED), 0.0, -0.40, false),
      (Icons.folder_rounded, const Color(0xFF06B6D4), 0.36, -0.26, folderLit),
      (Icons.search_rounded, const Color(0xFF6366F1), 0.34, 0.14, !folderLit), // held by the robot
    ];
    return [
      _glowShadow(s, dx, dark, width: 0.6, color: _blue),
      Transform.translate(offset: Offset(dx, s * 0.12), child: _Robot(size: s * 0.5, t: _t, dark: dark)),
      for (var n = 0; n < tiles.length; n++)
        Transform.translate(
          offset: Offset(dxTiles + s * tiles[n].$3, s * tiles[n].$4 + 7 * _float(3, n * 0.25)),
          child: Transform.rotate(
            angle: 4 * math.pi / 180 * _float(4, n * 0.3),
            child: _GlassTile(icon: tiles[n].$1, color: tiles[n].$2, size: s * 0.17, dark: dark, glow: tiles[n].$5),
          ),
        ),
      Transform.translate(
        offset: Offset(dx - s * 0.18, s * 0.42),
        child: _ChatBubble(text: typed, dark: dark, cursor: !_reduce && loop < 2.6 && (_t * 2).floor().isEven),
      ),
    ];
  }

  List<Widget> _page3(double s, double dx, bool dark) {
    final breathe = 0.5 + 0.5 * _float(4);
    final click = _lock.value;
    // shackle "click": a ring pops out of the lock with an overshoot
    final ring = Curves.easeOutBack.transform(click);
    return [
      _glowShadow(s, dx, dark, width: 0.65, color: _cyan),
      // breathing glow behind the shield
      Transform.translate(
        offset: Offset(dx + s * 0.05, -s * 0.12),
        child: Container(
          width: s * 0.62,
          height: s * 0.62,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [
              _blue.withValues(alpha: (dark ? 0.45 : 0.25) + 0.15 * breathe),
              _cyan.withValues(alpha: 0),
            ]),
          ),
        ),
      ),
      Transform.translate(
        offset: Offset(dx, 4 * _float(2.4)),
        child: Transform.scale(
          scale: 1 + 0.03 * math.sin(click * math.pi),
          child: _sweep(Image.asset('assets/images/onboarding3.png', height: s * 0.92)),
        ),
      ),
      if (click < 1)
        Transform.translate(
          offset: Offset(dx + s * 0.07, -s * 0.15),
          child: Opacity(
            opacity: (1 - click).clamp(0.0, 1.0),
            child: Container(
              width: s * (0.12 + 0.22 * ring),
              height: s * (0.12 + 0.22 * ring),
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: _cyan.withValues(alpha: 0.8), width: 3)),
            ),
          ),
        ),
    ];
  }

  // ------------------------------------------------------------ text

  Widget _texts(double page, bool dark) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Stack(alignment: Alignment.topCenter, children: [
        for (var i = 0; i < _pages.length; i++)
          // invisible pages still take part in sizing so the layout never jumps
          _textBlock(i, i - page, dark),
      ]),
    );
  }

  Widget _textBlock(int i, double d, bool dark) {
    final p = _pages[i];
    final opacity = (1 - d.abs() * 1.6).clamp(0.0, 1.0);
    final first = i == 0;
    final words = tr(p.title).split(' ');
    final keyword = tr(p.keyword).split(' ');
    final titleColor = dark ? const Color(0xFFF4F4FF) : const Color(0xFF1E1B4B);
    const titleStyle = TextStyle(fontSize: 30, height: 1.18, fontWeight: FontWeight.w800);

    Widget word(int n) {
      final w = words[n];
      final reveal = first ? _e(300 + n * 60, 420) : 1.0;
      Widget txt = Text(w, style: titleStyle.copyWith(color: titleColor));
      if (keyword.contains(w)) {
        txt = ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (r) => _brand.createShader(r),
          child: Text(w, style: titleStyle.copyWith(color: Colors.white)),
        );
      }
      return Opacity(opacity: reveal, child: Transform.translate(offset: Offset(0, 16 * (1 - reveal)), child: txt));
    }

    final descIn = first ? _e(300 + words.length * 60 + 200, 450) : 1.0;
    return IgnorePointer(
      ignoring: opacity < 0.5,
      child: ExcludeSemantics(
        excluding: opacity < 0.5,
        child: Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(_reduce ? 0 : d * 12 * 3, 0),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Semantics(
                header: true,
                label: tr(p.title),
                child: ExcludeSemantics(
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [for (var n = 0; n < words.length; n++) word(n)],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Opacity(
                opacity: descIn,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: Text(tr(p.body), textAlign: TextAlign.center, style: TextStyle(fontSize: 15, height: 1.5, color: dark ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280))),
                ),
              ),
              if (i == 2) ...[
                const SizedBox(height: 14),
                Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
                  for (final c in ['ðŸ”’ ${tr('Encrypted connection')}', 'âœ‹ ${tr('You approve actions')}', 'ðŸ—‘ï¸ ${tr('Delete data anytime')}'])
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: (dark ? Colors.white : Colors.white).withValues(alpha: dark ? 0.08 : 0.7),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: _purple.withValues(alpha: dark ? 0.35 : 0.18)),
                      ),
                      child: Text(c, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: dark ? const Color(0xFFD7CCFF) : const Color(0xFF4C1D95))),
                    ),
                ]),
              ],
            ]),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ indicator + button

  Widget _indicator(double page) {
    return Semantics(
      label: trf('Page {n} of {total}', {'n': page.round() + 1, 'total': _pages.length}),
      child: SizedBox(
        width: 64,
        height: 8,
        child: CustomPaint(painter: _WormPainter(page: page, dark: Theme.of(context).brightness == Brightness.dark)),
      ),
    );
  }

  Widget _button(double page) {
    final last = page > 1.5;
    final rise = _e(600, 400);
    // the arrow nudges right for 0.4 s every 3 s
    final nudgeT = _t % 3;
    final nudge = !_reduce && nudgeT < 0.4 ? math.sin(nudgeT / 0.4 * math.pi) * 5 : 0.0;
    return Opacity(
      opacity: rise,
      child: Transform.translate(
        offset: Offset(0, 40 * (1 - rise)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
          child: _PressButton(
            label: last ? tr('Get Started') : tr('Next'),
            onPressed: _next,
            child: _sweep(
              Container(
                height: 56,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [_purple, _blue]),
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [BoxShadow(color: _purple.withValues(alpha: 0.35), blurRadius: 22, offset: const Offset(0, 8))],
                ),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 350),
                  transitionBuilder: (c, a) => FadeTransition(opacity: a, child: ScaleTransition(scale: Tween(begin: 0.9, end: 1.0).animate(a), child: c)),
                  child: Row(
                    key: ValueKey(last),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(last ? tr('Get Started') : tr('Next'), style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
                      if (!last) ...[
                        const SizedBox(width: 8),
                        Transform.translate(offset: Offset(nudge, 0), child: const Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 20)),
                      ],
                    ],
                  ),
                ),
              ),
              // only the last page gets the light sweep
              strength: last ? 0.4 : 0,
              period: 3,
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ pieces

/// Robot.png with a float, blink and antenna pulse painted on top.
class _Robot extends StatelessWidget {
  final double size, t;
  final bool dark;
  const _Robot({required this.size, required this.t, required this.dark});

  @override
  Widget build(BuildContext context) {
    final float = math.sin(t / 2.4 * 2 * math.pi) * 6;
    // blink: 140 ms, every 3.75 s
    final b = t % 3.75;
    final blink = b < 0.14 ? math.sin(b / 0.14 * math.pi) : 0.0;
    final pulse = 0.5 + 0.5 * math.sin(t / 1.5 * 2 * math.pi);
    return Transform.translate(
      offset: Offset(0, float),
      child: SizedBox(
        width: size,
        height: size * 1238 / 1271,
        child: CustomPaint(
          foregroundPainter: _RobotFx(blink: blink, pulse: pulse, dark: dark),
          child: Image.asset('assets/images/Robot.png', fit: BoxFit.contain),
        ),
      ),
    );
  }
}

class _RobotFx extends CustomPainter {
  final double blink, pulse;
  final bool dark;
  _RobotFx({required this.blink, required this.pulse, required this.dark});

  @override
  void paint(Canvas canvas, Size s) {
    // antenna light
    final ant = Offset(s.width * 0.505, s.height * 0.07);
    canvas.drawCircle(
      ant,
      s.width * (0.06 + 0.03 * pulse),
      Paint()
        ..color = const Color(0xFF22D3EE).withValues(alpha: (dark ? 0.55 : 0.4) * (0.4 + 0.6 * pulse))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s.width * 0.04),
    );
    if (blink <= 0) return;
    // eyelids in the visor's colour, closing from the top
    final visor = Paint()..color = const Color(0xFF0B0820);
    final line = Paint()
      ..color = const Color(0xFF5EEAF5)
      ..strokeWidth = s.width * 0.012
      ..strokeCap = StrokeCap.round;
    for (final cx in [0.382, 0.633]) {
      final c = Offset(s.width * cx, s.height * 0.497);
      final ew = s.width * 0.1, eh = s.height * 0.14;
      canvas.drawRect(Rect.fromLTWH(c.dx - ew / 2, c.dy - eh / 2, ew, eh * blink), visor);
      if (blink > 0.85) canvas.drawLine(c.translate(-ew * 0.35, 0), c.translate(ew * 0.35, 0), line);
    }
  }

  @override
  bool shouldRepaint(_RobotFx o) => o.blink != blink || o.pulse != pulse || o.dark != dark;
}

/// Frosted-glass app tile with a generic (non-brand) icon.
class _GlassTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  final bool dark, glow;
  const _GlassTile({required this.icon, required this.color, required this.size, required this.dark, this.glow = false});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.26),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? [Colors.white.withValues(alpha: 0.2), Colors.white.withValues(alpha: 0.06)]
              : [Colors.white.withValues(alpha: 0.95), const Color(0xFFE9E5FF).withValues(alpha: 0.8)],
        ),
        border: Border.all(color: glow ? color : Colors.white.withValues(alpha: dark ? 0.25 : 0.9), width: glow ? 2 : 1.2),
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: glow ? 0.6 : (dark ? 0.3 : 0.18)), blurRadius: glow ? 24 : 14, offset: const Offset(0, 6)),
        ],
      ),
      child: ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (r) => LinearGradient(colors: [color, Color.lerp(color, Colors.white, 0.35)!], begin: Alignment.topLeft, end: Alignment.bottomRight).createShader(r),
        child: Icon(icon, size: size * 0.52, color: Colors.white),
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  final String text;
  final bool dark, cursor;
  const _ChatBubble({required this.text, required this.dark, required this.cursor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1C1745).withValues(alpha: 0.92) : Colors.white.withValues(alpha: 0.95),
        borderRadius: const BorderRadius.only(topLeft: Radius.circular(14), topRight: Radius.circular(14), bottomRight: Radius.circular(14), bottomLeft: Radius.circular(4)),
        boxShadow: [BoxShadow(color: _purple.withValues(alpha: 0.18), blurRadius: 14, offset: const Offset(0, 4))],
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.auto_awesome, size: 14, color: _purple),
        const SizedBox(width: 6),
        Text('$text${cursor ? '|' : ''}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: dark ? Colors.white : const Color(0xFF1E1B4B))),
      ]),
    );
  }
}

class _PressButton extends StatefulWidget {
  final String label;
  final VoidCallback onPressed;
  final Widget child;
  const _PressButton({required this.label, required this.onPressed, required this.child});

  @override
  State<_PressButton> createState() => _PressButtonState();
}

class _PressButtonState extends State<_PressButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: widget.label,
      child: GestureDetector(
        onTapDown: (_) {
          HapticFeedback.lightImpact();
          setState(() => _down = true);
        },
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onPressed,
        child: AnimatedScale(
          scale: _down ? 0.96 : 1,
          duration: Duration(milliseconds: _down ? 90 : 380),
          curve: _down ? Curves.easeOut : Curves.elasticOut,
          child: ExcludeSemantics(child: widget.child),
        ),
      ),
    );
  }
}

/// Dots with a gradient pill that stretches between them as you swipe.
class _WormPainter extends CustomPainter {
  final double page;
  final bool dark;
  _WormPainter({required this.page, required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    const gap = 20.0, r = 4.0;
    final y = size.height / 2;
    final dot = Paint()..color = dark ? const Color(0xFF3A3768) : const Color(0xFFD1D5DB);
    for (var k = 0; k < 3; k++) {
      canvas.drawCircle(Offset(12 + k * gap, y), r, dot);
    }
    final i = page.floor().clamp(0, 2), f = (page - i).clamp(0.0, 1.0);
    final left = i * gap + gap * ((f - 0.5) * 2).clamp(0.0, 1.0);
    final right = i * gap + 24 + gap * (f * 2).clamp(0.0, 1.0);
    final rect = Rect.fromLTRB(left, 0, math.min(right, size.width), size.height);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(4)), Paint()..shader = _brand.createShader(rect));
  }

  @override
  bool shouldRepaint(_WormPainter o) => o.page != page || o.dark != dark;
}

/// Blurred drifting orbs (parallax at 0.3x of the swipe) and rising sparkles.
class _BackdropPainter extends CustomPainter {
  final double t, page;
  final bool dark, sparkles;
  _BackdropPainter({required this.t, required this.page, required this.dark, required this.sparkles});

  static final _seeds = List.generate(18, (n) => (math.Random(n * 7 + 3).nextDouble(), math.Random(n * 13 + 1).nextDouble(), math.Random(n * 5 + 11).nextDouble()));

  @override
  void paint(Canvas canvas, Size s) {
    final shift = -page * s.width * 0.3;
    final orbs = [
      (_purple, 0.15, 0.18, 0.55, 40.0),
      (_blue, 0.9, 0.42, 0.5, 24.0),
      (_cyan, 0.3, 0.78, 0.45, 30.0),
    ];
    for (final (color, x, y, r, period) in orbs) {
      final a = t / period * 2 * math.pi;
      final c = Offset(s.width * x + shift + math.cos(a) * 24, s.height * y + math.sin(a) * 30);
      canvas.drawCircle(
        c,
        s.width * r * 0.5,
        Paint()
          ..color = color.withValues(alpha: dark ? 0.32 : 0.16)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 60),
      );
    }
    if (!sparkles) return;
    final p = Paint();
    for (final (sx, sy, sp) in _seeds) {
      final period = 8 + sp * 7; // 8â€“15 s to cross the screen
      final prog = ((t / period) + sy) % 1.0;
      final pos = Offset(s.width * sx + shift * 0.5 + math.sin((prog + sx) * 6) * 8, s.height * (1 - prog));
      final alpha = math.sin(prog * math.pi) * (dark ? 0.8 : 0.55);
      p.color = (sp > 0.5 ? Colors.white : _cyan).withValues(alpha: alpha);
      canvas.drawCircle(pos, 1.2 + sp * 1.6, p);
    }
  }

  @override
  bool shouldRepaint(_BackdropPainter o) => o.t != t || o.page != page || o.dark != dark;
}

