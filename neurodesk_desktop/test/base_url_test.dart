import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk_desktop/core/config/app_config.dart';

void main() {
  test('desktop app uses the live NeuroDesk server', () {
    expect(AppConfig.backendUrl, 'https://neurodeskai-backend.onrender.com');
    expect(AppConfig.backendWsUrl, 'wss://neurodeskai-backend.onrender.com');
    expect(AppConfig.isLocalBackend, isFalse);
  });
}
