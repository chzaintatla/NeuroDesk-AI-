import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../animations.dart';
import '../settings/app_settings.dart';

/// Light / dark on the auth screens is the app's own theme setting (the sun / moon toggle changes it).
class AuthDarkMode extends Notifier<bool> {
  @override
  bool build() => ref.watch(isDarkProvider);
  void set(bool value) => ref.read(appSettingsProvider.notifier).setThemeMode(value ? ThemeMode.dark : ThemeMode.light);
}

final authDarkModeProvider = NotifierProvider<AuthDarkMode, bool>(AuthDarkMode.new);

const kPurple = Color(0xFF7C5CFC);
const kPurpleDeep = Color(0xFF6A4AF0);

class AuthPalette {
  final bool dark;
  const AuthPalette(this.dark);

  Color get title => dark ? const Color(0xFFE8EBF3) : const Color(0xFF171B2C);
  Color get body => dark ? const Color(0xFF8E97AA) : const Color(0xFF737B8C);
  Color get label => dark ? const Color(0xFFE8EBF3) : const Color(0xFF171B2C);
  Color get fieldFill => dark ? const Color(0xFF202A3A) : Colors.white;
  Color get fieldBorder => dark ? const Color(0xFF263044) : const Color(0xFFE1E5EE);
  Color get hint => dark ? const Color(0xFF6B7488) : const Color(0xFF9AA1B0);
  Color get icon => dark ? const Color(0xFF8E97AA) : const Color(0xFF737B8C);
  Color get card => dark ? const Color(0xFF171E2D) : Colors.white;
  Color get softCard => dark ? const Color(0xFF202A3A) : const Color(0xFFEEF1F7);
  Color get accent => dark ? const Color(0xFF8B6DFF) : kPurple;
  Color get ok => const Color(0xFF22C55E);
}

/// Full-window layout: the artwork on the left at its natural proportions, and the live form
/// on the right (over the image's white area / a matching panel), with a sun / moon toggle.
class AuthShell extends ConsumerWidget {
  final String artAsset;
  final double artAspect; // image width / height
  final double artFraction; // how much of the image's width is artwork (light mode)
  final double artFractionDark;
  final bool cardStyle; // right side is a white rounded card on a lavender backdrop
  final double maxFormWidth;
  final Widget Function(AuthPalette p) builder;

  const AuthShell({
    super.key,
    this.artAsset = 'assets/images/Signupp_bg.png',
    this.artAspect = 1536 / 1024,
    this.artFraction = 0.50,
    this.artFractionDark = 0.455,
    this.cardStyle = false,
    this.maxFormWidth = 500,
    required this.builder,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dark = ref.watch(authDarkModeProvider);
    final p = AuthPalette(dark);

    return Scaffold(
      backgroundColor: dark ? const Color(0xFF101522) : const Color(0xFFF7F8FC),
      body: LayoutBuilder(builder: (context, c) {
        final h = c.maxHeight, w = c.maxWidth;
        final imgW = h * artAspect;
        // Narrow windows: stack the form over the artwork instead of squeezing it.
        final wide = w >= 980;
        final fraction = dark ? artFractionDark : artFraction;
        var artW = wide ? math.min(imgW * fraction, w - 520) : 0.0;
        if (artW < 0) artW = 0;

        final art = !wide
            ? Positioned.fill(child: Image.asset(artAsset, fit: BoxFit.cover, alignment: Alignment.centerLeft))
            : Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: artW,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: imgW,
                    maxWidth: imgW,
                    minHeight: h,
                    maxHeight: h,
                    child: Image.asset(artAsset, fit: BoxFit.fill),
                  ),
                ),
              );

        final content = Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(wide ? 40 : 20, cardStyle ? 56 : 32, wide ? 40 : 20, 28),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxFormWidth),
              child: FadeSlideIn(child: builder(p)),
            ),
          ),
        );

        final rightPane = Positioned(
          left: artW,
          right: 0,
          top: 0,
          bottom: 0,
          child: Stack(
            children: [
              if (!dark && !cardStyle && wide)
                // The image's own white panel, continued by mirroring it so there is no seam.
                Positioned.fill(child: _MirroredPanel(asset: artAsset, imgW: imgW, height: h, from: artW, paneWidth: w - artW))
              else
                Positioned.fill(child: _PaneBackground(dark: dark, lavender: cardStyle)),
              if (cardStyle && wide)
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: p.card,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: p.fieldBorder),
                        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.3 : 0.06), blurRadius: 24, offset: const Offset(0, 8))],
                      ),
                      child: content,
                    ),
                  ),
                )
              else if (!wide)
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: p.card.withValues(alpha: 0.96),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: content,
                    ),
                  ),
                )
              else
                Positioned.fill(child: content),
              Positioned(top: 24, right: 40, child: _ThemeToggle(dark: dark, onChanged: (v) => ref.read(authDarkModeProvider.notifier).set(v))),
            ],
          ),
        );

        return Stack(children: [if (!wide) art, if (wide) art, rightPane]);
      }),
    );
  }
}

