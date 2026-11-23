import 'dart:io' show Platform;
import 'dart:ui' show ImageFilter;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:neurodesk/core/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/dashboard/widgets/pc_sheet.dart';

/// The app's shared look (the same as Home and Chat): gradient background with drifting orbs,
/// glass cards, gradient icon tiles, a transparent app bar with a glass back button and the PC chip,
/// and a segmented control with a sliding gradient pill.

bool _dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

/// Brand purple → blue.
const kBrandGradient = LinearGradient(colors: [AccentColor(0), AccentColor(1)], begin: Alignment.topLeft, end: Alignment.bottomRight);

/// Colours per tool category (start, end of the tile gradient).
class NeuroColors {
  static const files = [Color(0xFF34D399), Color(0xFF059669)];
  static const apps = [Color(0xFFFBBF24), Color(0xFFF97316)];
  static const web = [Color(0xFF38BDF8), Color(0xFF2563EB)];
  static const system = [Color(0xFFA78BFA), Color(0xFF7C3AED)];
  static const screen = [Color(0xFF818CF8), Color(0xFF4F46E5)];
  static const automation = [Color(0xFFFB923C), Color(0xFFEA580C)];
  static const email = [Color(0xFFF472B6), Color(0xFFDB2777)];
  static const habits = [Color(0xFF2DD4BF), Color(0xFF0D9488)];
  static const schedules = [Color(0xFF22D3EE), Color(0xFF0891B2)];
  static const amber = [Color(0xFFFBBF24), Color(0xFFD97706)];
  static const danger = [Color(0xFFF87171), Color(0xFFDC2626)];

  static Color title(BuildContext c) => _dark(c) ? const Color(0xFFF4F4FF) : const Color(0xFF1E1B4B);
  static Color body(BuildContext c) => _dark(c) ? const Color(0xFFE5E7F5) : const Color(0xFF1F2937);
  static Color muted(BuildContext c) => _dark(c) ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280);
  static Color border(BuildContext c) => _dark(c) ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF);
  static Color glass(BuildContext c) => (_dark(c) ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.85);
  static Color accent(BuildContext c) => _dark(c) ? const AccentColor(3) : const AccentColor(0);
}

/// Home's gradient (light #F5F3FF → #EEF2FF → #F0F9FF, dark #0A0618 → #140B33 → #0B1730) with a purple orb
/// top-right and a cyan orb bottom-left, drifting slowly (still when the phone asks for reduced motion).
class NeuroBackground extends StatefulWidget {
  const NeuroBackground({super.key});

  @override
  State<NeuroBackground> createState() => _NeuroBackgroundState();
}

class _NeuroBackgroundState extends State<NeuroBackground> with SingleTickerProviderStateMixin {
  late final _drift = AnimationController(vsync: this, duration: const Duration(seconds: 7));

  // widget tests wait for animations to finish; an endless drift would never let them
  static final _inTest = !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_inTest || MediaQuery.disableAnimationsOf(context)) {
      _drift.stop();
    } else if (!_drift.isAnimating) {
      _drift.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = _dark(context);
    Widget orb(Color c, double d, double opacity) => Container(
          width: d,
          height: d,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [c.withValues(alpha: opacity), c.withValues(alpha: opacity * 0.5), c.withValues(alpha: 0)], stops: const [0, 0.45, 1]),
          ),
        );
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark ? const [Color(0xFF0A0618), Color(0xFF140B33), Color(0xFF0B1730)] : const [Color(0xFFF5F3FF), Color(0xFFEEF2FF), Color(0xFFF0F9FF)],
          ),
        ),
        child: AnimatedBuilder(
          animation: _drift,
          builder: (_, _) {
            final o = -14 + 28 * Curves.easeInOut.transform(_drift.value);
            return Stack(children: [
              Positioned(right: -160 + o, top: -120 - o * 0.5, child: orb(const Color(0xFFA78BFA), 440, 0.30)),
              Positioned(left: -180 - o * 0.7, bottom: -140 + o * 0.6, child: orb(const Color(0xFF67E8F9), 420, 0.20)),
            ]);
          },
        ),
      ),
    );
  }
}

/// White glass card: 85% fill + blur, 20px radius, 1px #E0E7FF border, soft indigo shadow; scales to 0.97 when pressed.
class GlassCard extends StatefulWidget {
  const GlassCard({super.key, required this.child, this.onTap, this.onLongPress, this.padding = const EdgeInsets.all(16), this.radius = 20, this.borderColor, this.color, this.gradient, this.blur = true});
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? borderColor;
  final Color? color;
  final Gradient? gradient;
  final bool blur; // off inside long lists: a blur per row is expensive

