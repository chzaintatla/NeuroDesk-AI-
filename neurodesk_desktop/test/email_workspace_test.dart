import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:neurodesk_desktop/features/email/views/email_workspace_screen.dart';

Map<String, dynamic> _acct(int id, String email, {List scopes = const ['gmail.readonly', 'gmail.send'], String status = 'connected'}) =>
    {'id': id, 'kind': 'gmail_oauth', 'email': email, 'status': status, 'scopes': scopes};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'access_token': 't'}));

  test('only a connected account with the send permission can send', () {
    expect(accountCanSend(_acct(1, 'a@x.com')), isTrue);
    expect(accountCanSend(_acct(1, 'a@x.com', scopes: ['gmail.readonly'])), isFalse);
    expect(accountCanSend(_acct(1, 'a@x.com', status: 'reconnect_needed')), isFalse);
  });

  test('server errors read as the server\'s own message, never a raw body', () {
    expect(errorText(http.Response(jsonEncode({'detail': {'code': 'DRAFT_CHANGED', 'message': 'The email changed.'}}), 409)), 'The email changed.');
    expect(errorText(http.Response('<html>oops</html>', 500)), contains('500'));
  });

  testWidgets('inbox lists mail; reading then Reply opens a composer whose From is the account and whose send names the version', (t) async {
    await t.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final calls = <String>[];
    Map<String, dynamic>? sendBody;
    final client = MockClient((req) async {
      final path = '${req.method} ${req.url.path}';
      calls.add(path);
      http.Response ok(Object o) => http.Response(jsonEncode(o), 200);
      if (path == 'GET /email/accounts') return ok([_acct(1, 'me@gmail.com')]);
      if (path == 'GET /email/accounts/1/labels') return ok({'labels': [{'id': 'INBOX', 'name': 'Inbox', 'type': 'system'}]});
      if (path == 'GET /email/accounts/1/messages') {
        return ok({'messages': [{'id': 'm1', 'from': 'Ali <ali@example.com>', 'subject': 'Meeting', 'snippet': 'at 4pm', 'received_at': '2026-11-23T10:00:00Z', 'unread': true}], 'next_page_token': null});
      }
      if (path == 'GET /email/accounts/1/messages/m1') {
        return ok({'id': 'm1', 'from': 'Ali <ali@example.com>', 'to': 'me@gmail.com', 'subject': 'Meeting', 'body': 'See you at 4pm', 'attachments': [], 'received_at': '2026-11-23T10:00:00Z'});
      }
      if (path == 'POST /email/messages/m1/reply') {
        return ok({'id': 9, 'version': 1, 'email_account_id': 1, 'to': ['ali@example.com'], 'cc': [], 'bcc': [], 'subject': 'Re: Meeting', 'body': ''});
      }
      if (path == 'PATCH /email/drafts/9') return ok({'id': 9, 'version': 2});
      if (path == 'POST /email/drafts/9/send') {
        sendBody = jsonDecode(req.body) as Map<String, dynamic>;
        return ok({'record': {'verified': true}, 'message': "Sent, and Gmail's Sent folder confirms it."});
      }
      return http.Response('{}', 404);
    });
    await http.runWithClient(() async {
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: EmailWorkspaceScreen())));
      for (var i = 0; i < 6; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('Meeting'), findsOneWidget);
      await t.tap(find.textContaining('Meeting'));
      for (var i = 0; i < 4; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('See you at 4pm'), findsOneWidget);
      await t.tap(find.text('Reply').last);
      for (var i = 0; i < 4; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Re: Meeting'), findsWidgets);
      await t.tap(find.text('Review and send'));
      for (var i = 0; i < 4; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Send this email?'), findsOneWidget);
      expect(sendBody, isNull); // nothing sent before the approval dialog's Send
      await t.tap(find.widgetWithText(FilledButton, 'Send'));
      for (var i = 0; i < 4; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 100));
      }
    }, () => client);
    expect(sendBody, {'version': 2, 'approve': true});
    expect(find.textContaining('confirms it'), findsOneWidget);
  });
}
