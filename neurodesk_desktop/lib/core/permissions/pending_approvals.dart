import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../i18n.dart';
import '../network/api_client.dart';
import '../network/websocket_service.dart';

/// One approval question, as the server describes it (GET /permissions/pending, permission.request events).
/// Only what is needed to show and answer it: never the task's script, form values or credentials.
class PermissionItem {
  final int id;
  final int taskId;
  final int commandId;
  final int? conversationId;
  final String summary;
  final String category;
  final String risk;
  final String requirement; // app_approval | explicit_confirmation | os_elevation | local_confirmation
  final String? surface; // where the task was started: chat | file_manager | applications | ...
  final String? platform;
  final String? route;
  final String routingStatus;
  final Map<String, dynamic> details;
  final DateTime? expiresAt;

  const PermissionItem({
    required this.id,
    required this.taskId,
    required this.commandId,
    required this.conversationId,
    required this.summary,
    required this.category,
    required this.risk,
    required this.requirement,
    required this.surface,
    required this.platform,
    required this.route,
    required this.routingStatus,
    required this.details,
    required this.expiresAt,
  });

  factory PermissionItem.fromJson(Map j) {
    int? n(dynamic v) => v is num ? v.toInt() : null;
    return PermissionItem(
      id: n(j['request_id'] ?? j['id']) ?? 0,
      taskId: n(j['task_id']) ?? n(j['command_id']) ?? 0,
      commandId: n(j['command_id']) ?? n(j['task_id']) ?? 0,
      conversationId: n(j['conversation_id']),
      summary: (j['summary'] ?? j['command_text'] ?? '').toString(),
      category: (j['category'] ?? 'general').toString(),
      risk: (j['risk_level'] ?? 'sensitive').toString(),
      requirement: (j['execution_requirement'] ?? 'app_approval').toString(),
      surface: j['initiating_surface']?.toString(),
      platform: j['initiating_platform']?.toString(),
      route: j['initiating_route']?.toString(),
      routingStatus: (j['routing_status'] ?? 'unrouted').toString(),
      details: j['details'] is Map ? Map<String, dynamic>.from(j['details'] as Map) : const {},
      expiresAt: DateTime.tryParse((j['expires_at'] ?? '').toString()),
    );
  }

  /// Why this request is on this device, when that is not obvious (the app it started in was not connected).
  String? get routeNote => switch (routingStatus) {
        'rerouted' => tr('Sent here because the device it started on was not connected'),
        'pending_center' => tr('Kept here until you open it'),
        _ => null,
      };

  bool get expired => expiresAt != null && expiresAt!.toUtc().isBefore(DateTime.now().toUtc());
  bool get critical => risk.toLowerCase() == 'critical';

  /// "4 min" / "30 s" left, or null when it has no deadline.
  String? get timeLeft {
    if (expiresAt == null) return null;
    final d = expiresAt!.toUtc().difference(DateTime.now().toUtc());
    if (d.isNegative) return null;
    return d.inMinutes >= 1 ? '${d.inMinutes} min' : '${d.inSeconds} s';
  }

  /// A short name for where the task was started.
  String get whereLabel => switch (surface) {
        'file_manager' => tr('File Management'),
        'applications' => tr('Applications'),
        'browser_automation' => tr('Browser Automation'),
        'form_automation' => tr('Forms'),
        'terminal' => tr('Terminal'),
        'chat' => tr('Chat'),
        _ => tr('Tools'),
      };

  /// The desktop screen that goes with where the task started (null: the chat it belongs to).
  String? get screenPath => switch (surface) {
        'file_manager' => '/files',
        'applications' => '/apps',
        'browser_automation' => '/browser',
        'form_automation' => '/forms',
        'terminal' => '/terminal',
        _ => null,
      };
}

enum ApprovalChoice { once, session, always, reject }

class ApprovalResult {
  final bool ok;
  final String? code;
  final String message;
  const ApprovalResult(this.ok, this.message, [this.code]);
}

class PendingState {
  final List<PermissionItem> items;
  final Set<int> inFlight; // requests whose answer is on its way: their buttons are off
  final Map<int, String> errors; // the last refusal per request, shown on its card
  const PendingState({this.items = const [], this.inFlight = const {}, this.errors = const {}});

  PendingState copyWith({List<PermissionItem>? items, Set<int>? inFlight, Map<int, String>? errors}) =>
      PendingState(items: items ?? this.items, inFlight: inFlight ?? this.inFlight, errors: errors ?? this.errors);
}

/// The approval questions waiting for this app's user. The database (GET /permissions/pending) is the truth:
/// live events keep it current, and a refresh puts right anything a missed event left behind.
class PendingApprovals extends Notifier<PendingState> {
  StreamSubscription<Map<String, dynamic>>? _sub;
  final Set<int> _displayed = {};

