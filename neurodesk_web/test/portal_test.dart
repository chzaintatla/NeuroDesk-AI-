import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:neurodesk_web/app/router.dart';
import 'package:neurodesk_web/app/theme.dart';
import 'package:neurodesk_web/core/api.dart';
import 'package:neurodesk_web/core/widgets.dart';

class _FakeSession extends SessionNotifier {
  final Session s;
  _FakeSession(this.s);
  @override
  Session build() => s;
}

Session _user(String role) => Session(loading: false, me: {'id': 1, 'name': 'Test User', 'email': 't@example.com', 'role': role});

Future<GoRouter> _pump(WidgetTester t, Session s, {Size size = const Size(2600, 1200)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late GoRouter router;
  await t.pumpWidget(ProviderScope(
    overrides: [sessionProvider.overrideWith(() => _FakeSession(s))],
    child: Consumer(builder: (c, ref, _) {
      router = ref.watch(routerProvider);
      return MaterialApp.router(theme: buildTheme(), routerConfig: router);
    }),
  ));
  await t.pump();
  return router;
}

String _where(GoRouter r) => r.routeInformationProvider.value.uri.path;

void main() {
  testWidgets('a signed-out visitor cannot open the user or admin areas', (t) async {
    final r = await _pump(t, const Session(loading: false));
    r.go('/app/billing');
    await t.pump();
    expect(_where(r), '/login');
    r.go('/admin/payments');
    await t.pump();
    expect(_where(r), '/login');
    expect(find.text('Welcome back'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('an ordinary user is sent away from /admin', (t) async {
    final r = await _pump(t, _user('user'));
    r.go('/admin/users');
    await t.pump();
    expect(_where(r), '/app');
    await t.pump(const Duration(seconds: 30));
  });

  testWidgets('a support agent only reaches the ticket pages of /admin', (t) async {
    final r = await _pump(t, _user('support'));
    r.go('/admin/payments');
    await t.pump();
    expect(_where(r), '/admin/tickets');
    await t.pump(const Duration(seconds: 30));
  });

  testWidgets('documentation shortcuts open the real articles', (t) async {
    final r = await _pump(t, const Session(loading: false));
    r.go('/documentation/installation');
    await t.pump();
    expect(_where(r), '/documentation/install-agent');
    await t.pump(const Duration(seconds: 30)); // let the page's request time out
  });

  testWidgets('tables become cards on a phone and never overflow', (t) async {
    t.view.physicalSize = const Size(390, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(body: SingleChildScrollView(child: Padding(padding: const EdgeInsets.all(16), child: AppTable(columns: const ['Plan', 'Amount', 'Status'], rows: [
        [cellText('Pro · monthly'), cellText(r'$10'), const StatusBadge('pending')],
        [cellText('Starter · monthly'), cellText(r'$5'), const StatusBadge('approved')],
      ])))),
    ));
    expect(tester(t), isNull);
    expect(find.text('Amount'), findsNWidgets(2)); // one label per card
  });

  test('money and status helpers', () {
    expect(money(500), r'$5');
    expect(money(1050), r'$10.50');
    expect(titleCase('waiting_user'), 'Waiting User');
    expect(fmtDate(null), '—');
  });
}

Object? tester(WidgetTester t) => t.takeException();
