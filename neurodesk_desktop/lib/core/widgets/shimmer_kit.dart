import 'package:flutter/material.dart';
import '../animations.dart';
import '../theme.dart';

/// Sweeps a soft highlight across [child] while [active] (stays still, and costs nothing, when not).
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child, this.active = true, this.duration = const Duration(milliseconds: 1300)});
  final Widget child;
  final bool active;
  final Duration duration;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(vsync: this, duration: widget.duration);
    if (widget.active) _c.repeat();
  }

  @override
  void didUpdateWidget(Shimmer old) {
    super.didUpdateWidget(old);
    if (widget.active && !_c.isAnimating) _c.repeat();
    if (!widget.active && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return widget.child;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final glow = Colors.white.withValues(alpha: dark ? 0.35 : 0.55);
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcATop,
        shaderCallback: (r) {
          final t = _c.value * 2.4 - 0.7;
          return LinearGradient(
            begin: Alignment(-1 + t, -0.3),
            end: Alignment(0 + t, 0.3),
            colors: [Colors.transparent, glow, Colors.transparent],
            stops: const [0.0, 0.5, 1.0],
          ).createShader(r);
        },
        child: child,
      ),
    );
  }
}

/// A rounded block that shimmers: the placeholder for text, avatars and cards that are loading.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({super.key, this.width, this.height = 14, this.radius = 8});
  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Shimmer(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(color: dark ? const Color(0xFF26235A) : const Color(0xFFE5E7EB), borderRadius: BorderRadius.circular(radius)),
      ),
    );
  }
}

/// Stand-in for a list of cards while a screen loads (replaces a centred spinner).
class SkeletonList extends StatelessWidget {
  const SkeletonList({super.key, this.count = 4});
  final int count;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final list = _cards();
        // In a bounded area (a whole screen) clip instead of overflowing; inside a scroll view just lay out.
        return c.hasBoundedHeight ? ClipRect(child: SingleChildScrollView(physics: const NeverScrollableScrollPhysics(), child: list)) : list;
      });

  Widget _cards() => Padding(
        padding: const EdgeInsets.all(8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < count; i++)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.backgroundWhite,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppTheme.borderGrey),
              ),
              child: const Row(children: [
                SkeletonBox(width: 44, height: 44, radius: 14),
                SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SkeletonBox(height: 14),
                    SizedBox(height: 10),
                    SkeletonBox(width: 160, height: 11),
                  ]),
                ),
              ]),
            ),
        ]),
      );
}

/// Brand-gradient button. While [loading] (or while an async [onPressed] is running) it shows a spinner
/// and a shimmer sweep, and ignores taps. Set [outlined] for the quiet variant.
class ShimmerButton extends StatefulWidget {
  const ShimmerButton({super.key, required this.label, required this.onPressed, this.icon, this.loading = false, this.expand = false, this.outlined = false, this.height = 48});
  final String label;
  final Future<void> Function()? onPressed;
  final IconData? icon;
  final bool loading;
  final bool expand;
  final bool outlined;
  final double height;

  @override
  State<ShimmerButton> createState() => _ShimmerButtonState();
}

class _ShimmerButtonState extends State<ShimmerButton> {
  bool _running = false;

  bool get _busy => widget.loading || _running;

  Future<void> _tap() async {
    if (_busy || widget.onPressed == null) return;
    setState(() => _running = true);
    try {
      await widget.onPressed!();
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final fg = widget.outlined ? AppTheme.accent : Colors.white;
    final lead = _busy
        ? SizedBox(key: const ValueKey('s'), width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
        : (widget.icon != null ? Icon(widget.icon, key: const ValueKey('i'), color: fg, size: 18) : null);
    final content = Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
      if (lead != null) ...[AnimatedSwitcher(duration: kAnimFast, child: lead), const SizedBox(width: 8)],
      Flexible(child: Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w700))),
    ]);
    return PressScale(
      child: AnimatedOpacity(
        duration: kAnimFast,
        opacity: enabled ? 1 : 0.5,
        child: Shimmer(
          active: _busy,
          child: Material(
            color: Colors.transparent,
            child: Ink(
              height: widget.height,
              width: widget.expand ? double.infinity : null,
              decoration: BoxDecoration(
                gradient: widget.outlined ? null : AppTheme.brandGradient,
                borderRadius: BorderRadius.circular(14),
                border: widget.outlined ? Border.all(color: AppTheme.primaryBlue.withValues(alpha: 0.5)) : null,
                boxShadow: widget.outlined || !enabled ? null : [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.35), blurRadius: 16, offset: const Offset(0, 6))],
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: enabled && !_busy ? _tap : null,
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 22), child: Center(widthFactor: widget.expand ? null : 1, child: content)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
