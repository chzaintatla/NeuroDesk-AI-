import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk_desktop/core/network/ws_resilience.dart';

void main() {
  test('an event delivered twice is handled once; ids are forgotten past capacity', () {
    final seen = SeenEvents(capacity: 2);
    expect(seen.firstTime('a'), isTrue);
    expect(seen.firstTime('a'), isFalse);
    expect(seen.firstTime(null), isTrue);
    seen.firstTime('b');
    seen.firstTime('c'); // pushes 'a' out
    expect(seen.firstTime('a'), isTrue);
  });

  test('reconnect waits grow to a minute and start over after reset', () {
    final b = Backoff(random: Random(1));
    final waits = [for (var i = 0; i < 8; i++) b.next().inMilliseconds];
    expect(waits.first, inInclusiveRange(1500, 2500));
    expect(waits.last, lessThanOrEqualTo(60000));
    expect(waits.last, greaterThanOrEqualTo(45000));
    b.reset();
    expect(b.next().inMilliseconds, inInclusiveRange(1500, 2500));
  });
}
