// Tool screens run their requests in the chat: saved in the open conversation (or a new one), then Chat is shown.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/run_in_chat.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

void main() {
  late FakeServer server;

  setUp(() {
    SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
    server = FakeServer();
    server.routes['POST /conversations'] = (o) => {'id': 9, 'title': 'New conversation', 'preview': '', 'is_archived': false};
    server.routes['GET /conversations'] = (o) => [];
    server.routes['GET /conversations/9'] = (o) => {'id': 9, 'title': 'Email ali', 'preview': '', 'is_archived': false};
    server.routes['GET /conversations/9/messages?limit=50'] = (o) => {'messages': [], 'has_more': false};
    server.routes['POST /actions/run'] = (o) => {'command_id': 71, 'status': 'pending', 'label': 'Send email'};
    ApiClient().useAdapterForTesting(server);
  });

  testWidgets('Compose Email from Tools runs in a saved chat and opens the Chat tab', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    late BuildContext toolContext;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: Builder(builder: (home) => TextButton(
        onPressed: () => Navigator.of(home).push(MaterialPageRoute(builder: (tool) {
          toolContext = tool;
          return const Text('compose');
        })),
        child: const Text('open'),
      ))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    String? error;
    await tester.runAsync(() async {
      error = await runActionInChat(toolContext, deviceId: 1, action: 'mail_send', params: {'to': 'ali@x.com', 'subject': 'Hi'}, prompt: 'Send email: ali@x.com · Hi');
    });
    await tester.pumpAndSettle();

    expect(error, isNull);
    final sent = server.bodies.firstWhere((b) => b['action'] == 'mail_send');
    expect(sent['conversation_id'], 9);
    expect(sent['prompt'], 'Send email: ali@x.com · Hi');
    expect(container.read(conversationControllerProvider).activeId, 9);
    expect(container.read(mainTabProvider), MainTab.chat.index);
    expect(find.text('compose'), findsNothing, reason: 'back on the main screen');
  });
}
