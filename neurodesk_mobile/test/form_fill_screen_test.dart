import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:neurodesk/core/permissions/pending_approvals.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/tools/views/form_fill_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

class _FixedPc extends PcStatusController {
  @override
  PcStatus build() => const PcStatus('online');
}

class _NoApprovals extends PendingApprovals {
  @override
  PendingState build() => const PendingState();
  @override
  Future<void> refresh() async {}
}

void main() {
  group('helpers', () {
    test('a form address is an http(s) address with a real host and no spaces', () {
      for (final ok in ['https://forms.example.com/apply', 'http://example.org/f?id=1', '  https://forms.gle/abc123  ']) {
        expect(looksLikeFormAddress(ok), isTrue, reason: ok);
      }
      for (final bad in ['', 'forms.example.com', 'ftp://example.com/x', 'https://localhost', 'https://exa mple.com', 'javascript:alert(1)', 'not a url', 'https://']) {
        expect(looksLikeFormAddress(bad), isFalse, reason: bad);
      }
    });

    test('the chat message is the address, then the details one per line', () {
      expect(formStartMessage(' https://a.example.com/f ', ''), 'Fill this form https://a.example.com/f');
      expect(formStartMessage('https://a.example.com/f', '  Full name: Zain\nEmail: z@example.com \n'), 'Fill this form https://a.example.com/f\nFull name: Zain\nEmail: z@example.com');
    });

    test('statuses read as sentences', () {
      expect(formStatusLabel('WAITING_FOR_APPROVAL'), 'Waiting for your approval');
      expect(formStatusLabel('COMPLETED'), 'Submitted');
      expect(formStatusLabel('SOMETHING_NEW'), 'Working on it');
    });
  });

  group('the screen', () {
    late FakeServer server;
    late ProviderContainer container;
    late List<Map<String, dynamic>> sentMessages;
    String? browserLabel;
    List<Map<String, dynamic>> sessions = [];

    setUp(() {
      SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
      server = FakeServer();
      sentMessages = [];
      browserLabel = 'Chrome · Work (me@company.com)';
      sessions = [];
      server.routes['GET /conversations'] = (_) => [];
      server.routes['POST /conversations'] = (_) => {'id': 5, 'title': 'New chat', 'is_archived': false}; // each form starts in a fresh chat
      server.routes['GET /conversations/5'] = (_) => {'id': 5, 'title': 'Forms', 'is_archived': false, 'browser_label': browserLabel};
      server.routes['GET /conversations/9'] = (_) => {'id': 9, 'title': 'Old form', 'is_archived': false, 'browser_label': browserLabel};
      server.routes['GET /conversations/5/messages?limit=50'] = (_) => {'messages': [], 'has_more': false};
      server.routes['GET /conversations/9/messages?limit=50'] = (_) => {'messages': [], 'has_more': false};
      server.routes['GET /form-automation/sessions'] = (_) => sessions;
      server.routes['POST /flows/interpret'] = (_) => {'flow': null};
      server.routes['POST /commands/send'] = (o) {
        sentMessages.add(Map<String, dynamic>.from(o.data as Map));
        return {'id': 77, 'status': 'completed', 'conversation_id': 5};
      };
      ApiClient().useAdapterForTesting(server);
      container = ProviderContainer(overrides: [pcStatusProvider.overrideWith(_FixedPc.new), pendingApprovalsProvider.overrideWith(_NoApprovals.new)]);
      addTearDown(container.dispose);
    });

    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
        await t.pump(const Duration(milliseconds: 200));
      }
    }

    Future<void> open(WidgetTester t) async {
      await t.binding.setSurfaceSize(const Size(420, 2000)); // tall, so the whole list is built
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.runAsync(() => container.read(conversationControllerProvider.notifier).open(5));
      await t.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const FormFillScreen())), child: const Text('go')))),
        ),
      ));
      await t.tap(find.text('go'));
      await settle(t);
    }

    Finder startFinder() => find.byWidgetPredicate((w) => w is FilledButton); // FilledButton.icon is a subclass
    FilledButton startButton(WidgetTester t) => t.widget<FilledButton>(startFinder());

    testWidgets('names the chosen browser; starting needs a valid address', (t) async {
      await open(t);
      expect(find.text('Browser: Chrome · Work (me@company.com)'), findsOneWidget);
      expect(startButton(t).onPressed, isNull); // nothing typed yet
      await t.enterText(find.byType(TextField).first, 'not a url');
      await t.pump();
      expect(find.text('Enter a web address that starts with https://'), findsOneWidget);
      expect(startButton(t).onPressed, isNull);
      await t.enterText(find.byType(TextField).first, 'https://forms.example.com/apply');
      await t.pump();
      expect(find.text('Enter a web address that starts with https://'), findsNothing);
      expect(startButton(t).onPressed, isNotNull);
    });

    testWidgets('Start sends the form request into the chat and shows the chat', (t) async {
      await open(t);
      await t.enterText(find.byType(TextField).first, 'https://forms.example.com/apply');
      await t.enterText(find.byType(TextField).last, 'Full name: Zain Ahmed\nEmail: zain@example.com');
      await t.pump();
      await t.ensureVisible(startFinder());
      await t.tap(startFinder());
      await settle(t);
      expect(sentMessages, isNotEmpty);
      expect(sentMessages.first.values.whereType<String>(), contains('Fill this form https://forms.example.com/apply\nFull name: Zain Ahmed\nEmail: zain@example.com'));
      expect(container.read(mainTabProvider), MainTab.chat.index);   // the review and approval happen there
      expect(find.byType(FormFillScreen), findsNothing);              // and this screen is closed
    });

    testWidgets('with no browser chosen, Start stays off and "Choose a browser" asks the chat for one', (t) async {
      browserLabel = null;
      await open(t);
      expect(find.text('No browser chosen yet'), findsOneWidget);
      await t.enterText(find.byType(TextField).first, 'https://forms.example.com/apply');
      await t.pump();
      expect(startButton(t).onPressed, isNull);                      // a valid address is not enough
      expect(find.text('Choose a browser above to start.'), findsOneWidget);
      await t.tap(find.text('Choose a browser'));
      await settle(t);
      expect(sentMessages.map((m) => m.values.whereType<String>().toList()).expand((x) => x), contains('browser automation'));
      expect(container.read(mainTabProvider), MainTab.chat.index);
    });

    testWidgets('recent forms are listed in plain words and open their own chat', (t) async {
      sessions = [
        {'id': 1, 'conversation_id': 9, 'form_title': 'Scholarship application', 'domain': 'uni.example.com', 'workflow_status': 'WAITING_FOR_APPROVAL'},
        {'id': 2, 'conversation_id': 5, 'domain': 'shop.example.com', 'workflow_status': 'COMPLETED'},
      ];
      await open(t);
      await t.ensureVisible(find.text('Scholarship application'));
      expect(find.text('Waiting for your approval'), findsOneWidget);
      expect(find.text('shop.example.com'), findsOneWidget);
      expect(find.text('Submitted'), findsOneWidget);
      await t.tap(find.text('Scholarship application'));
      await settle(t);
      expect(server.calls, contains('GET /conversations/9'));        // that form's chat was opened
      expect(container.read(mainTabProvider), MainTab.chat.index);
    });
  });
}
