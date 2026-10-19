import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/features/auth/views/onboarding_screen.dart';

void main() {
  for (final size in [const Size(360, 640), const Size(412, 915)]) {
    for (final dark in [false, true]) {
      testWidgets('onboarding $size dark=$dark', (t) async {
        t.view.physicalSize = size * 2;
        t.view.devicePixelRatio = 2;
        addTearDown(t.view.reset);
        await t.pumpWidget(MaterialApp(theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light), home: const OnboardingScreen()));
        await t.pump(const Duration(seconds: 2));
        expect(find.text('Next'), findsOneWidget);
        await t.fling(find.byType(PageView), const Offset(-300, 0), 1000);
        await t.pump(const Duration(seconds: 1));
        await t.tap(find.text('Skip'));
        await t.pump(const Duration(seconds: 1));
        await t.pump(const Duration(seconds: 1));
        expect(find.text('Get Started'), findsOneWidget);
        expect(find.textContaining('Encrypted connection'), findsOneWidget);
      });
    }
  }
}
