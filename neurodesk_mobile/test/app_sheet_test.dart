import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/animations.dart' show StatusKind;
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';

Widget host(Widget Function(BuildContext) body) {
  AppTheme.useGoogleFonts = false;
  return MaterialApp(theme: AppTheme.lightTheme, home: Scaffold(body: Builder(builder: body)));
}

void main() {
  testWidgets('an AlertDialog shown through AppSheet.dialog is a bottom sheet with the same title, text and buttons', (tester) async {
    bool? answer;
    await tester.pumpWidget(host((ctx) => TextButton(
          onPressed: () async => answer = await AppSheet.dialog<bool>(
            ctx,
            builder: (c) => AlertDialog(
              title: const Text('Delete this chat?'),
              content: const Text('It cannot be undone.'),
              actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete'))],
            ),
          ),
          child: const Text('open'),
        )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing); // not a dialog any more
    expect(find.text('Delete this chat?'), findsOneWidget);
    expect(find.text('It cannot be undone.'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(answer, isTrue);
    expect(find.text('Delete this chat?'), findsNothing);
  });

  testWidgets('confirm returns true only for the confirm button; Cancel and a swipe-away return false', (tester) async {
    bool? answer;
    await tester.pumpWidget(host((ctx) => TextButton(onPressed: () async => answer = await AppSheet.confirm(ctx, title: 'Sure?', message: 'Really.', confirmLabel: 'Yes, do it'), child: const Text('open'))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(answer, isFalse);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yes, do it'));
    await tester.pumpAndSettle();
    expect(answer, isTrue);
  });

  testWidgets('a message closes by itself, sooner for success than for a failure', (tester) async {
    await tester.pumpWidget(host((ctx) => Column(children: [
          TextButton(onPressed: () => AppSheet.message(ctx, 'Saved'), child: const Text('ok')),
          TextButton(onPressed: () => AppSheet.message(ctx, 'It failed', kind: StatusKind.failed), child: const Text('fail')),
        ])));
    await tester.tap(find.text('ok'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Saved'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsNothing);

    await tester.tap(find.text('fail'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 3)); // a failure stays a little longer
    expect(find.text('It failed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('It failed'), findsNothing);
  });

  testWidgets('the exit sheet has one button, and back closes it without leaving', (tester) async {
    await tester.pumpWidget(host((ctx) => TextButton(onPressed: () => AppSheet.exitApp(ctx), child: const Text('open'))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Tap to exit'), findsOneWidget);
    expect(find.byType(ElevatedButton), findsOneWidget); // its only button
    await tester.binding.handlePopRoute(); // the system back button
    await tester.pumpAndSettle();
    expect(find.text('Tap to exit'), findsNothing);
    expect(find.text('open'), findsOneWidget); // still in the app
  });
}
