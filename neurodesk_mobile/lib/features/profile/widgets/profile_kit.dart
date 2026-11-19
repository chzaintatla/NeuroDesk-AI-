import 'dart:math' as math;
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';

/// Pieces shared by the Profile tab and its sub-screens: grouped glass sections with 56px rows,
/// a gradient switch, the rotating avatar ring, a pulsing status dot, a hold-to-confirm button and
/// glass bottom sheets / confirmation dialogs.

const kChevronGrey = Color(0xFF9CA3AF);
const kDangerRed = Color(0xFFDC2626);
const kDangerBorder = Color(0xFFFCA5A5);

/// "ACCOUNT", "PREFERENCES": the small header above a group.
class GroupHeader extends StatelessWidget {
  const GroupHeader(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(6, 0, 6, 8),
        child: Text(tr(text).toUpperCase(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: NeuroColors.muted(context))),
      );
}

/// One glass card holding rows, with 1px dividers that start after the icon tile.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, this.header, required this.children, this.dividerIndent = 70});
  final String? header;
  final List<Widget> children;
  final double dividerIndent;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (header != null) GroupHeader(header!),
        GlassCard(
          padding: EdgeInsets.zero,
          child: Column(children: [
            for (var i = 0; i < children.length; i++) ...[
              children[i],
              if (i != children.length - 1) Divider(height: 1, thickness: 1, indent: dividerIndent, color: NeuroColors.border(context)),
            ],
          ]),
        ),
      ]);
}

/// A 56px row: 40px gradient tile, title (and optional subtitle), the current value, chevron #9CA3AF.
/// The value keeps its full width; a long title shortens instead.
class SettingsRow extends StatelessWidget {
  const SettingsRow({super.key, required this.icon, required this.colors, required this.title, this.subtitle, this.value, this.trailing, this.onTap, this.danger = false, this.chevron = true});
  final IconData icon;
  final List<Color> colors;
  final String title;
  final String? subtitle;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool danger;
  final bool chevron;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 12, 8),
            child: Row(children: [
              IconTile(icon: icon, colors: danger ? NeuroColors.danger : colors, size: 40),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(tr(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: danger ? kDangerRed : NeuroColors.title(context))),
                  if (subtitle != null) Text(tr(subtitle!), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
                ]),
              ),
              if (value != null) ...[
                const SizedBox(width: 8),
                Text(value!, maxLines: 1, softWrap: false, style: TextStyle(fontSize: 14, color: NeuroColors.muted(context))),
              ],
              if (trailing != null) ...[const SizedBox(width: 8), trailing!],
              if (chevron && onTap != null && trailing == null) ...[const SizedBox(width: 4), const Icon(Icons.chevron_right_rounded, color: kChevronGrey, size: 22)],
            ]),
          ),
        ),
      );
}

/// A switch whose track fills with the brand gradient when on.
class GradientSwitch extends StatelessWidget {
  const GradientSwitch({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
        toggled: value,
        enabled: onChanged != null,
        child: GestureDetector(
          onTap: onChanged == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onChanged!(!value);
                },
          child: AnimatedOpacity(
            duration: kAnimFast,
            opacity: onChanged == null ? 0.45 : 1,
            child: AnimatedContainer(
              duration: kAnimFast,
              curve: Curves.easeOutCubic,
              width: 50,
              height: 30,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                gradient: value ? kBrandGradient : null,
                color: value ? null : NeuroColors.border(context),
                borderRadius: BorderRadius.circular(15),
                boxShadow: value ? [BoxShadow(color: const AccentColor(1).withValues(alpha: 0.3), blurRadius: 8, offset: const Offset(0, 3))] : null,
              ),
              child: AnimatedAlign(
                duration: kAnimFast,
                curve: Curves.easeOutCubic,
                alignment: value ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
                child: Container(width: 24, height: 24, decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 4, offset: Offset(0, 1))])),
              ),
            ),
          ),
        ),
      );
}

/// A row with a title, a description under it and a gradient switch.
class ToggleRow extends StatelessWidget {
  const ToggleRow({super.key, required this.title, required this.value, required this.onChanged, this.description, this.icon, this.colors});
  final String title;
  final String? description;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final IconData? icon;
  final List<Color>? colors;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 14, 12),
          child: Row(children: [
            if (icon != null) ...[IconTile(icon: icon!, colors: colors ?? NeuroColors.system, size: 40), const SizedBox(width: 14)],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(title), style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
                if (description != null) ...[
                  const SizedBox(height: 2),
                  Text(tr(description!), style: TextStyle(fontSize: 12.5, height: 1.35, color: NeuroColors.muted(context))),
                ],
              ]),
            ),
            const SizedBox(width: 12),
            GradientSwitch(value: value, onChanged: onChanged),
          ]),
        ),
      );
}

/// A purple → cyan ring that turns slowly (one turn in 8 s) around [child]. Still when the phone asks
/// for reduced motion.
class RotatingGradientRing extends StatefulWidget {
  const RotatingGradientRing({super.key, required this.child, required this.size, this.width = 3.5, this.gap = 3});
  final Widget child;
  final double size; // of the child
  final double width;
  final double gap;

