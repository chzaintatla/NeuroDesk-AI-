import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/network_config.dart';

void main() {
  test('mobile app uses the live NeuroDesk server', () async {
    expect(await getServerUrl(), 'https://neurodeskai-backend.onrender.com');
    expect(wsFromHttp(await getServerUrl()), 'wss://neurodeskai-backend.onrender.com');
  });
}
