import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/network/api_client.dart';

/// A file operation that did not work, with the PC's own reason.
class FileOpError implements Exception {
  final String message;
  final String code;
  FileOpError(this.message, [this.code = 'error']);
  @override
  String toString() => message;
}

/// Runs one file operation on the user's PC (through the server, by the PC's agent) and waits for its answer.
/// The same pipeline the chat uses: permission check, task history, and the agent checking every path.
class FileOps {
  /// [onWaiting] is called while the task waits for the user's approval.
  static Future<Map<String, dynamic>> run(String op, Map<String, dynamic> args,
      {int? conversationId, Duration timeout = const Duration(seconds: 90), void Function(String status)? onWaiting}) async {
    final deviceId = (await SharedPreferences.getInstance()).getInt('device_id');
    if (deviceId == null) throw FileOpError('This PC is not registered yet. Open the Connection screen first.', 'no_device');
    final res = await apiClient.post('/files/op', body: {'device_id': deviceId, 'op': op, 'args': args, 'conversation_id': ?conversationId});
    if (res.statusCode != 200) throw FileOpError(_detail(res.body) ?? 'The server refused it (${res.statusCode}).');
    final started = jsonDecode(res.body) as Map<String, dynamic>;
    final id = started['command_id'] as int;
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(milliseconds: 400));
      final r = await apiClient.get('/commands/$id/result');
      if (r.statusCode != 200) continue;
      final data = jsonDecode(r.body) as Map<String, dynamic>;
      final status = (data['status'] as String? ?? '').toLowerCase();
      if (status == 'awaiting_permission') onWaiting?.call(status);
      if (status == 'denied') throw FileOpError('Blocked by your permission settings.', 'denied');
      if (status == 'cancelled') throw FileOpError('Cancelled.', 'cancelled');
      if (status == 'completed' || status == 'failed') {
        Map<String, dynamic> out;
        try {
          out = jsonDecode((data['output'] as String?) ?? '{}') as Map<String, dynamic>;
        } catch (_) {
          throw FileOpError((data['output'] as String?) ?? 'The PC gave no answer.');
        }
        if (out['ok'] != true) throw FileOpError('${out['error'] ?? 'It did not work.'}', '${out['code'] ?? 'error'}');
        return {...out, '_conversation_id': started['conversation_id']};
      }
    }
    throw FileOpError('Your PC did not answer in time. Is the NeuroDesk agent running?', 'timeout');
  }

  static String? _detail(String body) {
    try {
      final d = jsonDecode(body);
      if (d is Map && d['detail'] != null) return d['detail'].toString();
    } catch (_) {}
    return null;
  }
}

String formatSize(num? bytes) {
  if (bytes == null) return '';
  var n = bytes.toDouble();
  for (final unit in ['B', 'KB', 'MB', 'GB', 'TB']) {
    if (n < 1024 || unit == 'TB') return unit == 'B' ? '${n.toStringAsFixed(0)} $unit' : '${n.toStringAsFixed(1)} $unit';
    n /= 1024;
  }
  return '';
}
