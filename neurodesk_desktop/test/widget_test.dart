import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk_desktop/main.dart';

void main() {
  testWidgets('NeuroDeskApp smoke test', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({'first_open': false});
    await tester.pumpWidget(const ProviderScope(child: NeuroDeskApp()));
    expect(find.byType(NeuroDeskApp), findsOneWidget);

    // let the splash screen finish and route on (no saved login -> the login screen)
    await tester.pump(const Duration(seconds: 3));

    // close the app, then let the remaining one-shot animation delays run out
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