  @override
  State<RotatingGradientRing> createState() => _RotatingGradientRingState();
}

class _RotatingGradientRingState extends State<RotatingGradientRing> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(seconds: 8));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.stop();
    } else if (!_c.isAnimating) {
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
    final outer = widget.size + 2 * (widget.width + widget.gap);
    return SizedBox(
      width: outer,
      height: outer,
      child: Stack(alignment: Alignment.center, children: [
        RotationTransition(
          turns: _c,
          child: Container(
            width: outer,
            height: outer,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(colors: [AccentColor(0), Color(0xFF22D3EE), AccentColor(1), AccentColor(0)]),
            ),
          ),
        ),
        Container(
          width: widget.size + 2 * widget.gap,
          height: widget.size + 2 * widget.gap,
          decoration: BoxDecoration(shape: BoxShape.circle, color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF140B33) : Colors.white),
        ),
        widget.child,
      ]),
    );
  }
}

/// A dot that pulses (a soft halo grows and fades) while [pulse] is on.
class PulsingDot extends StatefulWidget {
  const PulsingDot({super.key, required this.color, this.size = 8, this.pulse = true});
  final Color color;
  final double size;
  final bool pulse;

  @override
  State<PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<PulsingDot> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  void _sync() {
    if (widget.pulse && !MediaQuery.disableAnimationsOf(context)) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(PulsingDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: widget.size * 2.2,
        height: widget.size * 2.2,
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, _) => Stack(alignment: Alignment.center, children: [
            if (widget.pulse)
              Container(
                width: widget.size * (1 + 1.2 * _c.value),
                height: widget.size * (1 + 1.2 * _c.value),
                decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color.withValues(alpha: 0.45 * (1 - _c.value))),
              ),
            Container(width: widget.size, height: widget.size, decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color)),
          ]),
        ),
      );
}

/// "● Connected": a tinted pill with a (pulsing) dot.
class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.color, this.pulse = false});
  final String label;
  final Color color;
  final bool pulse;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: kAnimFast,
        padding: const EdgeInsetsDirectional.fromSTEB(6, 3, 12, 3),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20), border: Border.all(color: color.withValues(alpha: 0.35))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          PulsingDot(color: color, size: 7, pulse: pulse),
          const SizedBox(width: 2),
          Text(tr(label), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color)),
        ]),
      );
}

/// Press and hold for [duration]: a red fill grows across the button, and [onConfirmed] runs when it is full.
/// Letting go early empties it again.
class HoldToConfirmButton extends StatefulWidget {
  const HoldToConfirmButton({super.key, required this.label, required this.onConfirmed, this.duration = const Duration(milliseconds: 1500), this.icon = Icons.stop_circle_rounded});
  final String label;
  final VoidCallback onConfirmed;
  final Duration duration;
  final IconData icon;

  @override
  State<HoldToConfirmButton> createState() => _HoldToConfirmButtonState();
}

class _HoldToConfirmButtonState extends State<HoldToConfirmButton> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: widget.duration)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        HapticFeedback.heavyImpact();
        widget.onConfirmed();
      }
    });

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _down() {
    HapticFeedback.lightImpact();
    _c.forward();
  }

  void _up() {
    if (_c.status != AnimationStatus.completed) _c.animateBack(0, duration: const Duration(milliseconds: 250));
  }

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: tr(widget.label),
        onTap: widget.onConfirmed, // screen readers cannot hold: a double-tap confirms
        child: GestureDetector(
          onTapDown: (_) => _down(),
          onTapUp: (_) => _up(),
          onTapCancel: _up,
          child: Container(
            height: 56,
            decoration: BoxDecoration(color: kDangerRed.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(16), border: Border.all(color: kDangerBorder)),
            clipBehavior: Clip.antiAlias,
            child: AnimatedBuilder(
              animation: _c,
              builder: (_, _) => Stack(children: [
                FractionallySizedBox(
                  widthFactor: _c.value,
                  heightFactor: 1,
                  alignment: AlignmentDirectional.centerStart,
                  child: const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: [Color(0xFFF87171), kDangerRed]))),
                ),
                Center(
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(widget.icon, color: _c.value > 0.5 ? Colors.white : kDangerRed),
                    const SizedBox(width: 8),
                    Text(tr(widget.label), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: _c.value > 0.5 ? Colors.white : kDangerRed)),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      );
}

/// A bottom sheet in the app's glass look with a drag handle; [builder] gives the content.
Future<T?> showGlassSheet<T>(BuildContext context, {required WidgetBuilder builder, bool scrollable = false}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final dark = Theme.of(ctx).brightness == Brightness.dark;
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Container(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.9),
              decoration: BoxDecoration(
                color: (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.94),
                border: Border(top: BorderSide(color: NeuroColors.border(ctx))),
              ),
              child: SafeArea(
                top: false,
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const SizedBox(height: 10),
                  Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: NeuroColors.border(ctx), borderRadius: BorderRadius.circular(3)))),
                  Flexible(child: scrollable ? SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 14, 20, 20), child: builder(ctx)) : Padding(padding: const EdgeInsets.fromLTRB(20, 14, 20, 20), child: builder(ctx))),
                ]),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// A rounded confirmation dialog. Returns true when the user confirmed.
