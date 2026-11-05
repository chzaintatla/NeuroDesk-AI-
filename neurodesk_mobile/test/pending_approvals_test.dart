import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/permissions/pending_approvals.dart';
import 'package:neurodesk/core/widgets/approval_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

/// A socket stand-in that lets a test push the server's live events.
class FakeWs extends WebSocketService {
  final events = StreamController<String>.broadcast();
  @override
  Stream<String> get messages => events.stream;
  void push(String type, Map<String, dynamic> payload) => events.add(jsonEncode({'type': type, 'payload': payload}));
}

Map<String, dynamic> req(int id, {String surface = 'chat', String risk = 'sensitive', String requirement = 'app_approval', int? conv = 7, String? expires, Map<String, dynamic>? details, String routing = 'delivered'}) => {
      'request_id': id, 'id': id, 'task_id': id + 100, 'command_id': id + 100, 'conversation_id': conv, 'category': 'system',
      'risk_level': risk, 'status': 'pending', 'summary': 'Take a screenshot', 'execution_requirement': requirement,
      'initiating_platform': 'mobile', 'initiating_surface': surface, 'ui_route': 'mobile:$surface', 'routing_status': routing,
      'details': details ?? {}, 'expires_at': expires ?? DateTime.now().toUtc().add(const Duration(minutes: 4)).toIso8601String(),
    };

/// The approvals state holder with a fixed list and no network or timers: screens are tested against what they
/// are given. `answer` is held open until the test lets it finish, so "an answer is on its way" can be looked at.
class SeededApprovals extends PendingApprovals {
  final List<PermissionItem> seed;
  final List<(int, ApprovalChoice)> answers = [];
  final List<int> shown = [];
  Completer<void>? hold;
  SeededApprovals(this.seed);

  @override
  PendingState build() => PendingState(items: seed);

  @override
  Future<void> refresh() async {}

  @override
  Future<void> displayed(int id) async => shown.add(id);

  @override
  Future<ApprovalResult> answer(int id, ApprovalChoice choice) async {
    if (state.inFlight.contains(id)) return const ApprovalResult(false, 'busy', 'BUSY');
    answers.add((id, choice));
    state = state.copyWith(inFlight: {...state.inFlight, id});
    await hold?.future;
    state = state.copyWith(items: state.items.where((i) => i.id != id).toList(), inFlight: {...state.inFlight}..remove(id));
    return const ApprovalResult(true, 'Approved.');
  }
}

