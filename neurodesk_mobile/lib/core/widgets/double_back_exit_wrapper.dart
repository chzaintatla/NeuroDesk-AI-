import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neurodesk/core/i18n.dart';

class DoubleBackExitWrapper extends StatefulWidget {
  final Widget child;

  const DoubleBackExitWrapper({super.key, required this.child});

  @override
  State<DoubleBackExitWrapper> createState() => _DoubleBackExitWrapperState();
}

class _DoubleBackExitWrapperState extends State<DoubleBackExitWrapper> {
  DateTime? _lastBackPressTime;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;

        // If the Navigator can pop (i.e. there are pushed routes), let it pop.
        // Wait, PopScope above Navigator will only be invoked if Navigator can't handle it?
        // Actually, in Flutter 3.12+, PopScope intercepts System back button. 
        // If we wrap the entire app, we need to check if the inner Navigator can pop.
        final navigator = Navigator.maybeOf(context);
        if (navigator != null && navigator.canPop()) {
          navigator.pop();
          return;
        }

        final now = DateTime.now();
        final backPressDiff = now.difference(_lastBackPressTime ?? DateTime(0));

        if (backPressDiff > const Duration(seconds: 2)) {
          _lastBackPressTime = now;
          ScaffoldMessenger.of(context).clearSnackBars();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(tr('Press back again to exit')),
              duration: const Duration(seconds: 2),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          );
        } else {
          SystemNavigator.pop();
        }
      },
      child: widget.child,
    );
  }
}
