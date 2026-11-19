import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/features/chat/widgets/in_app_browser.dart';

void main() {
  test('only real web addresses open in the in-app view', () {
    expect(isOpenableUrl('https://www.daraz.pk/chairs'), isTrue);
    expect(isOpenableUrl('http://example.com/a?b=1'), isTrue);
    for (final bad in ['javascript:alert(1)', 'file:///C:/secret.txt', 'intent://x#Intent;end', 'tel:123', 'https://', 'ftp://x.com', '', 'not a url']) {
      expect(isOpenableUrl(bad), isFalse, reason: bad);
    }
  });
}
