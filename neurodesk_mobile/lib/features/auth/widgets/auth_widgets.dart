import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart';

bool isDarkTheme(BuildContext context) => Theme.of(context).brightness == Brightness.dark;

/// Soft lavender gradient in light mode, deep indigo glow in dark mode. Sits behind every auth screen.
class AuthBackground extends StatelessWidget {
  final Widget child;
  const AuthBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final dark = isDarkTheme(context);
    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF080719), Color(0xFF110C33), Color(0xFF241160)]
              : const [Color(0xFFFFFFFF), Color(0xFFF3EFFF), Color(0xFFE2D8FF)],
          stops: const [0, 0.55, 1],
        ),
      ),
      child: Stack(
        children: [
          if (dark)
            Positioned(
              top: -120,
              right: -80,
              child: Container(
                width: 320,
                height: 320,
                decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [const Color(0xFF6D4AFF).withValues(alpha: 0.35), Colors.transparent])),
              ),
            ),
          child,
        ],
      ),
    );
  }
}

/// App icon with the product name, as on the sign-in screen.
class BrandHeader extends StatelessWidget {
  final double logoHeight;
  const BrandHeader({super.key, this.logoHeight = 76});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.asset('assets/images/applogo.png', height: logoHeight, errorBuilder: (_, _, _) => Icon(Icons.psychology, size: logoHeight, color: AppTheme.primaryBlue)),
        const SizedBox(height: 4),
        Text.rich(TextSpan(children: [
          TextSpan(text: 'NeuroDesk ', style: TextStyle(color: AppTheme.textDark)),
          const TextSpan(text: 'AI', style: TextStyle(color: AppTheme.primaryBlue)),
        ]), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
      ],
    );
  }
}

/// "Create Your" / "Account" where the second line is purple.
class AccentTitle extends StatelessWidget {
  final String first;
  final String accent;
  const AccentTitle(this.first, this.accent, {super.key});

  @override
  Widget build(BuildContext context) {
    final dark = isDarkTheme(context);
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: '${tr(first)}\n', style: TextStyle(color: AppTheme.textDark)),
        TextSpan(text: tr(accent), style: TextStyle(color: dark ? const Color(0xFFB07CFF) : AppTheme.primaryBlue)),
      ]),
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800, height: 1.15),
    );
  }
}

/// Purple gradient call-to-action with a trailing arrow and a spinner while working.
class GradientButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool loading;
  final bool arrow;
  const GradientButton({super.key, required this.label, required this.onPressed, this.loading = false, this.arrow = true});

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    return PressScale(
      child: AnimatedOpacity(
        duration: kAnimFast,
        opacity: onPressed == null && !loading ? 0.5 : 1,
        child: Container(
          height: 56,
          decoration: BoxDecoration(
            gradient: AppTheme.brandGradient,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.35), blurRadius: 18, offset: const Offset(0, 8))],
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: enabled ? onPressed : null,
              child: Center(
                child: AnimatedSwitcher(
                  duration: kAnimFast,
                  child: loading
                      ? const SizedBox(key: ValueKey('l'), width: 24, height: 24, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
                      : Row(
                          key: const ValueKey('t'),
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(tr(label), style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
                            if (arrow) ...[const SizedBox(width: 8), const Icon(Icons.arrow_forward, color: Colors.white, size: 20)],
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A labelled text field with a leading icon, used on every auth screen.
class AuthField extends StatelessWidget {
  final String? label;
  final String hint;
  final IconData icon;
  final TextEditingController controller;
  final bool obscure;
  final Widget? suffix;
  final TextInputType? keyboard;
  final ValueChanged<String>? onChanged;
  final TextInputAction? action;
  final Iterable<String>? autofill;

  const AuthField({
    super.key,
    this.label,
    required this.hint,
    required this.icon,
    required this.controller,
    this.obscure = false,
    this.suffix,
    this.keyboard,
    this.onChanged,
    this.action,
    this.autofill,
  });

  @override
  Widget build(BuildContext context) {
    final dark = isDarkTheme(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label != null) ...[
          Text(tr(label!), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppTheme.textDark)),
          const SizedBox(height: 8),
        ],
        TextField(
          controller: controller,
          obscureText: obscure,
          keyboardType: keyboard,
          onChanged: onChanged,
          textInputAction: action,
          autofillHints: autofill,
          style: TextStyle(color: AppTheme.textDark, fontSize: 15.5),
          decoration: InputDecoration(
            hintText: hint,
            prefixIcon: Icon(icon, color: dark ? const Color(0xFFB9A6FF) : const Color(0xFF6B7280)),
            suffixIcon: suffix,
            fillColor: dark ? const Color(0xFF16143A) : Colors.white.withValues(alpha: 0.9),
          ),
        ),
      ],
    );
  }
}

/// Bottom line such as "Don't have an account? Sign up".
class SwitchLine extends StatelessWidget {
  final String text;
  final String action;
  final VoidCallback onTap;
  const SwitchLine({super.key, required this.text, required this.action, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('$text ', style: TextStyle(color: AppTheme.textLight, fontSize: 15)),
        GestureDetector(
          onTap: onTap,
          child: Text(tr(action), style: TextStyle(color: isDarkTheme(context) ? const Color(0xFFB9A6FF) : AppTheme.primaryBlue, fontWeight: FontWeight.w800, fontSize: 15)),
        ),
      ],
    );
  }
}