/// Tiles the right-hand strip of the artwork (from [from] to its edge), flipping every other tile
/// so each join is continuous, to cover a pane wider than the image.
class _MirroredPanel extends StatelessWidget {
  final String asset;
  final double imgW, height, from, paneWidth;
  const _MirroredPanel({required this.asset, required this.imgW, required this.height, required this.from, required this.paneWidth});

  @override
  Widget build(BuildContext context) {
    final strip = imgW - from;
    if (strip <= 1) return const SizedBox.shrink();
    final tiles = (paneWidth / strip).ceil() + 1;
    return ClipRect(
      child: Stack(
        children: [
          for (var i = 0; i < tiles; i++)
            Positioned(
              left: i * strip,
              top: 0,
              width: strip,
              height: height,
              child: Transform(
                alignment: Alignment.center,
                transform: Matrix4.diagonal3Values(i.isOdd ? -1.0 : 1.0, 1, 1),
                child: ClipRect(
                  child: Stack(clipBehavior: Clip.none, children: [
                    Positioned(left: -from, top: 0, width: imgW, height: height, child: Image.asset(asset, fit: BoxFit.fill)),
                  ]),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PaneBackground extends StatelessWidget {
  final bool dark;
  final bool lavender;
  const _PaneBackground({required this.dark, required this.lavender});

  @override
  Widget build(BuildContext context) {
    final colors = dark
        ? const [Color(0xFF101522), Color(0xFF131A28)]
        : lavender
            ? const [Color(0xFFEEF1F7), Color(0xFFF7F8FC)]
            : const [Color(0xFFF7F8FC), Color(0xFFF2F4FA)];
    return DecoratedBox(
      decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: colors)),
      child: CustomPaint(painter: _SoftWaves(dark)),
    );
  }
}

class _SoftWaves extends CustomPainter {
  final bool dark;
  _SoftWaves(this.dark);

  @override
  void paint(Canvas canvas, Size size) {
    final c1 = const Color(0xFF7C5CFC).withValues(alpha: dark ? 0.10 : 0.08);
    final c2 = const Color(0xFF36C5F0).withValues(alpha: dark ? 0.06 : 0.06);
    canvas.drawCircle(Offset(size.width * 1.02, size.height * 0.05), size.shortestSide * 0.55,
        Paint()..shader = RadialGradient(colors: [c1, c1.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: Offset(size.width * 1.02, size.height * 0.05), radius: size.shortestSide * 0.55)));
    canvas.drawCircle(Offset(size.width * 0.85, size.height * 1.02), size.shortestSide * 0.6,
        Paint()..shader = RadialGradient(colors: [c2, c2.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: Offset(size.width * 0.85, size.height * 1.02), radius: size.shortestSide * 0.6)));
  }

  @override
  bool shouldRepaint(_SoftWaves old) => old.dark != dark;
}

class _ThemeToggle extends StatelessWidget {
  final bool dark;
  final ValueChanged<bool> onChanged;
  const _ThemeToggle({required this.dark, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    Widget pill(bool isDark, IconData icon) {
      final selected = dark == isDark;
      return GestureDetector(
        onTap: () => onChanged(isDark),
        child: AnimatedContainer(
          duration: kAnimFast,
          width: 40,
          height: 32,
          decoration: BoxDecoration(
            color: selected ? kPurple : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 18, color: selected ? Colors.white : (dark ? const Color(0xFF8E97AA) : const Color(0xFF737B8C))),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF171E2D) : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: dark ? const Color(0xFF263044) : const Color(0xFFE1E5EE)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [pill(false, Icons.wb_sunny_outlined), pill(true, Icons.nightlight_round)]),
    );
  }
}

/// "Create Your **Account**": the last word(s) in the brand purple.
class AuthTitle extends StatelessWidget {
  final String lead;
  final String accent;
  final AuthPalette p;
  const AuthTitle({super.key, required this.lead, required this.accent, required this.p});

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: '$lead ', style: TextStyle(color: p.title)),
        TextSpan(text: accent, style: TextStyle(color: p.accent)),
      ]),
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w700, height: 1.2, letterSpacing: -0.6),
    );
  }
}

class AuthField extends StatelessWidget {
  final String label;
  final String hint;
  final IconData icon;
  final TextEditingController controller;
  final AuthPalette p;
  final bool obscure;
  final VoidCallback? onToggleObscure;
  final ValueChanged<String>? onChanged;
  final TextInputType? keyboardType;
  final TextInputAction? action;
  final ValueChanged<String>? onSubmitted;

