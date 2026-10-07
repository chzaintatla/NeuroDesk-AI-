import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The PC's own credential from QR pairing, kept in the Windows credential store (never in plain prefs).
/// The backend keeps only its hash; it is replaced on rotation and stops working when the PC is revoked.
class DeviceCredential {
  static const _storage = FlutterSecureStorage();
  static String _key(int deviceId) => 'neurodesk_device_token_$deviceId';

  static Future<String?> read(int deviceId) async {
    try {
      return await _storage.read(key: _key(deviceId));
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(int deviceId, String token) => _storage.write(key: _key(deviceId), value: token);

  static Future<void> clear(int deviceId) async {
    try {
      await _storage.delete(key: _key(deviceId));
    } catch (_) {}
  }
}
