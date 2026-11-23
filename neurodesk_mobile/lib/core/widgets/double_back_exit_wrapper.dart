import 'package:flutter/material.dart';

/// Used on screens that come before Home (sign in, sign up, code). The exit sheet is NOT shown here: it belongs to Home only
/// (see `_BackScope` in main_layout.dart). Back behaves normally on these screens.
class DoubleBackExitWrapper extends StatelessWidget {
  final Widget child;

  const DoubleBackExitWrapper({super.key, required this.child});

  @override
  Widget build(BuildContext context) => child;
}