  @override
  State<GlassCard> createState() => _GlassCardState();
}

class _GlassCardState extends State<GlassCard> {
  bool _down = false;

  void _set(bool v) {
    if (widget.onTap != null && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(widget.radius);
    Widget box = Container(
      padding: widget.padding,
      decoration: BoxDecoration(
        color: widget.gradient == null ? (widget.color ?? NeuroColors.glass(context)) : null,
        gradient: widget.gradient,
        borderRadius: r,
        border: widget.gradient == null ? Border.all(color: widget.borderColor ?? NeuroColors.border(context)) : null,
      ),
      child: Material(type: MaterialType.transparency, child: widget.child), // list tiles and ink inside paint on the card
    );
    if (widget.blur && widget.gradient == null) {
      box = ClipRRect(borderRadius: r, child: BackdropFilter(filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14), child: box));
    }
    return GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      child: AnimatedScale(
        scale: _down ? 0.97 : 1,
        duration: const Duration(milliseconds: 120),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: r,
            boxShadow: _dark(context) ? null : [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.08), blurRadius: 24, offset: const Offset(0, 8))],
          ),
          child: box,
        ),
      ),
    );
  }
}

/// A 44px rounded square with a gradient fill and a white icon (or a spinner while busy).
class IconTile extends StatelessWidget {
  const IconTile({super.key, required this.icon, required this.colors, this.size = 44, this.busy = false, this.letter});
  final IconData icon;
  final List<Color> colors;
  final double size;
  final bool busy;
  final String? letter; // shows a letter instead of the icon (apps without a known icon)

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(size * 0.3),
          boxShadow: [BoxShadow(color: colors.last.withValues(alpha: 0.3), blurRadius: 10, offset: const Offset(0, 4))],
        ),
        alignment: Alignment.center,
        child: AnimatedSwitcher(
          duration: kAnimFast,
          child: busy
              ? SizedBox(key: const ValueKey('b'), width: size * 0.42, height: size * 0.42, child: const CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
              : letter != null
                  ? Text(letter!, key: const ValueKey('l'), style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: size * 0.42))
                  : Icon(icon, key: const ValueKey('i'), color: Colors.white, size: size * 0.5),
        ),
      );
}

/// Glass back button (40px circle). Its tooltip shows on long-press only.
class GlassBackButton extends StatelessWidget {
  const GlassBackButton({super.key, this.onPressed, this.icon = Icons.arrow_back_rounded});
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tr('Back'),
        triggerMode: TooltipTriggerMode.longPress,
        child: GestureDetector(
          onTap: onPressed ?? () => Navigator.of(context).maybePop(),
          child: ClipOval(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: Container(
                width: 40,
                height: 40,
                child: Icon(icon, size: 20, color: NeuroColors.title(context), semanticLabel: tr('Back')),
              ),
            ),
          ),
        ),
      );
}

/// The one subtitle of every screen: a dot and the connected PC's name and state (grey dot when it is offline). Tapping it opens the
/// PC's bottom sheet, the same one the Home screen opens.
class PcSubtitle extends ConsumerWidget {
  const PcSubtitle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devices = ref.watch(deviceViewModelProvider).value ?? const [];
    final pc = ref.watch(pcStatusProvider);
    final name = devices.isNotEmpty ? devices.first.deviceName : tr('No PC paired');
    final on = devices.isNotEmpty && pc.reachable;
    final dot = on ? const Color(0xFF10B981) : const Color(0xFF9CA3AF);
    return GestureDetector(
      key: const ValueKey('pc_subtitle'),
      behavior: HitTestBehavior.opaque,
      onTap: () => showPcSheet(context, ref),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: dot)),
          const SizedBox(width: 6),
          Flexible(
            child: Text(devices.isNotEmpty ? '$name · ${tr(pc.label)}' : name,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: NeuroColors.muted(context))),
          ),
          const SizedBox(width: 2),
          Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: NeuroColors.muted(context)),
        ]),
      ),
    );
  }
}

/// The heading of a main screen (Tools, History, Profile): the title at 22 / w600 and the connected PC as its only subtitle.
class ScreenTitle extends StatelessWidget {
  const ScreenTitle(this.title, {super.key, this.showPc = true});
  final String title;
  final bool showPc;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(tr(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
        if (showPc) const PcSubtitle(),
      ]);
}

