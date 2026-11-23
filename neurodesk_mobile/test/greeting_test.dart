import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/features/dashboard/greeting.dart';

void main() {
  test('the greeting follows the time of day', () {
    DateTime at(int h) => DateTime(2026, 11, 23, h);
    expect(greetingFor(at(5)), 'Good Morning');
    expect(greetingFor(at(11)), 'Good Morning');
    expect(greetingFor(at(12)), 'Good Afternoon');
    expect(greetingFor(at(16)), 'Good Afternoon');
    expect(greetingFor(at(17)), 'Good Evening');
    expect(greetingFor(at(20)), 'Good Evening');
    expect(greetingFor(at(21)), 'Good Night');
    expect(greetingFor(at(1)), 'Good Night');
    expect(greetingFor(at(4)), 'Good Night');
  });

  test('the name is the first name, at most 6 characters', () {
    expect(shortName('CH Zain Tatlah'), 'CH');
    expect(shortName('Muhammad Zain'), 'Muhamm…');
    expect(shortName('Zainab'), 'Zainab');
    expect(shortName('  '), '');
    expect(shortName(null), '');
    expect(shortName('محمد عبدالله'), 'محمد');
    expect(shortName('عبدالرحمنی', limit: 6), 'عبدالر…');
  });
}