  @override
  PendingState build() {
    final ws = ref.watch(desktopWsServiceProvider);
    // Live events keep this current. There is no background polling: when the app (re)connects the server sends
    // the questions still open for it, and the list is read again when it is created, opened or pulled.
    _sub = ws.messages.listen(_onMessage);
    ref.onDispose(() => _sub?.cancel());
    Future.microtask(refresh);
    return const PendingState();
  }

  Future<void> refresh() async {
    try {
      final r = await apiClient.get('/permissions/pending');
      if (r.statusCode != 200) return;
      final list = (jsonDecode(r.body) as List).whereType<Map>().map(PermissionItem.fromJson).where((i) => i.id != 0 && !i.expired).toList();
      state = state.copyWith(items: list);
    } catch (_) {
      // offline: keep what is shown
    }
  }

  void _onMessage(Map<String, dynamic> msg) {
    final type = msg['type']?.toString() ?? '';
    if (!type.startsWith('permission.')) return;
    final p = (msg['payload'] as Map?) ?? const {};
    final id = (p['request_id'] as num?)?.toInt();
    if (id == null) return;
    switch (type) {
      case 'permission.request':
        final item = PermissionItem.fromJson(p);
        state = state.copyWith(items: [item, ...state.items.where((i) => i.id != id)]);
      case 'permission.approved' || 'permission.rejected' || 'permission.cancelled' || 'permission.expired' || 'permission.invalidated':
        _drop(id); // answered (maybe on the phone), or no longer valid: the card goes
    }
  }

  void _drop(int id) {
    if (!state.items.any((i) => i.id == id)) return;
    state = state.copyWith(items: state.items.where((i) => i.id != id).toList());
  }

  /// Tell the server this request is on screen (once). Tracks delivery only: it never approves.
  Future<void> displayed(int id) async {
    if (!_displayed.add(id)) return;
    try {
      await apiClient.post('/permissions/$id/acknowledge', body: {'status': 'displayed'});
    } catch (_) {}
  }

  /// Send the user's answer. A second click while one is on its way does nothing. The card is updated only
  /// from what the server says.
  Future<ApprovalResult> answer(int id, ApprovalChoice choice) async {
    if (state.inFlight.contains(id)) return ApprovalResult(false, tr('Already sending your answer…'), 'BUSY');
    state = state.copyWith(inFlight: {...state.inFlight, id}, errors: {...state.errors}..remove(id));
    try {
      final res = choice == ApprovalChoice.reject
          ? await apiClient.post('/permissions/$id/reject').timeout(const Duration(seconds: 30))
          : await apiClient.post('/permissions/$id/approve', body: {'mode': choice.name}).timeout(const Duration(seconds: 30));
      if (res.statusCode == 200) {
        _drop(id);
        return ApprovalResult(true, choice == ApprovalChoice.reject ? tr('Rejected. Nothing was run.') : tr('Approved.'));
      }
      Map body = const {};
      try {
        body = jsonDecode(res.body) as Map;
      } catch (_) {}
      final code = body['code']?.toString();
      final message = _explain(code, body['detail']?.toString());
      const closed = {'EXPIRED', 'CANCELLED', 'ALREADY_RESOLVED', 'INVALIDATED', 'SUPERSEDED', 'TASK_NOT_WAITING', 'WRONG_TASK', 'NOT_FOUND', 'POLICY_DENIED'};
      if (code == 'ACTION_CHANGED') {
        _drop(id);
        unawaited(refresh()); // the new request for the changed task is already on its way
      } else if (closed.contains(code) || res.statusCode == 404) {
        _drop(id);
      } else {
        state = state.copyWith(errors: {...state.errors, id: message});
      }
      return ApprovalResult(false, message, code);
    } catch (_) {
      final message = _explain(null, null);
      state = state.copyWith(errors: {...state.errors, id: message});
      return ApprovalResult(false, message);
    } finally {
      state = state.copyWith(inFlight: {...state.inFlight}..remove(id));
    }
  }

  static String _explain(String? code, String? detail) => switch (code) {
        'EXPIRED' => tr('This request expired, so nothing was run. Ask again if you still want it.'),
        'CANCELLED' => tr('This request was cancelled.'),
        'ALREADY_RESOLVED' => tr('Someone already answered this request.'),
        'INVALIDATED' || 'SUPERSEDED' => tr('This request is out of date.'),
        'ACTION_CHANGED' => tr('The task changed after it was shown to you. Review the new request.'),
        'TASK_NOT_WAITING' => tr('This task is no longer waiting for approval.'),
        'POLICY_DENIED' => tr('Your permission settings no longer allow this task.'),
        _ => detail?.isNotEmpty == true ? detail! : tr('Could not send your answer. Check your connection and try again.'),
      };
}

final pendingApprovalsProvider = NotifierProvider<PendingApprovals, PendingState>(PendingApprovals.new);
