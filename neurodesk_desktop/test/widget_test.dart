import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk_desktop/main.dart';

void main() {
  testWidgets('NeuroDeskApp smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const ProviderScope(child: NeuroDeskApp()));
    expect(find.byType(NeuroDeskApp), findsOneWidget);
  });
}
