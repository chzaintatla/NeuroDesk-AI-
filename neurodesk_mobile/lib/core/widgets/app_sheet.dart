import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neurodesk/core/animations.dart' show AnimatedStatusIcon, StatusKind;
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/theme.dart';

/// The one bottom sheet of the app. Messages (what used to be snack bars and toasts), questions (dialogs) and the exit sheet all
/// use it, so they look the same everywhere: the app's surface colour, a drag handle, rounded top corners, 24px padding.
class AppSheet {
  AppSheet._();

  static bool _messageOpen = false;

  /// The frame: a sheet with a handle and [builder]'s content. Swipe down, tap outside or press back to close it.
  static Future<T?> show<T>(BuildContext context, {required WidgetBuilder builder, bool dismissible = true}) => showModalBottomSheet<T>(
        context: context,
        useRootNavigator: true,
        isDismissible: dismissible,
        enableDrag: dismissible,
        isScrollControlled: true,
        builder: (ctx) => _Frame(child: builder(ctx)),
      );

  /// A drop-in for showDialog: an AlertDialog built by [builder] is shown as this sheet instead (its icon, title, content and
  /// buttons, in the same order). Anything that is not an AlertDialog is shown as it is.
  static Future<T?> dialog<T>(BuildContext context, {required WidgetBuilder builder, bool barrierDismissible = true}) => show<T>(
        context,
        dismissible: barrierDismissible,
        builder: (ctx) {
          final w = builder(ctx);
          return w is AlertDialog ? _DialogBody(w) : w;
        },
      );

  /// A short message that closes by itself (4 seconds for a failure, 2.5 for the rest) or when tapped.
  static Future<void> message(BuildContext context, String text, {StatusKind kind = StatusKind.success}) async {
    if (!context.mounted) return;
    if (_messageOpen) Navigator.of(context, rootNavigator: true).maybePop(); // a newer message replaces the one showing
    _messageOpen = true;
    try {
      await show<void>(context, builder: (ctx) => _Message(text: text, kind: kind));
    } finally {
      _messageOpen = false;
    }
  }

  /// A yes/no question. Returns true only for the confirm button.
  static Future<bool> confirm(
    BuildContext context, {
    required String title,
    String? message,
    String confirmLabel = 'Confirm',
    String cancelLabel = 'Cancel',
    bool destructive = false,
    IconData? icon,
  }) async {
    final ok = await show<bool>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (icon != null) ...[Icon(icon, size: 30, color: destructive ? const Color(0xFFEF4444) : AppTheme.primaryBlue), const SizedBox(height: 10)],
        Text(tr(title), textAlign: icon == null ? TextAlign.start : TextAlign.center, style: _titleStyle),
        if (message != null) ...[const SizedBox(height: 8), Text(tr(message), textAlign: icon == null ? TextAlign.start : TextAlign.center, style: TextStyle(fontSize: 14, height: 1.4, color: AppTheme.textLight))],
        const SizedBox(height: 20),
        _Cta(label: confirmLabel, destructive: destructive, onTap: () => Navigator.of(ctx).pop(true)),
        const SizedBox(height: 8),
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr(cancelLabel))),
      ]),
    );
    return ok == true;
  }

  /// One button and nothing else: used for "Tap to exit".
  static Future<bool> single(BuildContext context, {required String title, required String cta, String? message, bool destructive = false}) async {
    final ok = await show<bool>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(tr(title), textAlign: TextAlign.center, style: _titleStyle),
        if (message != null) ...[const SizedBox(height: 8), Text(tr(message), textAlign: TextAlign.center, style: TextStyle(fontSize: 14, height: 1.4, color: AppTheme.textLight))],
        const SizedBox(height: 20),
        _Cta(label: cta, destructive: destructive, onTap: () => Navigator.of(ctx).pop(true)),
      ]),
    );
    return ok == true;
  }

  static bool _exitOpen = false;

  /// The exit sheet: its one button, "Tap to exit", leaves the app; back or a swipe down closes the sheet.
  static Future<void> exitApp(BuildContext context) async {
    if (_exitOpen) return;
    _exitOpen = true;
    try {
      final leave = await single(context, title: 'Leave NeuroDesk?', cta: 'Tap to exit');
      if (leave) await SystemNavigator.pop();
    } finally {
      _exitOpen = false;
    }
  }

  static TextStyle get _titleStyle => TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppTheme.textDark);
}

class _Frame extends StatelessWidget {
  const _Frame({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, 12, 24, 20 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
            const SizedBox(height: 18),
            Flexible(child: SingleChildScrollView(child: child)),
          ]),
        ),
      );
}

class _Cta extends StatelessWidget {
  const _Cta({required this.label, required this.onTap, this.destructive = false});
  final String label;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 52,
        child: ElevatedButton(
          onPressed: onTap,
          style: ElevatedButton.styleFrom(backgroundColor: destructive ? const Color(0xFFEF4444) : null),
          child: Text(tr(label), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        ),
      );
}

class _Message extends StatefulWidget {
  const _Message({required this.text, required this.kind});
  final String text;
  final StatusKind kind;

  @override
  State<_Message> createState() => _MessageState();
}

class _MessageState extends State<_Message> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(Duration(milliseconds: widget.kind == StatusKind.failed ? 4000 : 2500), () {
      // close this sheet only, never whatever screen the user has moved on to
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) Navigator.of(context, rootNavigator: true).removeRoute(route);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: () => Navigator.of(context, rootNavigator: true).maybePop(),
        child: Row(children: [
          AnimatedStatusIcon(kind: widget.kind, size: 28),
          const SizedBox(width: 14),
          Expanded(child: Text(tr(widget.text), style: TextStyle(fontSize: 15, height: 1.35, color: AppTheme.textDark))),
        ]),
      );
}

class _DialogBody extends StatelessWidget {
  const _DialogBody(this.dialog);
  final AlertDialog dialog;

  @override
  Widget build(BuildContext context) {
    final actions = dialog.actions ?? const <Widget>[];
    final centred = dialog.icon != null;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (dialog.icon != null) ...[Center(child: dialog.icon!), const SizedBox(height: 10)],
      if (dialog.title != null)
        DefaultTextStyle.merge(style: AppSheet._titleStyle, textAlign: centred ? TextAlign.center : TextAlign.start, child: dialog.title!),
      if (dialog.content != null) ...[
        const SizedBox(height: 10),
        DefaultTextStyle.merge(style: TextStyle(fontSize: 14, height: 1.4, color: AppTheme.textLight), textAlign: centred ? TextAlign.center : TextAlign.start, child: dialog.content!),
      ],
      if (actions.isNotEmpty) ...[
        const SizedBox(height: 20),
        Row(children: [for (var i = 0; i < actions.length; i++) ...[if (i > 0) const SizedBox(width: 10), Expanded(child: actions[i])]]),
      ],
    ]);
  }
}
