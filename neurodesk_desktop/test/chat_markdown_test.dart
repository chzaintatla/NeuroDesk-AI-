import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk_desktop/core/widgets/chat_markdown.dart';

void main() {
  testWidgets('code blocks render with a working Copy button and long lines do not overflow', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    final md = '**Done.** Here is the script:\n\n```python\nprint("${'x' * 400}")\n```';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(width: 300, child: ChatMarkdown(md, color: Colors.black)))));
    expect(tester.takeException(), isNull);
    expect(find.text('python'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, 'print("${'x' * 400}")');
    expect(find.text('Copied'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });
}
