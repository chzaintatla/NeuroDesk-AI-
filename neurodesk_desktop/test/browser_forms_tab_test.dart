import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:neurodesk_desktop/core/permissions/pending_approvals.dart';
import 'package:neurodesk_desktop/features/browser/browser_screen.dart';
import 'package:neurodesk_desktop/features/browser/form_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Fill a form" lives inside Browser Automation, next to the browser controls, and says which chat and browser a
/// new form will use before the user starts one.
class _NoApprovals extends PendingApprovals {
  @override
  PendingState build() => const PendingState();
  @override
  Future<void> refresh() async {}
}

void main() {
  late List<String> calls;
  List<Map<String, dynamic>> chats = [];

  Future<Map<String, dynamic>> fake(String method, String path, [Map<String, dynamic>? body]) async {
    calls.add('$method $path');
    if (path == '/form-automation/sessions' && method == 'GET') return {'_list': []};
    if (path == '/conversations') return {'_list': chats};
    return {};
  }

  setUp(() {
    calls = [];
    chats = [];
    SharedPreferences.setMockInitialValues({});
  });

  Widget app(Widget home) => ProviderScope(
        overrides: [pendingApprovalsProvider.overrideWith(_NoApprovals.new)],
        child: MaterialApp.router(
          routerConfig: GoRouter(routes: [
            GoRoute(path: '/', builder: (_, _) => home),
            GoRoute(path: '/chat', builder: (_, _) => const Scaffold(body: Center(child: Text('chat screen')))),
          ]),
        ),
      );

  Future<void> openBrowser(WidgetTester t) async {
    await t.binding.setSurfaceSize(const Size(1400, 900));
    await t.pumpWidget(app(BrowserScreen(formApi: FormApi(call: fake))));
    await t.pumpAndSettle();
  }

  Future<void> openFormsTab(WidgetTester t) async {
    await t.tap(find.text('Fill a form'));
    await t.pumpAndSettle();
  }

  testWidgets('Browser Automation has a "Fill a form" tab beside the browser controls', (t) async {
    await openBrowser(t);
    expect(find.byKey(const Key('browser_mode')), findsOneWidget);
    expect(find.text('Browser Automation'), findsOneWidget);
    expect(find.byKey(const Key('start_form')), findsNothing); // the browser controls are showing
    await openFormsTab(t);
    expect(find.byKey(const Key('start_form')), findsOneWidget);
    expect(find.byKey(const Key('form_url')), findsOneWidget);
    expect(find.text('Fill a Form'), findsOneWidget); // only the start button: the form screen's own title is not repeated inside this one
    await t.tap(find.text('Browser'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('start_form')), findsNothing); // and back to the browser
  });

  testWidgets('with no chat yet it says to open one first', (t) async {
    await openBrowser(t);
    await openFormsTab(t);
    expect(find.text('Open a chat first; a form is started in it.'), findsOneWidget);
  });

  testWidgets('a chat without a browser says what to do, and starting is refused before asking the server', (t) async {
    chats = [{'id': 5, 'title': 'My chat', 'browser_label': null}];
    await openBrowser(t);
    await openFormsTab(t);
    expect(find.textContaining('has no browser chosen'), findsOneWidget);
    expect(find.byKey(const Key('open_chat')), findsOneWidget);
    await t.enterText(find.byKey(const Key('form_url')), 'https://forms.example.com/apply');
    await t.tap(find.byKey(const Key('start_form')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('form_error')), findsOneWidget);
    expect(find.textContaining('no browser chosen yet'), findsOneWidget);
    expect(calls.where((c) => c.startsWith('POST /form-automation/sessions')), isEmpty); // nothing was started
    await t.tap(find.byKey(const Key('open_chat')));
    await t.pumpAndSettle();
    expect(find.text('chat screen'), findsOneWidget); // taken to the chat to choose one
  });

  testWidgets('a chat with a browser names both, and a form is started in that chat', (t) async {
    chats = [{'id': 5, 'title': 'My chat', 'browser_label': 'Chrome · Work (me@company.com)'}];
    await openBrowser(t);
    await openFormsTab(t);
    expect(find.text('Chat "My chat" · Browser: Chrome · Work (me@company.com)'), findsOneWidget);
    await t.enterText(find.byKey(const Key('form_url')), 'https://forms.example.com/apply');
    await t.tap(find.byKey(const Key('start_form')));
    await t.pumpAndSettle();
    expect(calls, contains('POST /form-automation/sessions'));
    expect(find.byKey(const Key('form_error')), findsNothing);
  });

  testWidgets('the separate Forms screen shows the same line', (t) async {
    chats = [{'id': 5, 'title': 'Trip', 'browser_label': 'Edge · Personal'}];
    await t.binding.setSurfaceSize(const Size(1400, 900));
    await t.pumpWidget(app(FormScreen(api: FormApi(call: fake))));
    await t.pumpAndSettle();
    expect(find.text('Fill a Form'), findsNWidgets(2)); // its own title, and the start button
    expect(find.text('Chat "Trip" · Browser: Edge · Personal'), findsOneWidget);
  });
}