  const AuthField({
    super.key,
    required this.label,
    required this.hint,
    required this.icon,
    required this.controller,
    required this.p,
    this.obscure = false,
    this.onToggleObscure,
    this.onChanged,
    this.keyboardType,
    this.action,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    OutlineInputBorder border(Color c, [double w = 1]) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c, width: w));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: p.label)),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          obscureText: obscure,
          onChanged: onChanged,
          keyboardType: keyboardType,
          textInputAction: action,
          onSubmitted: onSubmitted,
          style: TextStyle(color: p.title, fontSize: 14),
          cursorColor: p.accent,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: p.hint),
            filled: true,
            fillColor: p.fieldFill,
            prefixIcon: Icon(icon, color: p.icon, size: 20),
            suffixIcon: onToggleObscure == null
                ? null
                : IconButton(
                    onPressed: onToggleObscure,
                    icon: Icon(obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined, color: p.icon, size: 20),
                  ),
            contentPadding: const EdgeInsets.symmetric(vertical: 15, horizontal: 14),
            border: border(p.fieldBorder),
            enabledBorder: border(p.fieldBorder),
            focusedBorder: border(p.accent, 1.5),
          ),
        ),
      ],
    );
  }
}

/// Purple gradient call-to-action with an optional trailing icon and a loading spinner.
class GradientButton extends StatelessWidget {
  final String text;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool loading;
  const GradientButton({super.key, required this.text, this.icon = Icons.arrow_forward_rounded, this.onPressed, this.loading = false});

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    return PressScale(
      child: Opacity(
        opacity: onPressed == null && !loading ? 0.55 : 1,
        child: Shimmer(active: loading, child: Container(
          height: 48,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: kPurple,
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: enabled ? onPressed : null,
              child: Center(
                child: loading
                    ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(text, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
                          if (icon != null) ...[const SizedBox(width: 10), Icon(icon, color: Colors.white, size: 20)],
                        ],
                      ),
              ),
            ),
          ),
        )),
      ),
    );
  }
}

class OutlineActionButton extends StatelessWidget {
  final String text;
  final IconData? icon;
  final VoidCallback onPressed;
  final AuthPalette p;
  const OutlineActionButton({super.key, required this.text, required this.onPressed, required this.p, this.icon});

  @override
  Widget build(BuildContext context) {
    return PressScale(
      child: SizedBox(
        height: 48,
        child: OutlinedButton(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            backgroundColor: p.fieldFill,
            side: BorderSide(color: p.fieldBorder),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[Icon(icon, color: p.title, size: 20), const SizedBox(width: 8)],
              Text(text, style: TextStyle(color: p.title, fontWeight: FontWeight.w600, fontSize: 15)),
            ],
          ),
        ),
      ),
    );
  }
}
