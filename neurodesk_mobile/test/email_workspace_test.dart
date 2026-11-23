import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/tools/views/email_workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

const _scopes = ['gmail.readonly', 'gmail.send'];
Map<String, dynamic> _acct(int id, String email, {List scopes = _scopes, String status = 'connected'}) =>
    {'id': id, 'kind': 'gmail_oauth', 'email': email, 'status': status, 'scopes': scopes};

class _FixedPc extends PcStatusController {
  @override
  PcStatus build() => const PcStatus('online');
}

Widget _app(Widget home) => ProviderScope(overrides: [pcStatusProvider.overrideWith(_FixedPc.new)], child: MaterialApp(home: home));

void main() {
  test('only a connected account with the send permission can send', () {
    expect(accountCanSend(_acct(1, 'a@x.com')), isTrue);
    expect(accountCanSend(_acct(1, 'a@x.com', scopes: ['gmail.readonly'])), isFalse);
    expect(accountCanSend(_acct(1, 'a@x.com', status: 'reconnect_needed')), isFalse);
    expect(accountCanSend({'id': 2, 'kind': 'browser_session', 'status': 'connected', 'scopes': _scopes}), isFalse);
  });

  group('composer', () {
    late FakeServer server;
    late List<Map<String, dynamic>> posts;

    setUp(() {
      SharedPreferences.setMockInitialValues({'access_token': 't'});
      server = FakeServer();
      posts = [];
      server.routes['POST /email/drafts'] = (o) {
        posts.add({'path': '/email/drafts', ...Map<String, dynamic>.from(o.data as Map)});
        return {'id': 7, 'version': 1, 'from': 'me@gmail.com', 'email_account_id': 1};
      };
      server.routes['POST /email/drafts/7/send'] = (o) {
        posts.add({'path': '/email/drafts/7/send', ...Map<String, dynamic>.from(o.data as Map)});
        return {'record': {'verified': true}, 'message': "Sent, and Gmail's Sent folder confirms it."};
      };
      ApiClient().useAdapterForTesting(server);
    });

    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 6; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
        await t.pump(const Duration(milliseconds: 200));
      }
    }

    testWidgets('From is fixed to the account, the send names the draft version, and the result is shown', (t) async {
      await t.binding.setSurfaceSize(const Size(420, 1600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_app(EmailComposerScreen(accounts: [_acct(1, 'me@gmail.com')])));
      await settle(t);
      expect(find.text('me@gmail.com'), findsOneWidget); // shown as plain text, not an editable field
      expect(find.byType(DropdownButtonFormField<int>), findsNothing);

      await t.enterText(find.widgetWithText(TextField, 'To'), 'ali@example.com');
      await t.enterText(find.widgetWithText(TextField, 'Subject'), 'Project done');
      await t.enterText(find.widgetWithText(TextField, 'Message'), 'Hello Ali');
      await t.tap(find.text('Review and send'));
      await settle(t);
      expect(find.text('Send this email?'), findsOneWidget);
      expect(posts.where((p) => p['path'].endsWith('/send')), isEmpty); // nothing sent before approval
      await t.tap(find.widgetWithText(FilledButton, 'Send'));
      await settle(t);

      expect(posts.first.containsKey('from'), isFalse);
      expect(posts.first['email_account_id'], 1);
      expect(posts.first['to'], ['ali@example.com']);
      final send = posts.last;
      expect(send['path'], '/email/drafts/7/send');
      expect(send['version'], 1);
      expect(send['approve'], isTrue);
      expect(find.textContaining('confirms it'), findsOneWidget);
    });

    testWidgets('with two accounts the user chooses the sender; none can send shows a clear message', (t) async {
      await t.pumpWidget(_app(EmailComposerScreen(accounts: [_acct(1, 'me@gmail.com'), _acct(2, 'work@example.com')])));
      await settle(t);
      expect(find.byType(DropdownButtonFormField<int>), findsOneWidget);
      await t.pumpWidget(_app(EmailComposerScreen(accounts: [_acct(1, 'ro@gmail.com', scopes: ['gmail.readonly'])])));
      await settle(t);
      expect(find.textContaining('No connected account can send mail'), findsOneWidget);
    });
  });
}
