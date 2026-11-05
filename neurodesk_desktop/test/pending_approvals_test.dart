import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:neurodesk_desktop/core/network/websocket_service.dart';
import 'package:neurodesk_desktop/core/permissions/pending_approvals.dart';
import 'package:neurodesk_desktop/core/widgets/approval_card.dart';
import 'package:neurodesk_desktop/features/agent/views/approval_host.dart';
import 'package:neurodesk_desktop/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A socket stand-in that lets a test push the server's live events.
class FakeWs extends DesktopWebSocketService {
  final events = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get messages => events.stream;
  void push(String type, Map<String, dynamic> payload) => events.add({'type': type, 'payload': payload});
}

/// The approvals state with a fixed list and no network: screens are tested against what they are given.
/// `answer` is held open until the test lets it finish, so "an answer is on its way" can be looked at.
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

class StubChat extends ChatViewModel {
  final int? active;
  StubChat(this.active);
  @override
  ChatState build() => ChatState(activeId: active);
}

Map<String, dynamic> req(int id, {String surface = 'chat', String risk = 'sensitive', String requirement = 'app_approval', int? conv = 7, String? expires, Map<String, dynamic>? details, String platform = 'desktop', String routing = 'delivered'}) => {
      'request_id': id, 'id': id, 'task_id': id + 100, 'command_id': id + 100, 'conversation_id': conv, 'category': 'system',
      'risk_level': risk, 'status': 'pending', 'summary': 'Take a screenshot', 'execution_requirement': requirement,
      'initiating_platform': platform, 'initiating_surface': surface, 'ui_route': 'desktop:$surface', 'routing_status': routing,
      'details': details ?? {}, 'expires_at': expires ?? DateTime.now().toUtc().add(const Duration(minutes: 4)).toIso8601String(),
    };