/// A sub-screen: gradient background, glass back button, title (22 / w600), the connected PC as its only subtitle (tap: the PC's
/// sheet), and optional actions on the right. The back button and the title are 16px apart. The body sits below, in the safe area.
class NeuroScaffold extends StatelessWidget {
  const NeuroScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions = const [],
    this.showPc = true,
    this.onBack,
    this.backIcon = Icons.arrow_back_rounded,
    this.floatingActionButton,
    this.bottom,
  });
  final String title;
  final Widget body;
  final List<Widget> actions;
  final bool showPc;
  final VoidCallback? onBack;
  final IconData backIcon;
  final Widget? floatingActionButton;
  final Widget? bottom; // pinned under the body (a sticky button)

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: floatingActionButton,
      body: Stack(children: [
        const Positioned.fill(child: NeuroBackground()),
        SafeArea(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                GlassBackButton(onPressed: onBack, icon: backIcon),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
                    if (showPc) const PcSubtitle(),
                  ]),
                ),
                ...actions,
              ]),
            ),
            Expanded(child: body),
            ?bottom,
          ]),
        ),
      ]),
    );
  }
}

/// Segmented control with a gradient pill that slides to the selected option.
class SegmentedPill<T> extends StatelessWidget {
  const SegmentedPill({super.key, required this.options, required this.selected, required this.onChanged, this.height = 44});
  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onChanged;
  final double height;

  @override
  Widget build(BuildContext context) {
    final i = options.indexWhere((o) => o.$1 == selected).clamp(0, options.length - 1);
    return Container(
      height: height,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: NeuroColors.glass(context), borderRadius: BorderRadius.circular(height / 2), border: Border.all(color: NeuroColors.border(context))),
      child: LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth / options.length;
        return Stack(children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            left: w * i,
            top: 0,
            bottom: 0,
            width: w,
            child: Container(
              decoration: BoxDecoration(
                gradient: kBrandGradient,
                borderRadius: BorderRadius.circular(height / 2),
                boxShadow: [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.3), blurRadius: 10, offset: const Offset(0, 3))],
              ),
            ),
          ),
          Row(children: [
            for (final o in options)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onChanged(o.$1),
                  child: Center(
                    child: AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 200),
                      style: DefaultTextStyle.of(context).style.copyWith(fontSize: 14, fontWeight: FontWeight.w700, color: o.$1 == selected ? Colors.white : NeuroColors.muted(context)),
                      child: Text(tr(o.$2), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),
              ),
          ]),
        ]);
      }),
    );
  }
}

/// Chip: white glass with a soft border when off, purple → blue gradient with white text when on.
class NeuroChip extends StatelessWidget {
  const NeuroChip({super.key, required this.label, required this.selected, required this.onTap, this.icon});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => PressScale(
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: kAnimFast,
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              gradient: selected ? kBrandGradient : null,
              color: selected ? null : NeuroColors.glass(context),
              borderRadius: BorderRadius.circular(19),
              border: selected ? null : Border.all(color: NeuroColors.border(context)),
              boxShadow: selected ? [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.3), blurRadius: 10, offset: const Offset(0, 4))] : null,
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 16, color: selected ? Colors.white : NeuroColors.accent(context)), const SizedBox(width: 6)],
              Text(tr(label), style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: selected ? Colors.white : (_dark(context) ? const Color(0xFFD1D5F0) : const Color(0xFF4B5563)))),
            ]),
          ),
        ),
      );
}

/// "Safe", "Power", "Recent": a small section title.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(children: [
          Expanded(child: Text(tr(text), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: NeuroColors.title(context)))),
          ?trailing,
        ]),
      );
}

/// Action card for the action grids: gradient tile top-left, title, one-line hint; spinner on the tile while it runs.
class ActionCard extends StatelessWidget {
  const ActionCard({super.key, required this.icon, required this.colors, required this.title, this.hint, this.onTap, this.busy = false, this.height = 112});
  final IconData icon;
  final List<Color> colors;
  final String title;
  final String? hint;
  final VoidCallback? onTap;
  final bool busy;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        child: GlassCard(
          onTap: onTap,
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            IconTile(icon: icon, colors: colors, size: 40, busy: busy),
            const Spacer(),
            Text(tr(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
            if (hint != null) Text(tr(hint!), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
          ]),
        ),
      );
}

/// "Need something else? Describe it" → [onTap] (opens the chat).
class AskAiCard extends StatelessWidget {
  const AskAiCard({super.key, required this.onTap, this.text = 'Need something else? Describe it'});
  final VoidCallback onTap;
  final String text;

