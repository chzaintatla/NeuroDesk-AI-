import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/features/chat/views/chat_screen.dart';

void main() {
  testWidgets('selection card sends the option, with "always" when remembered', (tester) async {
    final picks = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SelectionCard(
          kind: 'browser',
          options: const ['Google Chrome', 'Microsoft Edge'],
          onSelect: (o, remember) => picks.add('$o|$remember'),
        ),
      ),
    ));
    expect(find.text('Choose a browser'), findsOneWidget);
    await tester.tap(find.text('Microsoft Edge'));
    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.tap(find.text('Google Chrome'));
    expect(picks, ['Microsoft Edge|false', 'Google Chrome|true']);
  });
}
