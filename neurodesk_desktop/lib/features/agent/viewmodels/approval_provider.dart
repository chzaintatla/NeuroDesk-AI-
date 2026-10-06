import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A task that is waiting for the user to allow or deny it.
class PermissionAsk {
  final int requestId;
  final int commandId;
  final String text;
  final String category;
  final String risk;
  const PermissionAsk({required this.requestId, required this.commandId, required this.text, required this.category, required this.risk});

  factory PermissionAsk.fromPayload(Map<String, dynamic> p) => PermissionAsk(
        requestId: p['request_id'] as int,
        commandId: p['command_id'] as int,
        text: (p['command_text'] as String?) ?? 'this action',
        category: (p['category'] as String?) ?? 'general',
        risk: (p['risk_level'] as String?) ?? 'sensitive',
      );
}

/// Approval prompts received from the server, oldest first. The same prompt also goes to the phone;
/// whoever answers first wins, and the other gets "already resolved".
class ApprovalQueue extends Notifier<List<PermissionAsk>> {
  @override
  List<PermissionAsk> build() => const [];

  void add(PermissionAsk ask) {
    if (state.any((a) => a.requestId == ask.requestId)) return;
    state = [...state, ask];
  }

  void remove(int requestId) => state = state.where((a) => a.requestId != requestId).toList();
}

final approvalQueueProvider = NotifierProvider<ApprovalQueue, List<PermissionAsk>>(ApprovalQueue.new);
