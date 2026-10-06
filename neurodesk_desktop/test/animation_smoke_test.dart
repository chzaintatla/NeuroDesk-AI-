import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk_desktop/core/animations.dart';
import 'package:neurodesk_desktop/core/theme.dart';
import 'package:neurodesk_desktop/features/auth/views/forgot_password_screen.dart';
import 'package:neurodesk_desktop/features/auth/views/login_screen.dart';
import 'package:neurodesk_desktop/features/auth/views/new_password_screen.dart';
import 'package:neurodesk_desktop/features/auth/views/onboarding_screen.dart';
import 'package:neurodesk_desktop/features/auth/views/otp_verification_screen.dart';
import 'package:neurodesk_desktop/features/auth/views/signup_screen.dart';

/// Renders the animated screens at desktop size, lets the entrance animations run, and sweeps a
/// mouse across them. Any layout / hit-test exception fails the test.
Future<void> _smoke(WidgetTester tester, Widget screen) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(ProviderScope(child: MaterialApp(theme: AppTheme.lightTheme, home: screen)));
  await tester.pump(const Duration(seconds: 2));

  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  for (var x = 50.0; x < 1400; x += 150) {
    for (var y = 50.0; y < 900; y += 150) {
      await mouse.moveTo(Offset(x, y));
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
  await tester.pump(const Duration(seconds: 1));
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('onboarding renders and handles the mouse', (t) => _smoke(t, const OnboardingScreen()));
  testWidgets('login renders and handles the mouse', (t) => _smoke(t, const LoginScreen()));
  testWidgets('signup renders and handles the mouse', (t) => _smoke(t, const SignupScreen()));
  testWidgets('forgot password renders and handles the mouse', (t) => _smoke(t, const ForgotPasswordScreen()));
  testWidgets('reset code (otp, reset mode) renders', (t) => _smoke(t, const OtpVerificationScreen(email: 'a@b.com', reset: true)));
  testWidgets('new password renders and handles the mouse', (t) => _smoke(t, const NewPasswordScreen(email: 'a@b.com', token: 't')));
  testWidgets('otp renders and handles the mouse', (t) => _smoke(t, const OtpVerificationScreen(email: 'a@b.com')));

  testWidgets('staggerList leaves Expanded/Spacer unwrapped', (t) async {
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: staggerList([
          const Text('a'),
          const Expanded(child: Text('b')),
          const Spacer(),
          const Text('c'),
        ])),
      ),
    ));
    await t.pump(const Duration(seconds: 1));
    expect(t.takeException(), isNull);
  });

  testWidgets('status icon animates between states', (t) async {
    final kind = ValueNotifier(StatusKind.loading);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: ValueListenableBuilder(valueListenable: kind, builder: (_, k, __) => AnimatedStatusIcon(kind: k))),
    ));
    for (final k in [StatusKind.success, StatusKind.failed, StatusKind.loading]) {
      kind.value = k;
      await t.pump(const Duration(milliseconds: 400));
      await t.pump(const Duration(milliseconds: 400));
      expect(t.takeException(), isNull);
    }
  });
}