void main() {
  late FakeWs ws;
  late List<Map<String, dynamic>> pending;
  late List<String> calls;
  late List<Map<String, dynamic>> bodies;
  late Map<String, (int, Object?) Function()> routes;

  setUp(() {
    SharedPreferences.setMockInitialValues({'access_token': 't', 'device_id': 1});
    ws = FakeWs();
    pending = [];
    calls = [];
    bodies = [];
    routes = {'GET /permissions/pending': () => (200, pending)};
  });

  tearDown(() => ws.events.close());

  /// Runs [body] with HTTP answered by the fake server.
  Future<void> withServer(Future<void> Function(ProviderContainer c) body) {
    final client = MockClient((r) async {
      final key = '${r.method} ${r.url.path}';
      calls.add(key);
      if (r.body.isNotEmpty) bodies.add((jsonDecode(r.body) as Map).cast<String, dynamic>());
      final route = routes[key];
      if (route == null) return http.Response(jsonEncode({'detail': 'no route $key'}), 404);
      final (status, payload) = route();
      return http.Response(jsonEncode(payload), status, headers: {'content-type': 'application/json'});
    });
    return http.runWithClient(() async {
      final c = ProviderContainer(overrides: [desktopWsServiceProvider.overrideWithValue(ws)]);
      try {
        await body(c);
      } finally {
        c.dispose();
      }
    }, () => client);
  }

  Future<void> settle(bool Function() done) async {
    for (var i = 0; i < 150 && !done(); i++) {
      await Future.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> quiet() => Future.delayed(const Duration(milliseconds: 80));

  group('the pending list', () {
    test('reads the open requests from the server, hiding any past their time', () async {
      pending = [req(1), req(2, expires: DateTime.now().toUtc().subtract(const Duration(minutes: 1)).toIso8601String())];
      await withServer((c) async {
        c.read(pendingApprovalsProvider);
        await settle(() => c.read(pendingApprovalsProvider).items.isNotEmpty);
        final items = c.read(pendingApprovalsProvider).items;
        expect(items.map((i) => i.id), [1]);
        expect(items.first.taskId, 101);
        expect(items.first.whereLabel, 'Chat');
        expect(items.first.screenPath, isNull);
        expect(PermissionItem.fromJson(req(3, surface: 'file_manager')).screenPath, '/files');
      });
    });

    test('live events add a request and take it away again, whoever answered', () async {
      await withServer((c) async {
        c.read(pendingApprovalsProvider);
        await quiet();
        ws.push('permission.request', req(5));
        ws.push('permission.request', req(6, surface: 'file_manager'));
        await quiet();
        expect(c.read(pendingApprovalsProvider).items.map((i) => i.id).toSet(), {5, 6});
        ws.push('permission.request', req(5)); // sent again after a reconnect: not shown twice
        await quiet();
        expect(c.read(pendingApprovalsProvider).items.where((i) => i.id == 5).length, 1);
        ws.push('permission.approved', {'request_id': 5});
        ws.push('permission.cancelled', {'request_id': 6});
        await quiet();
        expect(c.read(pendingApprovalsProvider).items, isEmpty);
        for (final type in ['permission.expired', 'permission.invalidated', 'permission.rejected']) {
          ws.push('permission.request', req(8));
          await quiet();
          ws.push(type, {'request_id': 8});
          await quiet();
          expect(c.read(pendingApprovalsProvider).items, isEmpty, reason: type);
        }
      });
    });
  });

  group('answering', () {
    Future<void> withItems(List<Map<String, dynamic>> items, Future<void> Function(ProviderContainer c, PendingApprovals n) body) async {
      pending = items;
      await withServer((c) async {
        c.read(pendingApprovalsProvider);
        await settle(() => c.read(pendingApprovalsProvider).items.length == items.length);
        await body(c, c.read(pendingApprovalsProvider.notifier));
      });
    }

    test('approve sends the mode; the card goes only after the server says yes', () async {
      routes['POST /permissions/1/approve'] = () => (200, {'status': 'allowed_once'});
      await withItems([req(1)], (c, n) async {
        final r = await n.answer(1, ApprovalChoice.session);
        expect(r.ok, isTrue);
        expect(bodies.last['mode'], 'session');
        expect(c.read(pendingApprovalsProvider).items, isEmpty);
        expect(c.read(pendingApprovalsProvider).inFlight, isEmpty);
      });
    });

    test('reject uses its own endpoint', () async {
      routes['POST /permissions/2/reject'] = () => (200, {'status': 'denied'});
      await withItems([req(2)], (c, n) async {
        expect((await n.answer(2, ApprovalChoice.reject)).ok, isTrue);
        expect(calls, contains('POST /permissions/2/reject'));
      });
    });

    test('a second click while the first is on its way sends nothing', () async {
      routes['POST /permissions/1/approve'] = () => (200, {'status': 'allowed_once'});
      await withItems([req(1)], (c, n) async {
        final first = n.answer(1, ApprovalChoice.once);
        expect(c.read(pendingApprovalsProvider).inFlight, {1}); // buttons are off from this moment
        expect((await n.answer(1, ApprovalChoice.reject)).code, 'BUSY');
        await first;
        expect(calls.where((k) => k.startsWith('POST /permissions/1/')).length, 1);
      });
    });

    test('an expired or already-answered request is dropped, with the reason', () async {
      routes['POST /permissions/1/approve'] = () => (410, {'detail': 'expired', 'code': 'EXPIRED'});
      routes['POST /permissions/2/approve'] = () => (409, {'detail': 'x', 'code': 'ALREADY_RESOLVED'});
      await withItems([req(1), req(2)], (c, n) async {
        final a = await n.answer(1, ApprovalChoice.once);
        final b = await n.answer(2, ApprovalChoice.once);
        expect([a.ok, b.ok], [false, false]);
        expect(a.message, contains('expired'));
        expect(b.message, contains('already answered'));
        expect(c.read(pendingApprovalsProvider).items, isEmpty);
      });
    });

    test('a changed task drops the old question and fetches the new one', () async {
      routes['POST /permissions/1/approve'] = () => (409, {'detail': 'changed', 'code': 'ACTION_CHANGED', 'new_request_id': 9});
      await withItems([req(1)], (c, n) async {
        pending = [req(9)]; // what the server now holds
        expect((await n.answer(1, ApprovalChoice.once)).code, 'ACTION_CHANGED');
        await settle(() => c.read(pendingApprovalsProvider).items.any((i) => i.id == 9));
        expect(c.read(pendingApprovalsProvider).items.map((i) => i.id), [9]);
      });
    });

    test('a failure that does not close the request keeps it, with an error and working buttons', () async {
      routes['POST /permissions/1/approve'] = () => (500, {'detail': 'boom'});
      await withItems([req(1)], (c, n) async {
        expect((await n.answer(1, ApprovalChoice.once)).ok, isFalse);
        final s = c.read(pendingApprovalsProvider);
        expect(s.items.map((i) => i.id), [1]);
        expect(s.errors[1], isNotEmpty);
        expect(s.inFlight, isEmpty); // can be tried again
      });
    });

    test('showing a request tells the server once, and only reports delivery', () async {
      routes['POST /permissions/1/acknowledge'] = () => (200, {'status': 'pending'});
      await withItems([req(1)], (c, n) async {
        await n.displayed(1);
        await n.displayed(1);
        expect(calls.where((k) => k == 'POST /permissions/1/acknowledge').length, 1);
        expect(c.read(pendingApprovalsProvider).items.map((i) => i.id), [1]); // still waiting for an answer
      });
    });
  });

  group('what the user sees', () {
    late SeededApprovals seeded;

    Future<void> show(WidgetTester t, Widget child, List<Map<String, dynamic>> items) async {
      seeded = SeededApprovals(items.map(PermissionItem.fromJson).toList());
      await t.binding.setSurfaceSize(const Size(1200, 900));
      await t.pumpWidget(ProviderScope(
        overrides: [desktopWsServiceProvider.overrideWithValue(ws), pendingApprovalsProvider.overrideWith(() => seeded)],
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
      expect(find.text('Always allow'), findsOneWidget);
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
      expect(find.text('Always allow'), findsNothing);
      expect(find.textContaining('does not give administrator rights'), findsOneWidget);
    });

    testWidgets('clicking Allow twice sends one answer, and the buttons are off while it is on its way', (t) async {
      await show(t, cards(), [req(1)]);
      seeded.hold = Completer<void>();
      await t.tap(find.text('Allow once'));
      await t.pump();
      expect(t.widget<ButtonStyleButton>(find.ancestor(of: find.text('Allow once'), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton))).onPressed, isNull);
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
      expect(find.text('From File Management'), findsOneWidget);
    });

    testWidgets('the chat shows only the open conversation\'s questions', (t) async {
      await show(t, const PendingApprovalsBanner(surface: 'chat', conversationId: 7), [req(1, conv: 7), req(2, conv: 9)]);
      expect(find.text('Approval needed'), findsOneWidget);
    });
  });

  group('the badge and the list of everything waiting', () {
    late SeededApprovals seeded;

    Future<void> mount(WidgetTester t, String start, List<Map<String, dynamic>> items, {int? openChat}) async {
      seeded = SeededApprovals(items.map(PermissionItem.fromJson).toList());
      final router = GoRouter(initialLocation: start, routes: [
        for (final p in ['/files', '/apps', '/chat', '/terminal'])
          GoRoute(path: p, builder: (_, _) => ApprovalHost(child: Scaffold(body: Center(child: Text('screen $p'))))),
      ]);
      await t.binding.setSurfaceSize(const Size(1200, 900));
      await t.pumpWidget(ProviderScope(
        overrides: [
          desktopWsServiceProvider.overrideWithValue(ws),
          pendingApprovalsProvider.overrideWith(() => seeded),
          chatViewModelProvider.overrideWith(() => StubChat(openChat)),
        ],
        child: MaterialApp.router(routerConfig: router),
      ));
      await t.pumpAndSettle();
    }

    testWidgets('nothing shows when the only question is already on this screen', (t) async {
      await mount(t, '/files', [req(1, surface: 'file_manager')]);
      expect(find.textContaining('approval'), findsNothing);
    });

    testWidgets('a question from another screen is kept reachable, opens the list, and the list opens the task', (t) async {
      await mount(t, '/files', [req(1, surface: 'applications'), req(2, surface: 'file_manager')]);
      expect(find.text('1 approval waiting'), findsOneWidget); // only the one that is NOT on this screen
      await t.tap(find.text('1 approval waiting'));
      await t.pumpAndSettle();
      expect(find.text('Pending approvals'), findsOneWidget);
      expect(find.text('Approval needed'), findsNWidgets(2)); // the list holds everything waiting
      await t.tap(find.text('Open the task').first);
      await t.pumpAndSettle();
      expect(find.text('screen /apps'), findsOneWidget); // taken to where the application task started
    });

    testWidgets('on the chat, another conversation\'s question is not treated as on screen', (t) async {
      await mount(t, '/chat', [req(1, conv: 7), req(2, conv: 9)], openChat: 7);
      expect(find.text('1 approval waiting'), findsOneWidget);
    });

    testWidgets('on a screen with no tool (e.g. the dashboard path), every question is in the badge', (t) async {
      await mount(t, '/terminal', [req(1, surface: 'chat'), req(2, surface: 'file_manager')]);
      expect(find.text('2 approvals waiting'), findsOneWidget);
    });
  });
}
