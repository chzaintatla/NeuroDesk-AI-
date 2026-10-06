import 'package:shared_preferences/shared_preferences.dart';

const String _serverUrlKey = 'server_url';
/// Hosted backend baked in at build time, so users don't have to type a URL:
///   flutter build apk --release --dart-define=BACKEND_URL=https://api.example.com
/// Users can still override it on the Server Config screen.
const String _defaultServerUrl = String.fromEnvironment('BACKEND_URL');

Future<String> getServerUrl() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getString(_serverUrlKey) ?? _defaultServerUrl;
}

Future<void> setServerUrl(String url) async {
  final prefs = await SharedPreferences.getInstance();
  // Normalise: strip trailing slash
  final cleaned = url.trimRight().replaceAll(RegExp(r'/+$'), '');
  await prefs.setString(_serverUrlKey, cleaned);
}


Future<bool> isServerUrlConfigured() async {
  final url = await getServerUrl();
  return url.isNotEmpty;
}

String wsFromHttp(String httpUrl) =>
    httpUrl.replaceFirst('http://', 'ws://').replaceFirst('https://', 'wss://');

// Kept for legacy references; resolved dynamically via getServerUrl() at runtime.
const String defaultServerUrl = _defaultServerUrl;