  @override
  Widget build(BuildContext context) => GlassCard(
        onTap: onTap,
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          const IconTile(icon: Icons.auto_awesome, colors: [Color(0xFFA78BFA), Color(0xFF4F46E5)], size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Ask AI'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
              Text(tr(text), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
            ]),
          ),
          Icon(Icons.arrow_forward_rounded, color: NeuroColors.accent(context)),
        ]),
      );
}

/// Glass search field, 52px, icon aligned in the middle.
class GlassSearchField extends StatelessWidget {
  const GlassSearchField({super.key, required this.hint, this.controller, this.onChanged, this.onSubmitted, this.trailing});
  final String hint;
  final TextEditingController? controller;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Container(
        height: 52,
        decoration: BoxDecoration(color: NeuroColors.glass(context), borderRadius: BorderRadius.circular(16), border: Border.all(color: NeuroColors.border(context))),
        child: Row(children: [
          const SizedBox(width: 14),
          Icon(Icons.search_rounded, size: 22, color: NeuroColors.muted(context)),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              textInputAction: TextInputAction.search,
              style: TextStyle(fontSize: 15, color: NeuroColors.body(context)),
              decoration: InputDecoration(
                hintText: hint,
                hintMaxLines: 1,
                isDense: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          ?trailing,
          const SizedBox(width: 4),
        ]),
      );
}

/// Run button: 40px gradient circle with a white play icon → spinner → ✓.
class RunButton extends StatelessWidget {
  const RunButton({super.key, required this.state, this.onTap});
  final int state; // 0 idle, 1 running, 2 done
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => PressScale(
        child: GestureDetector(
          onTap: state == 0 ? onTap : null,
          child: AnimatedContainer(
            duration: kAnimFast,
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: state == 2 ? const LinearGradient(colors: [Color(0xFF34D399), Color(0xFF059669)]) : kBrandGradient,
              boxShadow: [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: onTap == null ? 0 : 0.35), blurRadius: 10, offset: const Offset(0, 4))],
            ),
            child: AnimatedSwitcher(
              duration: kAnimFast,
              transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
              child: switch (state) {
                1 => const Padding(key: ValueKey(1), padding: EdgeInsets.all(11), child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white)),
                2 => const Icon(Icons.check_rounded, key: ValueKey(2), color: Colors.white, size: 22),
                _ => Icon(Icons.play_arrow_rounded, key: const ValueKey(0), color: Colors.white, size: 24, semanticLabel: tr('Run')),
              },
            ),
          ),
        ),
      );
}

/// Gradient extended button (FAB / sticky button) with a glow.
class GradientPillButton extends StatelessWidget {
  const GradientPillButton({super.key, required this.label, required this.onTap, this.icon, this.height = 52, this.loading = false, this.expand = false});
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final double height;
  final bool loading;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null && !loading;
    return PressScale(
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: AnimatedOpacity(
          duration: kAnimFast,
          opacity: onTap == null ? 0.5 : 1,
          child: Container(
            height: height,
            width: expand ? double.infinity : null,
            padding: EdgeInsets.symmetric(horizontal: expand ? 12 : 22),
            decoration: BoxDecoration(
              gradient: kBrandGradient,
              borderRadius: BorderRadius.circular(height / 2),
              boxShadow: onTap == null ? null : [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.4), blurRadius: 18, offset: const Offset(0, 6))],
            ),
            child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
              if (loading)
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
              else ...[
                if (icon != null) ...[Icon(icon, color: Colors.white, size: 20), const SizedBox(width: 8)],
                Flexible(child: Text(tr(label), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700))),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// Sentence case for labels coming from the server ("show the pc's drives" → "Show the PC's drives").
String sentenceCase(String s) {
  final t = s.trim();
  if (t.isEmpty) return t;
  final fixed = t.replaceAllMapped(RegExp(r"\bpc\b", caseSensitive: false), (_) => 'PC');
  return fixed[0].toUpperCase() + fixed.substring(1);
}

/// Toast for an action's outcome: "✓ Screenshot taken" or "✕ Couldn't reach PC" with an optional Retry.
void showActionResult(BuildContext context, String message, {bool ok = true, VoidCallback? retry}) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    content: Text('${ok ? '✓' : '✕'}  $message'),
    action: retry == null ? null : SnackBarAction(label: tr('Retry'), textColor: const Color(0xFFC4B5FD), onPressed: retry),
  ));
}
