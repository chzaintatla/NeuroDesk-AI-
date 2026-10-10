import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart';

bool isDark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

/// Brand purple that stays readable on the dark background.
Color accentOf(BuildContext c) => isDark(c) ? const Color(0xFFB9A6FF) : AppTheme.primaryBlue;

/// Soft page background used by the main screens: near-white lavender in light mode, deep indigo in dark mode.
class PageBackground extends StatelessWidget {
  final Widget child;
  const PageBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark ? const [Color(0xFF0A0920), Color(0xFF0F0C2E)] : const [Color(0xFFFFFFFF), Color(0xFFF4F1FF)],
        ),
      ),
      child: child,
    );
  }
}

/// The NeuroDesk robot in a round badge (chat avatar, headers).
class RobotAvatar extends StatelessWidget {
  final double size;
  const RobotAvatar({super.key, this.size = 40});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.08),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDark(context) ? const Color(0xFF1E1B4B) : const Color(0xFFEDE9FE),
        border: Border.all(color: AppTheme.primaryBlue.withValues(alpha: 0.35)),
      ),
      child: ClipOval(child: Image.asset('assets/images/Robot.png', fit: BoxFit.contain, errorBuilder: (_, _, _) => Icon(Icons.smart_toy, size: size * 0.6, color: AppTheme.primaryBlue))),
    );
  }
}

/// The robot floating inside a rotating gradient ring: "working on it".
class RobotRing extends StatefulWidget {
  final double size;
  final bool spinning;
  const RobotRing({super.key, this.size = 190, this.spinning = true});

  @override
  State<RobotRing> createState() => _RobotRingState();
}

class _RobotRingState extends State<RobotRing> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void initState() {
    super.initState();
    if (widget.spinning) _c.repeat();
  }

  @override
  void didUpdateWidget(RobotRing old) {
    super.didUpdateWidget(old);
    if (widget.spinning && !_c.isAnimating) _c.repeat();
    if (!widget.spinning && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: widget.size * 0.9,
            height: widget.size * 0.9,
            decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: dark ? 0.4 : 0.22), blurRadius: 40, spreadRadius: 4)]),
          ),
          AnimatedBuilder(
            animation: _c,
            builder: (_, _) => CustomPaint(
              size: Size.square(widget.size),
              painter: _RingPainter(turn: _c.value, track: dark ? const Color(0xFF2A2760) : const Color(0xFFE4DDFB)),
            ),
          ),
          Floating(child: Padding(padding: EdgeInsets.all(widget.size * 0.2), child: Image.asset('assets/images/Robot.png', fit: BoxFit.contain))),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double turn;
  final Color track;
  _RingPainter({required this.turn, required this.track});

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 9.0;
    final rect = Rect.fromLTWH(stroke, stroke, size.width - stroke * 2, size.height - stroke * 2);
    canvas.drawArc(rect, 0, math.pi * 2, false, Paint()..style = PaintingStyle.stroke..strokeWidth = stroke..color = track);
    final start = turn * math.pi * 2;
    final shader = SweepGradient(
      startAngle: 0,
      endAngle: math.pi * 1.5,
      colors: const [Color(0x006D4AFF), Color(0xFF8B5CF6), Color(0xFF6D4AFF)],
      transform: GradientRotation(start),
    ).createShader(rect);
    canvas.drawArc(rect, start, math.pi * 1.5, false, Paint()..style = PaintingStyle.stroke..strokeWidth = stroke..strokeCap = StrokeCap.round..shader = shader);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.turn != turn || old.track != track;
}

/// "All / Completed / Failed" style pill selector.
class FilterPills<T> extends StatelessWidget {
  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onChanged;
  const FilterPills({super.key, required this.options, required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: dark ? const Color(0xFF15133A) : const Color(0xFFEEEAFB), borderRadius: BorderRadius.circular(16)),
      child: Row(
        children: [
          for (final o in options)
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(o.$1),
                behavior: HitTestBehavior.opaque,
                child: AnimatedContainer(
                  duration: kAnimFast,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    gradient: o.$1 == selected ? AppTheme.brandGradient : null,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: o.$1 == selected ? [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 4))] : null,
                  ),
                  child: Text(tr(o.$2), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: o.$1 == selected ? Colors.white : AppTheme.textLight)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A rounded card in the app's surface colour.
class SoftCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  const SoftCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppTheme.border),
            boxShadow: dark ? null : [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.06), blurRadius: 16, offset: const Offset(0, 6))],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Keyword -> the icon and colour used for a task in lists.
({IconData icon, List<Color> colors}) iconForTask(String text) {
  final t = text.toLowerCase();
  if (RegExp(r'code|vs ?code|visual studio|programming|dev').hasMatch(t)) return (icon: Icons.code, colors: const [Color(0xFF38BDF8), Color(0xFF2563EB)]);
  if (RegExp(r'chrome|firefox|edge|brave|browser').hasMatch(t)) return (icon: Icons.public, colors: const [Color(0xFFFB7185), Color(0xFFF59E0B)]);
  if (RegExp(r'screenshot|screen').hasMatch(t)) return (icon: Icons.screenshot_monitor, colors: const [Color(0xFFFBBF24), Color(0xFFF97316)]);
  if (RegExp(r'clean|system|shutdown|restart|lock|sleep|volume').hasMatch(t)) return (icon: Icons.settings_rounded, colors: const [Color(0xFFF472B6), Color(0xFFE11D48)]);
  if (RegExp(r'report|document|doc|pdf|word|excel|presentation').hasMatch(t)) return (icon: Icons.description, colors: const [Color(0xFF34D399), Color(0xFF059669)]);
  if (RegExp(r'web|research|search|google|youtube|browse').hasMatch(t)) return (icon: Icons.language, colors: const [Color(0xFF34D399), Color(0xFF0D9488)]);
  if (RegExp(r'download|folder|file|organi[sz]e|move|copy').hasMatch(t)) return (icon: Icons.folder_rounded, colors: const [Color(0xFF60A5FA), Color(0xFF3B82F6)]);
  if (RegExp(r'mail|email|gmail|outlook').hasMatch(t)) return (icon: Icons.mail, colors: const [Color(0xFFA78BFA), Color(0xFF6D4AFF)]);
  return (icon: Icons.bolt, colors: const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)]);
}

/// A gradient rounded square holding an icon.
class GradientIcon extends StatelessWidget {
  final IconData icon;
  final List<Color> colors;
  final double size;
  const GradientIcon({super.key, required this.icon, required this.colors, this.size = 48});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(size * 0.3),
        boxShadow: [BoxShadow(color: colors.last.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 4))],
      ),
      child: Icon(icon, color: Colors.white, size: size * 0.55),
    );
  }
}