void main() {
  late FakeServer server;
  late FakeWs ws;
  late List<Map<String, dynamic>> pending;
  var _fetched = false; // the screen's first GET /permissions/pending has been answered

  setUp(() {
    SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
    server = FakeServer();
    ws = FakeWs();
    pending = [];
    server.routes['GET /permissions/pending'] = (_) {
      _fetched = true;
      return pending;
    };
    ApiClient().useAdapterForTesting(server);
  });

  tearDown(() => ws.events.close());

  ProviderContainer container() {
    final c = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(ws)]);
    addTearDown(c.dispose);
    return c;
  }

  /// Waits until [done] is true (checked every 20 ms, for at most 3 s) -- or just a moment when no condition is given.
  Future<void> settle([bool Function()? done]) async {
    if (done == null) return Future.delayed(const Duration(milliseconds: 80));
    for (var i = 0; i < 150 && !done(); i++) {
      await Future.delayed(const Duration(milliseconds: 20));
    }
  }

  group('the pending list', () {
    test('reads the open requests from the server, hiding any past their time', () async {
      pending = [req(1), req(2, expires: DateTime.now().toUtc().subtract(const Duration(minutes: 1)).toIso8601String())];
      final c = container();
      c.read(pendingApprovalsProvider);
      await settle(() => c.read(pendingApprovalsProvider).items.isNotEmpty);
      final items = c.read(pendingApprovalsProvider).items;
      expect(items.map((i) => i.id), [1]);
      expect(items.first.taskId, 101);
      expect(items.first.surface, 'chat');
      expect(items.first.whereLabel, 'Chat');
    });

    test('live events add a request and take it away again, whoever answered', () async {
      final c = container();
      c.read(pendingApprovalsProvider);
      await settle();
      ws.push('permission.request', req(5));
      ws.push('permission.request', req(6, surface: 'file_manager'));
      await settle();
      expect(c.read(pendingApprovalsProvider).items.map((i) => i.id).toSet(), {5, 6});
      ws.push('permission.request', req(5)); // sent again after a reconnect: not shown twice
      await settle();
      expect(c.read(pendingApprovalsProvider).items.where((i) => i.id == 5).length, 1);
      for (final (type, id) in [('permission.approved', 5), ('permission.cancelled', 6)]) {
        ws.push(type, {'request_id': id});
      }
      await settle();
      expect(c.read(pendingApprovalsProvider).items, isEmpty);
      ws.push('permission.request', req(8));
      await settle();
      for (final type in ['permission.expired', 'permission.invalidated', 'permission.rejected']) {
        ws.push('permission.request', req(8));
        await settle();
        ws.push(type, {'request_id': 8});
        await settle();
        expect(c.read(pendingApprovalsProvider).items, isEmpty, reason: type);
      }
    });
  });

  group('answering', () {
    Future<ProviderContainer> withItems(List<Map<String, dynamic>> items) async {
      pending = items;
      final c = container();
      c.read(pendingApprovalsProvider);
      await settle(() => c.read(pendingApprovalsProvider).items.length == items.length);
      return c;
    }

    test('approve sends the mode; the card goes only after the server says yes', () async {
      server.routes['POST /permissions/1/approve'] = (_) => {'status': 'allowed_once'};
      final c = await withItems([req(1)]);
      final r = await c.read(pendingApprovalsProvider.notifier).answer(1, ApprovalChoice.session);
      expect(r.ok, isTrue);
      expect(server.bodies.where((b) => b.containsKey('mode')).last['mode'], 'session');
      expect(c.read(pendingApprovalsProvider).items, isEmpty);
      expect(c.read(pendingApprovalsProvider).inFlight, isEmpty);
    });

    test('reject uses its own endpoint', () async {
      server.routes['POST /permissions/2/reject'] = (_) => {'status': 'denied'};
      final c = await withItems([req(2)]);
      expect((await c.read(pendingApprovalsProvider.notifier).answer(2, ApprovalChoice.reject)).ok, isTrue);
      expect(server.calls, contains('POST /permissions/2/reject'));
    });

    test('a second tap while the first is on its way sends nothing', () async {
      server.routes['POST /permissions/1/approve'] = (_) => {'status': 'allowed_once'};
      final c = await withItems([req(1)]);
      final notifier = c.read(pendingApprovalsProvider.notifier);
      final first = notifier.answer(1, ApprovalChoice.once);
      expect(c.read(pendingApprovalsProvider).inFlight, {1}); // buttons are off from this moment
      final second = await notifier.answer(1, ApprovalChoice.reject);
      expect(second.code, 'BUSY');
      await first;
      expect(server.calls.where((k) => k.startsWith('POST /permissions/1/')).length, 1);
    });

    test('an expired or already-answered request is dropped, with the reason', () async {
      server.routes['POST /permissions/1/approve'] = (_) => (410, {'detail': 'expired', 'code': 'EXPIRED'});
      server.routes['POST /permissions/2/approve'] = (_) => (409, {'detail': 'x', 'code': 'ALREADY_RESOLVED'});
      final c = await withItems([req(1), req(2)]);
      final notifier = c.read(pendingApprovalsProvider.notifier);
      final a = await notifier.answer(1, ApprovalChoice.once);
      final b = await notifier.answer(2, ApprovalChoice.once);
      expect([a.ok, b.ok], [false, false]);
      expect(a.message, contains('expired'));
      expect(b.message, contains('already answered'));
      expect(c.read(pendingApprovalsProvider).items, isEmpty);
    });

    test('a changed task drops the old question and fetches the new one', () async {
      server.routes['POST /permissions/1/approve'] = (_) => (409, {'detail': 'changed', 'code': 'ACTION_CHANGED', 'new_request_id': 9});
      final c = await withItems([req(1)]);
      pending = [req(9)]; // what the server now holds
      final r = await c.read(pendingApprovalsProvider.notifier).answer(1, ApprovalChoice.once);
      expect(r.code, 'ACTION_CHANGED');
      await settle();
      expect(c.read(pendingApprovalsProvider).items.map((i) => i.id), [9]);
    });

    test('a failure that does not close the request keeps it, with an error and working buttons', () async {
      server.routes['POST /permissions/1/approve'] = (_) => (500, {'detail': 'boom'});
      final c = await withItems([req(1)]);
      final r = await c.read(pendingApprovalsProvider.notifier).answer(1, ApprovalChoice.once);
      expect(r.ok, isFalse);
      final s = c.read(pendingApprovalsProvider);
      expect(s.items.map((i) => i.id), [1]);
      expect(s.errors[1], isNotEmpty);
      expect(s.inFlight, isEmpty); // can be tried again
    });

    test('showing a request tells the server once, and only reports delivery', () async {
      server.routes['POST /permissions/1/acknowledge'] = (_) => {'status': 'pending'};
      final c = await withItems([req(1)]);
      final n = c.read(pendingApprovalsProvider.notifier);
      await n.displayed(1);
      await n.displayed(1);
      expect(server.calls.where((k) => k == 'POST /permissions/1/acknowledge').length, 1);
      expect(c.read(pendingApprovalsProvider).items.map((i) => i.id), [1]); // still waiting for an answer
    });
  });

  group('what the user sees', () {
    late SeededApprovals seeded;

    Future<void> show(WidgetTester t, Widget child, List<Map<String, dynamic>> items) async {
      seeded = SeededApprovals(items.map(PermissionItem.fromJson).toList());
      await t.pumpWidget(ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(ws), pendingApprovalsProvider.overrideWith(() => seeded)],
        child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))),
      ));
      await t.pump();
    }

    Widget cards() => Consumer(builder: (c, ref, _) {
          final items = ref.watch(pendingApprovalsProvider).items;
          return Column(children: [for (final i in items) ApprovalCard(item: i)]);
        });

    testWidgets('the card says what, why, where and how risky, and offers all four answers', (t) async {
      await show(t, cards(), [req(1, details: {'target': r'F:\Fyp'})]);
      expect(find.text('Approval needed'), findsOneWidget);
      expect(find.text('Take a screenshot'), findsOneWidget);
      expect(find.text('Sensitive risk'), findsOneWidget);
      expect(find.text('From Chat'), findsOneWidget);
      expect(find.textContaining('Expires in'), findsOneWidget);
      expect(find.text('Allow once'), findsOneWidget);
      expect(find.text('Allow for this session'), findsOneWidget);
      expect(find.text('Always allow this kind of task'), findsOneWidget);
      expect(find.text('Deny'), findsOneWidget);
      await t.tap(find.text('Show details'));
      await t.pump();
      expect(find.textContaining(r'F:\Fyp'), findsOneWidget);
      expect(seeded.shown, [1]); // the server is told it is on screen
    });

    testWidgets('a critical request has no "always" or "session" shortcut, and an elevated one says Windows asks too', (t) async {
      await show(t, cards(), [req(1, risk: 'critical', requirement: 'os_elevation')]);
      expect(find.text('Allow once'), findsOneWidget);
      expect(find.text('Allow for this session'), findsNothing);
      expect(find.text('Always allow this kind of task'), findsNothing);
      expect(find.textContaining('does not give administrator rights'), findsOneWidget);
    });

    testWidgets('a high-impact request explains why it is asking', (t) async {
      await show(t, cards(), [req(1, requirement: 'explicit_confirmation')]);
      expect(find.textContaining('will not do it without your OK'), findsOneWidget);
    });

    testWidgets('tapping Allow twice sends one answer, and the buttons are off while it is on its way', (t) async {
      await show(t, cards(), [req(1)]);
      seeded.hold = Completer<void>();
      await t.tap(find.text('Allow once'));
      await t.pump();
      final button = t.widget<ElevatedButton>(find.ancestor(of: find.text('Allow once'), matching: find.byType(ElevatedButton)));
      expect(button.onPressed, isNull); // disabled
      await t.tap(find.text('Allow once'), warnIfMissed: false);
      await t.tap(find.text('Deny'), warnIfMissed: false);
      await t.pump();
      expect(seeded.answers, [(1, ApprovalChoice.once)]);
      seeded.hold!.complete();
      await t.pump();
      await t.pump();
      expect(find.text('Approval needed'), findsNothing); // gone only once the answer was confirmed
    });


    testWidgets('a request that is here because the other app was away says so', (t) async {
      await show(t, cards(), [req(1, routing: 'rerouted'), req(2, routing: 'pending_center'), req(3)]);
      expect(find.text('Sent here because the device it started on was not connected'), findsOneWidget);
      expect(find.text('Kept here until you open it'), findsOneWidget);
      expect(find.byIcon(Icons.alt_route), findsNWidgets(2)); // nothing extra for a request shown live
    });

    testWidgets('a screen reader hears what is being asked, how risky it is and where it came from', (t) async {
      final handle = t.ensureSemantics();
      await show(t, cards(), [req(1, risk: 'dangerous')]);
      expect(find.bySemanticsLabel(RegExp(r'Approval needed: Take a screenshot\. dangerous risk\. From Chat')), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a tool screen shows only the questions for tasks started on it', (t) async {
      await show(t, const PendingApprovalsBanner(surface: 'file_manager'), [req(1, surface: 'file_manager'), req(2, surface: 'chat'), req(3, surface: 'applications')]);
      expect(find.text('Approval needed'), findsOneWidget);
      expect(find.text('From File Manager'), findsOneWidget);
    });

    testWidgets('a tool screen with nothing waiting shows nothing', (t) async {
      await show(t, const PendingApprovalsBanner(surface: 'file_manager'), [req(2, surface: 'chat')]);
      expect(find.text('Approval needed'), findsNothing);
    });

    testWidgets('no badge while nothing waits', (t) async {
      await show(t, const PendingApprovalsButton(), []);
      expect(find.byType(Badge), findsNothing);
    });

    testWidgets('the badge shows how many are waiting', (t) async {
      await show(t, const PendingApprovalsButton(), [req(1), req(2)]);
      expect(find.byType(Badge), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
    });
  });
}
