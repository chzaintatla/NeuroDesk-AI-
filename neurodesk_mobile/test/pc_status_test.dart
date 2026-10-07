import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/pc_status.dart';

void main() {
  test('PC status labels', () {
    expect(const PcStatus('online').label, 'Connected');
    expect(const PcStatus('locked').label, 'Locked');
    expect(const PcStatus('locked').reachable, isTrue);
    expect(const PcStatus('offline').reachable, isFalse);
    expect(PcStatus.fromJson({'status': 'offline', 'last_seen': DateTime.now().toUtc().subtract(const Duration(minutes: 5)).toIso8601String()}).lastSeenText,
        'Last seen 5 min ago');
    expect(const PcStatus('online').lastSeenText, '');
  });
}
