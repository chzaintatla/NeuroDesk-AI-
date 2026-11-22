import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../core/config/agent_key.dart';

/// Asks the local agent before an AI task starts, so the task waits while the phone's user has control
/// (agent/remote/control_lock.py). When the agent is not there, no remote session can exist and the task runs as before.
class AiControlGate {
  AiControlGate({http.Client? client, this.poll = const Duration(milliseconds: 500), this.onWaiting}) : _client = client ?? http.Client();

  static const _agent = 'http://127.0.0.1:8002';
  final http.Client _client;
  final Duration poll;

  /// Called once when a task has to wait (the PC then shows that the AI is paused).
  final void Function()? onWaiting;

  // these only read, so the user having control is no reason to hold them
  static const _readOnly = <String, Set<String>>{
    'app_op': {'installed', 'running', 'window_list', 'recent_projects', 'system_profile', 'outlook_mail'},
    'file_op': {'list_drives', 'list_directory', 'details', 'search', 'search_folders', 'verify_zip'},
    'terminal_op': {'discover', 'list', 'output', 'cancel', 'close', 'sw_find', 'sw_details', 'sw_check', 'svc_status', 'sw_version', 'sw_upgradable'},
    'browser_op': {'discover', 'state', 'list_tabs', 'list_windows', 'get_window_state'},
  };

  static bool applies(Map<String, dynamic> plan) {
    final steps = plan['step_details'];
    if (steps is List && steps.length > 1) return true;
    return !(_readOnly[plan['agent_type']]?.contains(plan['op']) ?? false);
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final r = await _client
        .post(Uri.parse('$_agent$path'), headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode(body))
        .timeout(const Duration(seconds: 3));
    if (r.statusCode != 200) throw http.ClientException('agent ${r.statusCode}');
    return (jsonDecode(r.body) as Map).cast<String, dynamic>();
  }

  /// False: the user stopped it while it waited, so it must not run.
  Future<bool> begin(int id, String label) async {
    int? generation;
    final text = label.length > 280 ? label.substring(0, 280) : label;
    while (true) {
      try {
        final r = await _post('/remote/ai/begin', {'task_id': '$id', 'label': text});
        final seen = (r['generation'] as num?)?.toInt();
        if (r['state'] == 'stopped' || (generation != null && seen != generation)) {
          await end(id);
          return false;
        }
        if (r['state'] != 'waiting') return true;
        if (generation == null) onWaiting?.call();
        generation = seen ?? 0;
      } catch (e) {
        debugPrint('[RemoteDesktop] control check failed: $e');
        if (generation == null) return true; // no agent to ask. One that was pausing this task is waited for instead.
      }
      await Future<void>.delayed(poll);
    }
  }

  Future<void> end(int id, {String? error}) async {
    try {
      await _post('/remote/ai/end', {'task_id': '$id', 'error': ?error});
    } catch (_) {} // the agent forgets stale tasks by itself
  }

  Future<bool> paused() async {
    try {
      final r = await _client.get(Uri.parse('$_agent/remote/ai/state'), headers: AgentKey.headers()).timeout(const Duration(seconds: 3));
      return r.statusCode == 200 && (jsonDecode(r.body) as Map)['paused'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Like [Future.timeout], but time spent paused by the user does not count: a pause must not fail the task (or, for a
  /// multi-step plan, make the app run its first step a second time).
  Future<T> within<T>(Future<T> work, Duration limit) async {
    var left = limit;
    while (true) {
      try {
        return await work.timeout(left);
      } on TimeoutException {
        if (!await paused()) rethrow;
        while (await paused()) {
          await Future<void>.delayed(poll * 2);
        }
        if (left < const Duration(seconds: 30)) left = const Duration(seconds: 30);
      }
    }
  }
}
