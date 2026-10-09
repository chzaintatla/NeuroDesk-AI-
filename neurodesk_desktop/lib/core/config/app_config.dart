/// Backend location, set at build/run time:
///
///   flutter run -d windows --dart-define=BACKEND_URL=https://api.example.com
///   flutter build windows --release --dart-define=BACKEND_URL=https://api.example.com
///
/// Defaults to the live NeuroDesk server. For a backend on this PC use
/// --dart-define=BACKEND_URL=http://127.0.0.1:8001
class AppConfig {
  /// This build's version: keep in step with `version:` in pubspec.yaml (the installer uses the same number).
  static const String appVersion = '1.0.0';

  /// Where the project lives (source code, issues).
  static const String projectUrl = 'https://github.com/chzaintatla/NeuroDesk-AI-';

  static const String backendUrl = String.fromEnvironment(
    'BACKEND_URL',
    defaultValue: 'https://neurodeskai-backend.onrender.com',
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
