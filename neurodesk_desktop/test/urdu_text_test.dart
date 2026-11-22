import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk_desktop/core/urdu_text.dart';
import 'package:neurodesk_desktop/core/widgets/chat_markdown.dart';

void main() {
  setUp(() => useUrduFont = false); // no network fonts in tests
  tearDown(() => useUrduFont = true);

  test('Urdu and Arabic text is right-to-left, English and Roman Urdu are not', () {
    expect(isArabicScript('نوٹ پیڈ کھول دیا گیا ہے۔'), isTrue);
    expect(isArabicScript('تم فتحت المفكرة'), isTrue);
    expect(isArabicScript('Notepad khol diya gaya hai'), isFalse);
    expect(isArabicScript('Opened Notepad'), isFalse);
    expect(isArabicScript(''), isFalse);
    expect(isArabicScript('12345 !!!'), isFalse);
    expect(isArabicScript('Opened F:\\Fyp in کروم'), isFalse); // mostly Latin: stays left-to-right
    expect(directionOf('کروم کھول دیا'), TextDirection.rtl);
    expect(directionOf('open chrome'), isNull);
  });

  test('the Urdu font is only for Urdu text, and can be switched off', () {
    final base = const TextStyle(fontSize: 15, height: 1.4, color: Colors.black);
    expect(urduStyle('open notepad', base), same(base)); // English: untouched
    expect(urduStyle('Notepad khol diya', base), same(base)); // Roman Urdu: untouched
    expect(urduStyle('نوٹ پیڈ کھولو', base), same(base)); // the font is off in tests (no network fonts)
  });

  testWidgets('an Urdu reply is laid out right-to-left and an English one is not', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Column(children: [
        ChatMarkdown('نوٹ پیڈ کھول دیا گیا ہے۔', color: Colors.black, key: ValueKey('ur')),
        ChatMarkdown('Opened Notepad.', color: Colors.black, key: ValueKey('en')),
      ])),
    ));
    final ur = tester.widgetList<Directionality>(find.descendant(of: find.byKey(const ValueKey('ur')), matching: find.byType(Directionality))).first;
    final en = tester.widgetList<Directionality>(find.descendant(of: find.byKey(const ValueKey('en')), matching: find.byType(Directionality))).first;
    expect(ur.textDirection, TextDirection.rtl);
    expect(en.textDirection, TextDirection.ltr);
  });
}
