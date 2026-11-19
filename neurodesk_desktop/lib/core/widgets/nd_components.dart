import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme.dart';

/// Shared NeuroDesk design-system pieces (see design/neurodesk-design-system.html).

/// Bordered surface panel. Use for sections, not for every block.
class NdCard extends StatelessWidget {
  final String? title;
  final Widget? trailing;
  final List<Widget> children;
  final EdgeInsets padding;
  const NdCard({super.key, this.title, this.trailing, required this.children, this.padding = const EdgeInsets.all(20)});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: padding,
        decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(AppTheme.rLg), border: Border.all(color: AppTheme.borderGrey)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (title != null) ...[
            Row(children: [
              Expanded(child: Text(title!, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: AppTheme.textDark))),
              ?trailing,
            ]),
            const SizedBox(height: 12),
          ],
          ...children,
        ]),
      );
}

/// Small uppercase label above a group.
class NdEyebrow extends StatelessWidget {
  final String text;
  const NdEyebrow(this.text, {super.key});
  @override
  Widget build(BuildContext context) =>
      Text(text.toUpperCase(), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.8, color: AppTheme.textLight));
}

/// Rounded square holding an icon; [tone] picks accent / cyan / neutral.
class NdIconTile extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double size;
  const NdIconTile(this.icon, {super.key, this.color, this.size = 32});
  @override
  Widget build(BuildContext context) {
    final c = color ?? AppTheme.textLight;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color == null ? AppTheme.fill : c.withValues(alpha: AppTheme.dark ? 0.16 : 0.12), borderRadius: BorderRadius.circular(9)),
      child: Icon(icon, size: size * 0.5, color: c),
    );
  }
}

/// Pill with a dot and a label: status is never colour alone.
class NdBadge extends StatelessWidget {
  final String label;
  final Color color;
  const NdBadge(this.label, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: color.withValues(alpha: AppTheme.dark ? 0.16 : 0.12), borderRadius: BorderRadius.circular(999)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: color)),
        ]),
      );
}

/// The AI command box: multi-line field over a toolbar with an accent send button.
class NdCommandInput extends StatefulWidget {
  final ValueChanged<String> onSubmit;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String hint;
  final List<Widget> leading; // small icon buttons on the left of the toolbar
  final List<Widget> trailing; // before the send button
  final bool enabled;
  final bool busy;
  final int minLines;
  const NdCommandInput({
    super.key,
    required this.onSubmit,
    this.controller,
    this.focusNode,
    this.hint = 'Tell NeuroDesk what you want to accomplish...',
    this.leading = const [],
    this.trailing = const [],
    this.enabled = true,
    this.busy = false,
    this.minLines = 2,
  });

  @override
  State<NdCommandInput> createState() => _NdCommandInputState();
}

class _NdCommandInputState extends State<NdCommandInput> {
  late final TextEditingController _c = widget.controller ?? TextEditingController();
  late final FocusNode _f = widget.focusNode ?? FocusNode();

  @override
  void initState() {
    super.initState();
    _f.addListener(_rebuild);
  }

  void _rebuild() => setState(() {});

  @override
  void dispose() {
    _f.removeListener(_rebuild);
    if (widget.controller == null) _c.dispose();
    if (widget.focusNode == null) _f.dispose();
    super.dispose();
  }

  void _send() {
    final t = _c.text.trim();
    if (t.isEmpty || !widget.enabled || widget.busy) return;
    widget.onSubmit(t);
    if (widget.controller == null) _c.clear();
  }

  @override
  Widget build(BuildContext context) {
    final focused = _f.hasFocus;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: AppTheme.backgroundWhite,
        borderRadius: BorderRadius.circular(AppTheme.rLg),
        border: Border.all(color: focused ? AppTheme.accent : AppTheme.borderGrey),
        boxShadow: AppTheme.shadow,
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.enter): _send},
          child: TextField(
            controller: _c,
            focusNode: _f,
            enabled: widget.enabled,
            minLines: widget.minLines,
            maxLines: 6,
            style: TextStyle(fontSize: 14, color: AppTheme.textDark, height: 1.5),
            decoration: InputDecoration(
              hintText: widget.hint,
              filled: false,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 4),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(children: [
          ...widget.leading,
          const Spacer(),
          ...widget.trailing,
          const SizedBox(width: 4),
          Tooltip(
            message: 'Send (Enter)',
            child: Material(
              color: widget.enabled ? AppTheme.primaryBlue : AppTheme.fill,
              borderRadius: BorderRadius.circular(9),
              child: InkWell(
                borderRadius: BorderRadius.circular(9),
                onTap: _send,
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: widget.busy
                      ? const Padding(padding: EdgeInsets.all(9), child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.arrow_upward_rounded, size: 18, color: Colors.white),
                ),
              ),
            ),
          ),
        ]),
      ]),
    );
  }
}
