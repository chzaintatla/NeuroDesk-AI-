import 'package:shared_preferences/shared_preferences.dart';

const String _serverUrlKey = 'server_url';
const String _defaultServerUrl = 'http://192.168.1.100:8001';

Future<String> getServerUrl() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getString(_serverUrlKey) ?? '';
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