Future<bool> confirmAction(BuildContext context, {required String title, required String message, required String confirmLabel, bool danger = true, IconData? icon}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      icon: icon == null ? null : Icon(icon, color: danger ? kDangerRed : NeuroColors.accent(ctx), size: 30),
      title: Text(tr(title), textAlign: TextAlign.center),
      content: Text(tr(message), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(ctx), height: 1.4)),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'))),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: danger ? kDangerRed : const AccentColor(2), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(tr(confirmLabel)),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// The outlined red button (transparent fill, 1px #FCA5A5 border).
class DangerOutlineButton extends StatelessWidget {
  const DangerOutlineButton({super.key, required this.label, required this.icon, required this.onPressed, this.height = 52});
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: kDangerRed,
            backgroundColor: Colors.transparent,
            side: const BorderSide(color: kDangerBorder),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          onPressed: onPressed,
          icon: Icon(icon, size: 20),
          label: Text(tr(label), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        ),
      );
}

/// A glass outline button the same height as [GradientPillButton] next to it.
class GlassOutlineButton extends StatelessWidget {
  const GlassOutlineButton({super.key, required this.label, required this.icon, required this.onPressed, this.height = 48});
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final double height;

  @override
  Widget build(BuildContext context) => PressScale(
        child: GestureDetector(
          onTap: onPressed,
          child: Container(
            height: height,
            decoration: BoxDecoration(color: NeuroColors.glass(context), borderRadius: BorderRadius.circular(height / 2), border: Border.all(color: NeuroColors.border(context))),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 20, color: NeuroColors.accent(context)),
              const SizedBox(width: 8),
              Flexible(child: Text(tr(label), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: NeuroColors.title(context)))),
            ]),
          ),
        ),
      );
}

/// An email on one line that never loses its domain: "mzainulabidin…@gmail.com" when it is too wide.
class MiddleTruncatedEmail extends StatelessWidget {
  const MiddleTruncatedEmail(this.email, {super.key, required this.style});
  final String email;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final scaler = MediaQuery.textScalerOf(context);
        final direction = Directionality.of(context);
        bool fits(String s) {
          final p = TextPainter(text: TextSpan(text: s, style: style), textDirection: direction, textScaler: scaler, maxLines: 1)..layout();
          return p.width <= box.maxWidth;
        }

        var shown = email;
        for (var max = email.length - 1; !fits(shown) && max > 4; max--) {
          shown = middleTruncateEmail(email, max);
        }
        return Tooltip(message: email, child: Text(shown, maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis, style: style));
      });
}

/// "mzainulabidin…@gmail.com": keeps the domain and shortens the name part when [email] is too long for [max].
String middleTruncateEmail(String email, int max) {
  if (email.length <= max) return email;
  final at = email.indexOf('@');
  if (at <= 0) return '${email.substring(0, max - 1)}…';
  final domain = email.substring(at);
  final keep = math.max(3, max - domain.length - 1);
  return '${email.substring(0, math.min(keep, at))}…$domain';
}

/// Glass text field with a label above it.
class GlassField extends StatelessWidget {
  const GlassField({super.key, required this.label, this.controller, this.onChanged, this.readOnly = false, this.hint, this.prefix, this.suffix, this.keyboardType, this.errorText, this.maxLines = 1, this.maxLength, this.capitalization = TextCapitalization.none, this.inputFormatters});
  final String label;
  final TextEditingController? controller;
  final ValueChanged<String>? onChanged;
  final bool readOnly;
  final String? hint;
  final Widget? prefix;
  final Widget? suffix;
  final TextInputType? keyboardType;
  final String? errorText;
  final int maxLines;
  final int? maxLength;
  final TextCapitalization capitalization;
  final List<TextInputFormatter>? inputFormatters;

  @override
  Widget build(BuildContext context) {
    OutlineInputBorder b(Color c, [double w = 1]) => OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: c, width: w));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8), child: Text(tr(label), style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: NeuroColors.muted(context)))),
      TextField(
        controller: controller,
        onChanged: onChanged,
        readOnly: readOnly,
        keyboardType: keyboardType,
        maxLines: maxLines,
        maxLength: maxLength,
        textCapitalization: capitalization,
        inputFormatters: inputFormatters,
        style: TextStyle(fontSize: 15.5, color: readOnly ? NeuroColors.muted(context) : NeuroColors.body(context)),
        decoration: InputDecoration(
          hintText: hint == null ? null : tr(hint!),
          errorText: errorText == null ? null : tr(errorText!),
          filled: true,
          fillColor: NeuroColors.glass(context),
          prefixIcon: prefix,
          suffixIcon: suffix,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          border: b(NeuroColors.border(context)),
          enabledBorder: b(NeuroColors.border(context)),
          focusedBorder: b(const AccentColor(0), 1.6),
        ),
      ),
    ]);
  }
}
