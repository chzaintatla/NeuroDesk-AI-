import 'dart:io';

/// The per-install key the local agent requires on every request (agent/agent_key.py makes the file the first
/// time the agent starts, in %LOCALAPPDATA%\NeuroDesk\agent.key).
class AgentKey {
  static String? _cached;

  static String? read() {
    if (_cached != null) return _cached;
    try {
      final base = Platform.environment['LOCALAPPDATA'] ?? Platform.environment['USERPROFILE'] ?? '';
      final file = File('$base${Platform.pathSeparator}NeuroDesk${Platform.pathSeparator}agent.key');
      if (!file.existsSync()) return null;
      final value = file.readAsStringSync().trim();
      if (value.length >= 32) _cached = value;
      return _cached;
    } catch (_) {
      return null;
    }
  }

  /// Request headers for the agent: [extra] plus the key (when the agent has made it yet).
  static Map<String, String> headers([Map<String, String> extra = const {}]) {
    final key = read();
    return {...extra, if (key != null) 'X-NeuroDesk-Key': key};
  }
}
