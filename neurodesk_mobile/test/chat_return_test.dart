import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/chat/chat_return.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

void main() {
  group('the way back', () {
    test('goes back once, and only once', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      var opened = 0;
      c.read(chatReturnProvider.notifier).arm(() => opened++);
      expect(c.read(chatReturnProvider.notifier).goBack(), isTrue);
      expect(c.read(chatReturnProvider.notifier).goBack(), isFalse);
      expect(opened, 1);
    });

    test('an old one that was never used does not fire later', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      var opened = 0;
      c.read(chatReturnProvider.notifier).arm(() => opened++, at: DateTime.now().subtract(const Duration(minutes: 11)));
      expect(c.read(chatReturnProvider.notifier).goBack(), isFalse);
      expect(opened, 0);
    });

    testWidgets('a screen sent to the chat comes back, rebuilt, once the chat is done', (tester) async {
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: Builder(
              builder: (home) => TextButton(
                onPressed: () => Navigator.of(home).push(MaterialPageRoute(
                  builder: (_) => Scaffold(
                    body: Builder(
                      builder: (form) => TextButton(
                        onPressed: () {
                          rememberScreenForChat(form); // what the form screen does before it sends the user to the chat
                          Navigator.of(form).popUntil((r) => r.isFirst);
                        },
                        child: const Text('Form screen'),
                      ),
                    ),
                  ),
                )),
                child: const Text('Chat'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Form screen'));
      await tester.pumpAndSettle();
      expect(find.text('Form screen'), findsNothing); // the user is in the chat now

      ProviderScope.containerOf(tester.element(find.text('Chat'))).read(chatReturnProvider.notifier).goBack(); // the chat is done
      await tester.pumpAndSettle();
      expect(find.text('Form screen'), findsOneWidget); // back on the screen that asked
    });

    testWidgets('from the main screen itself there is nothing to go back to', (tester) async {
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: Builder(builder: (ctx) => TextButton(onPressed: () => rememberScreenForChat(ctx), child: const Text('go')))),
        ),
      ));
      await tester.tap(find.text('go'));
      expect(ProviderScope.containerOf(tester.element(find.text('go'))).read(chatReturnProvider), isNull);
    });
  });

  group('the chat takes the user back after the answer', () {
    late FakeServer server;
    late ProviderContainer c;
    late ChatViewModel vm;
    var opened = 0;

    setUp(() {
      SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
      server = FakeServer();
      server.routes['POST /conversations'] = (o) => {'id': 5, 'title': 'New chat'};
      ApiClient().useAdapterForTesting(server);
      c = ProviderContainer();
      vm = c.read(chatViewModelProvider.notifier);
      opened = 0;
      c.read(chatReturnProvider.notifier).arm(() => opened++);
    });
    tearDown(() => c.dispose());

    test('not while the chat still asks something, and once the last answer is in', () async {
      // "Which browser?" -> the user answers -> "Which profile?" (still a question: stay) -> the user answers -> done
      server.routes['POST /commands/send'] = (o) => {'id': 1, 'status': 'clarification_needed'};
      await vm.selectClarificationOption(1, 'Chrome');
      expect(opened, 0, reason: 'the next question has to be answered first');

      server.routes['POST /commands/send'] = (o) => {'id': 2, 'status': 'pending'};
      await vm.selectClarificationOption(1, 'Work (me@company.com)');
      expect(opened, 1, reason: 'nothing more is asked: back to the screen that started it');

      await vm.selectClarificationOption(1, 'anything else later');
      expect(opened, 1, reason: 'it goes back once');
    });

    test('picking a file from the list of matches goes back too', () async {
      server.routes['POST /actions/run'] = (o) => {'command_id': 100, 'status': 'pending', 'label': 'x'};
      server.routes['POST /flows/interpret'] = (o) => {
            'flow': 'find_file', 'query': 'cv', 'folder': 'downloads', 'title': 't',
            'run': {'action': 'file_search', 'params': {'query': 'cv', 'folder': 'downloads'}},
          };
      await vm.sendToDesktop('find my cv');
      vm.updateTaskStatus(100, 'Completed', r'C:\Users\HP\Downloads\Zain CV.pdf|182400|2026-10-01 09:12');
      expect(opened, 0);
      await vm.selectChoice(100, {'label': 'Zain CV.pdf', 'value': r'C:\Users\HP\Downloads\Zain CV.pdf'});
      expect(opened, 1);
    });

    test('typing in the chat yourself never takes you anywhere', () async {
      c.read(chatReturnProvider.notifier).clear(); // no screen sent the user here
      server.routes['POST /commands/send'] = (o) => {'id': 3, 'status': 'pending'};
      await vm.selectClarificationOption(1, 'Chrome');
      expect(opened, 0);
    });
  });
}
