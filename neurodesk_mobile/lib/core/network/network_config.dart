/// The NeuroDesk backend. Fixed in code: users never enter a server address.
/// (Override at build time for testing: --dart-define=BACKEND_URL=http://10.0.2.2:8001)
const String _defaultServerUrl = String.fromEnvironment(
  'BACKEND_URL',
  defaultValue: 'https://neurodeskai-backend.onrender.com',
);

Future<String> getServerUrl() async => _defaultServerUrl;

String wsFromHttp(String httpUrl) =>
    httpUrl.replaceFirst('http://', 'ws://').replaceFirst('https://', 'wss://');

// Kept for legacy references.
const String defaultServerUrl = _defaultServerUrl;
