import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/redact.dart';

void main() {
  test('passwords, codes and tokens never reach the logs', () {
    final out = redact({'username': 'a@b.com', 'password': 'Zain@123450', 'otp': '482913', 'nested': {'access_token': 'abc', 'ok': 1}, 'list': [{'new_password': 'x'}]});
    expect(out.toString().contains('Zain@123450'), isFalse);
    expect(out.toString().contains('482913'), isFalse);
    expect(out.toString().contains('abc'), isFalse);
    expect((out as Map)['username'], 'a@b.com');
    expect(redact('plain text'), 'plain text');
    expect(redact(null), isNull);
  });
}
