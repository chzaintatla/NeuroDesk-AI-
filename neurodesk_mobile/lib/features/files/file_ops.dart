import 'dart:async';
import 'dart:convert';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf, pairedDeviceId;

class FileOpError implements Exception {
  final String message;
  final String code;
  FileOpError(this.message, [this.code = 'error']);
  @override
  String toString() => message;
}

/// One file operation on the paired PC, through the server and the PC's agent (which checks every path itself).
/// The phone never touches the PC's disk directly. Waits for the PC's answer.
class FileOps {
  static Future<Map<String, dynamic>> run(String op, Map<String, dynamic> args,
      {int? conversationId, Duration timeout = const Duration(seconds: 90), void Function()? onWaitingForApproval}) async {
    final deviceId = await pairedDeviceId();
    if (deviceId == null) throw FileOpError('Pair your PC first.', 'no_device');
    Map<String, dynamic> started;
    try {
      final res = await apiClient.post('/files/op', body: {'device_id': deviceId, 'op': op, 'args': args, 'conversation_id': ?conversationId});
      started = Map<String, dynamic>.from(res.data as Map);
    } catch (e) {
      throw FileOpError(errorMessageOf(e));
    }
    final id = started['command_id'] as int;
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(milliseconds: 600));
      Map<String, dynamic> data;
      try {
        data = Map<String, dynamic>.from((await apiClient.get('/commands/$id/result')).data as Map);
      } catch (_) {
        continue; // a network blip: keep waiting for the real answer
      }
      final status = '${data['status']}'.toLowerCase();
      if (status == 'awaiting_permission') onWaitingForApproval?.call();
      if (status == 'denied') throw FileOpError('Blocked by your permission settings.', 'denied');
      if (status == 'cancelled') throw FileOpError('Cancelled.', 'cancelled');
      if (status == 'queued' || status == 'waiting_for_device') {
        throw FileOpError('Your PC is offline or locked, so its files can\'t be browsed right now.', 'offline');
      }
      if (status == 'completed' || status == 'failed') {
        Map<String, dynamic> out;
        try {
          out = Map<String, dynamic>.from(jsonDecode('${data['output'] ?? '{}'}') as Map);
        } catch (_) {
          throw FileOpError('${data['output'] ?? 'The PC gave no answer.'}');
        }
        if (out['ok'] != true) throw FileOpError('${out['error'] ?? 'It did not work.'}', '${out['code'] ?? 'error'}');
        return {...out, '_conversation_id': started['conversation_id']};
      }
    }
    throw FileOpError('Your PC did not answer in time. It may be offline.', 'timeout');
  }
}

String humanSize(num? bytes) {
  if (bytes == null) return '';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 10 || i == 0 ? 0 : 1)} ${units[i]}';
}
