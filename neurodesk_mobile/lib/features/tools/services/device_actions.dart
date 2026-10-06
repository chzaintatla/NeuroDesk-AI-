import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';

/// The server's `detail` message for a failed request, or a friendly fallback.
String errorMessageOf(Object e, [String fallback = 'Something went wrong. Please try again.']) {
  if (e is DioException) {
    final d = e.response?.data;
    if (d is Map && d['detail'] is String) return d['detail'] as String;
    return 'Cannot reach the server. Check your connection and try again.';
  }
  return fallback;
}

Future<int?> pairedDeviceId() async => (await SharedPreferences.getInstance()).getInt('paired_device_id');

/// PowerShell prints a stack trace after its own message ("At line:1 char:5 ..."); keep just the message.
String cleanOutput(String output) {
  final cut = output.indexOf('At line:');
  final text = (cut > 0 ? output.substring(0, cut) : output).trim();
  return text.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '').trim();
}

class ActionOutcome {
  final bool ok;
  final String status; // completed | failed | denied | timeout | cancelled
  final String output;
  final String message; // short text fit for a snackbar
  const ActionOutcome(this.ok, this.status, this.output, this.message);
}

/// Runs a quick action on the paired PC and waits for the PC's real answer.
///
/// If the server wants approval first (the first use of a category, or anything risky), the Allow /
/// Deny question is asked right here, so the user isn't sent off to another screen to unblock it.
Future<ActionOutcome> runActionAndWait(
  BuildContext context,
  String action,
  Map<String, String> params, {
  Duration timeout = const Duration(seconds: 75),
}) async {
  final deviceId = await pairedDeviceId();
  if (deviceId == null) {
    return const ActionOutcome(false, 'failed', '', 'No PC is paired yet. Pair your desktop first.');
  }
  try {
    final res = await apiClient.post('/actions/run', body: {'device_id': deviceId, 'action': action, 'params': params});
    final commandId = res.data['command_id'] as int;
    final status = (res.data['status'] as String?) ?? 'pending';

    if (status == 'denied') {
      return const ActionOutcome(false, 'denied', '', 'Blocked by your permission settings.');
    }
    if (status == 'awaiting_permission') {
      if (!context.mounted) return const ActionOutcome(false, 'timeout', '', 'Cancelled.');
      final allowed = await _askApproval(context, commandId, res.data['label'] as String? ?? 'this task');
      if (allowed == null) return const ActionOutcome(false, 'timeout', '', 'Could not find the approval request.');
      if (!allowed) return const ActionOutcome(false, 'denied', '', 'You denied this task.');
    }
    return await _waitForResult(commandId, timeout);
  } catch (e) {
    return ActionOutcome(false, 'failed', '', errorMessageOf(e));
  }
}

Future<ActionOutcome> _waitForResult(int commandId, Duration timeout) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await Future.delayed(const Duration(seconds: 1));
    try {
      final r = await apiClient.get('/commands/$commandId/result');
      final status = (r.data['status'] as String?) ?? 'pending';
      final output = (r.data['output'] as String?) ?? '';
      if (status == 'completed') return ActionOutcome(true, status, output, cleanOutput(output));
      if (status == 'failed' || status == 'cancelled' || status == 'denied') {
        final reason = cleanOutput(output);
        return ActionOutcome(false, status, output, reason.isEmpty ? 'The task did not complete.' : reason);
      }
    } catch (_) {/* keep waiting: a brief network blip shouldn't fail the task */}
  }
  return const ActionOutcome(false, 'timeout', '', 'Your PC did not answer in time. It may be offline.');
}

/// true = allowed, false = denied, null = no matching request was found.
Future<bool?> _askApproval(BuildContext context, int commandId, String label) async {
  try {
    final r = await apiClient.get('/permissions/requests/pending');
    final match = (r.data as List).cast<Map<String, dynamic>>().where((x) => x['command_id'] == commandId).toList();
    if (match.isEmpty) return null;
    final req = match.first;
    if (!context.mounted) return null;
    final decision = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Allow this task?', style: TextStyle(fontWeight: FontWeight.w800)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('"$label"', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          Text('${req['category']} · ${req['risk_level']} risk', style: const TextStyle(color: AppTheme.textLight)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'deny'), child: const Text('Deny', style: TextStyle(color: Colors.red))),
          TextButton(onPressed: () => Navigator.pop(ctx, 'always_allow'), child: const Text('Always allow')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, 'allow_once'), child: const Text('Allow once')),
        ],
      ),
    );
    if (decision == null) return false;
    await apiClient.post('/permissions/requests/${req['id']}/respond', body: {'decision': decision});
    return decision != 'deny';
  } catch (_) {
    return null;
  }
}
