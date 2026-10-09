import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/animations.dart';
import '../../../core/network/api_client.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../viewmodels/approval_provider.dart';

/// Wraps the signed-in app and shows an Allow once / Always allow / Deny dialog whenever the server
/// asks for approval, from whatever screen the user is on.
class ApprovalHost extends ConsumerStatefulWidget {
  final Widget child;
  const ApprovalHost({super.key, required this.child});

  @override
  ConsumerState<ApprovalHost> createState() => _ApprovalHostState();
}

class _ApprovalHostState extends ConsumerState<ApprovalHost> {
  bool _dialogOpen = false;

  Future<void> _maybeShow() async {
    if (_dialogOpen || !mounted) return;
    final queue = ref.read(approvalQueueProvider);
    if (queue.isEmpty) return;
    _dialogOpen = true;
    final ask = queue.first;
    final decision = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ApprovalDialog(ask: ask),
    );
    _dialogOpen = false;
    if (decision != null) {
      final error = await _respond(ask, decision);
      if (mounted && error != null) showStatusSnackBar(context, error, kind: StatusKind.failed);
    }
    ref.read(approvalQueueProvider.notifier).remove(ask.requestId);
    if (mounted) _maybeShow();
  }

  /// Returns an error message, or null. "Already resolved" (the phone answered first) is not an error.
  Future<String?> _respond(PermissionAsk ask, String decision) async {
    try {
      final res = await apiClient.post('/permissions/requests/${ask.requestId}/respond', body: {'decision': decision});
      if (res.statusCode == 200 || res.statusCode == 409) return null;
      final detail = (jsonDecode(res.body) as Map)['detail'];
      return detail is String ? detail : 'Could not send your answer';
    } catch (_) {
      return 'Could not reach the server to send your answer';
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<List<PermissionAsk>>(approvalQueueProvider, (_, __) => WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShow()));
    return widget.child;
  }
}

class _ApprovalDialog extends StatelessWidget {
  final PermissionAsk ask;
  const _ApprovalDialog({required this.ask});

  @override
  Widget build(BuildContext context) {
    final critical = ask.risk == 'critical' || ask.risk == 'high';
    final color = critical ? AppTheme.errorRed : AppTheme.warningYellow;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(children: [
        Icon(critical ? Icons.warning_amber_rounded : Icons.shield_outlined, color: color, size: 28),
        const SizedBox(width: 12),
        Expanded(child: Text(tr('Allow this task?'), style: const TextStyle(fontWeight: FontWeight.w800))),
      ]),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('"${ask.text}"', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        Wrap(spacing: 8, children: [
          Chip(label: Text(tr(ask.category)), visualDensity: VisualDensity.compact),
          Chip(
            label: Text(trf('{risk} risk', {'risk': tr(ask.risk)}), style: TextStyle(color: color, fontWeight: FontWeight.w700)),
            backgroundColor: color.withValues(alpha: 0.12),
            visualDensity: VisualDensity.compact,
          ),
        ]),
        const SizedBox(height: 8),
        Text(tr(critical ? 'It will run on this PC as soon as you allow it. Critical tasks are asked about every time.' : 'It will run on this PC as soon as you allow it.'), style: TextStyle(color: AppTheme.textLight)),
      ]),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, 'deny'), child: Text(tr('Deny'), style: const TextStyle(color: AppTheme.errorRed))),
        // "always" and "this session" are not offered for critical tasks: the server asks about those every time
        if (!critical) OutlinedButton(onPressed: () => Navigator.pop(context, 'always_allow'), child: Text(tr('Always allow'))),
        if (!critical)
          Tooltip(
            message: tr('Allow this kind of task for the next 8 hours'),
            child: OutlinedButton(onPressed: () => Navigator.pop(context, 'allow_session'), child: Text(tr('Allow for this session'))),
          ),
        ElevatedButton(onPressed: () => Navigator.pop(context, 'allow_once'), child: Text(tr('Allow once'))),
      ],
    );
  }
}
