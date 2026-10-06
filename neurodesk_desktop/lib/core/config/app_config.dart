/// Backend location, set at build/run time:
///
///   flutter run -d windows --dart-define=BACKEND_URL=https://api.example.com
///   flutter build windows --release --dart-define=BACKEND_URL=https://api.example.com
///
/// Defaults to a backend running on this machine (python run.py).
class AppConfig {
  static const String backendUrl = String.fromEnvironment(
    'BACKEND_URL',
    defaultValue: 'http://127.0.0.1:8001',
  );

  /// Same host as [backendUrl], with http(s) swapped for ws(s).
  static String get backendWsUrl => backendUrl
      .replaceFirst(RegExp(r'^https://'), 'wss://')
      .replaceFirst(RegExp(r'^http://'), 'ws://');

  /// True when the backend runs on this PC, so other devices (the phone)
  /// must reach it through this PC's LAN IP rather than [backendUrl].
  static bool get isLocalBackend {
    final host = Uri.parse(backendUrl).host;
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  /// URL a phone on the network should use to reach the backend.
  static String publicBackendUrl(String? localIp) {
    if (!isLocalBackend) return backendUrl;
    final uri = Uri.parse(backendUrl);
    return uri.replace(host: localIp ?? '127.0.0.1').toString();
  }
}
