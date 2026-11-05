import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

Map<String, dynamic> serverMsg(int id, String role, String content, {String type = 'text', int? commandId, String? status, Map? meta, String at = '2026-10-07T10:30:00Z'}) => {
      'id': id, 'conversation_id': 5, 'role': role, 'content': content, 'message_type': type, 'command_id': commandId,
      if (commandId != null) 'command_status': status, 'meta': meta ?? {}, 'created_at': at,
    };

void main() {
  late FakeServer server;
  late ProviderContainer c;
  late ChatViewModel chat;
  late ConversationController convs;
  var nextConv = 5;

  setUp(() {
    SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
    server = FakeServer();
    nextConv = 5;
    server.routes['POST /conversations'] = (o) => {'id': nextConv++, 'title': 'New conversation', 'preview': '', 'is_archived': false};
    server.routes['GET /conversations'] = (o) => [];
    server.routes['POST /flows/interpret'] = (o) => {'flow': null};
    server.routes['POST /commands/send'] = (o) => {'id': 70, 'status': 'pending'};
    server.routes['POST /actions/run'] = (o) => {'command_id': 71, 'status': 'pending', 'label': 'x'};
    ApiClient().useAdapterForTesting(server);
    c = ProviderContainer();
    chat = c.read(chatViewModelProvider.notifier);
    convs = c.read(conversationControllerProvider.notifier);
  });
  tearDown(() => c.dispose());

  List<ChatMessage> shown() => c.read(chatViewModelProvider);

  test('the first message creates a conversation and is sent with its id; later ones reuse it', () async {
    await chat.sendToDesktop('open vs code');
    expect(server.calls.where((k) => k == 'POST /conversations').length, 1);
    expect(server.bodies.firstWhere((b) => b.containsKey('command'))['conversation_id'], 5);
    expect(c.read(conversationControllerProvider).activeId, 5);

    await chat.sendToDesktop('open my project');
    expect(server.calls.where((k) => k == 'POST /conversations').length, 1, reason: 'one conversation per chat');
    expect(server.bodies.where((b) => b.containsKey('command')).last['conversation_id'], 5);
  });

  test('the active conversation is remembered for the next launch', () async {
    await chat.sendToDesktop('hello');
    expect((await SharedPreferences.getInstance()).getInt('last_conversation_id'), 5);
  });

  test('a guided request saves the words once; the follow-up choice joins the same chat without repeating them', () async {
    server.routes['POST /flows/interpret'] = (o) => {
          'flow': 'find_file', 'query': 'cv', 'folder': 'main', 'title': 't',
          'run': {'action': 'file_search', 'params': {'query': 'cv', 'folder': 'main'}},
        };
    await chat.sendToDesktop('find my cv');
    final first = server.bodies.lastWhere((b) => b['action'] == 'file_search');
    expect(first['conversation_id'], 5);
    expect(first['prompt'], 'find my cv');

    chat.updateTaskStatus(71, 'Completed', r'C:\Users\HP\Downloads\cv.pdf|1000|2026-10-01 09:12');
    final item = {'label': 'cv.pdf', 'value': r'C:\Users\HP\Downloads\cv.pdf'};
    await chat.selectChoice(71, item);
    final send = server.bodies.lastWhere((b) => b['action'] == 'file_send');
    expect(send['conversation_id'], 5);
    expect(send.containsKey('prompt'), false, reason: 'the pick is not something the user typed');
  });

  test('a new chat is empty and creates its own conversation on the first message', () async {
    await chat.sendToDesktop('first chat');
    expect(shown(), isNotEmpty);
    convs.startNew();
    expect(shown(), isEmpty);
    expect(c.read(conversationControllerProvider).activeId, isNull);
    expect(c.read(conversationControllerProvider).activeTitle, 'NeuroDesk AI');
    await chat.sendToDesktop('second chat');
    expect(server.bodies.where((b) => b.containsKey('command')).last['conversation_id'], 6);
  });

  test('opening a saved conversation rebuilds the chat, merging each task result into its card', () async {
    server.routes['GET /conversations/5'] = (o) => {'id': 5, 'title': 'Open VS Code', 'preview': '', 'is_archived': false};
    server.routes['GET /conversations/5/messages?limit=50'] = (o) => {
          'has_more': false,
          'messages': [
            serverMsg(1, 'user', 'Open VS Code'),
            serverMsg(2, 'assistant', 'On it: Open VS Code', type: 'task', commandId: 9, status: 'completed', meta: {'command': 'Open VS Code'}),
            serverMsg(3, 'assistant', 'Opened Visual Studio Code', type: 'result', commandId: 9),
            serverMsg(4, 'user', 'Open the settings'),
            serverMsg(5, 'assistant', 'On it: Open the settings', type: 'task', commandId: 10, status: 'failed', meta: {'command': 'Open the settings'}),
            serverMsg(6, 'assistant', 'That did not work. Access denied', type: 'result', commandId: 10),
            serverMsg(7, 'assistant', 'I need a little more detail. Open an app / Search the web'),
          ],
        };
    await convs.open(5);
    final m = shown();
    expect(m.map((x) => x.isUser), [true, false, true, false, false], reason: 'result messages are merged, not listed');
    expect(m[0].text, 'Open VS Code');
    expect(m[1].isTask, true);
    expect(m[1].taskStatus, 'Completed');
    expect(m[1].taskOutput, 'Opened Visual Studio Code');
    expect(m[1].commandId, 9);
    expect(m[1].command, 'Open VS Code');
    expect(m[3].taskStatus, 'Failed');
    expect(m[3].taskOutput, contains('Access denied'));
    expect(m[4].isTask, false, reason: 'plain assistant text stays a normal bubble');
    expect(c.read(conversationControllerProvider).activeTitle, 'Open VS Code');
    expect(chat.hasMoreOlder, false);
  });

  test('a task still waiting for approval gets its Allow / Deny buttons back', () async {
    server.routes['GET /conversations/5'] = (o) => {'id': 5, 'title': 'Shut down', 'is_archived': false};
    server.routes['GET /conversations/5/messages?limit=50'] = (o) => {
          'has_more': false,
          'messages': [serverMsg(1, 'user', 'shut down'), serverMsg(2, 'assistant', 'On it: shut down', type: 'task', commandId: 12, status: 'awaiting_permission', meta: {'command': 'shut down'})],
        };
    // the open questions come from the database list the pending-approvals screen also uses
    server.routes['GET /permissions/pending'] = (o) => [{'request_id': 44, 'task_id': 12, 'command_id': 12, 'category': 'system', 'risk_level': 'critical'}];
    await convs.open(5);
    final card = shown().last;
    expect(card.taskStatus, 'Permission Required');
    expect(card.taskOutput, startsWith('__permission:'));
    expect(card.taskOutput, contains('"requestId":44'));
  });

  test('older messages load above the current ones, then stop when there are no more', () async {
    server.routes['GET /conversations/5'] = (o) => {'id': 5, 'title': 'Long chat', 'is_archived': false};
    server.routes['GET /conversations/5/messages?limit=50'] = (o) => {'has_more': true, 'messages': [serverMsg(60, 'user', 'newest question'), serverMsg(61, 'assistant', 'newest answer')]};
    server.routes['GET /conversations/5/messages?limit=50&before=60'] = (o) => {'has_more': false, 'messages': [serverMsg(10, 'user', 'older question'), serverMsg(11, 'assistant', 'older answer')]};
    await convs.open(5);
    expect(chat.hasMoreOlder, true);
    expect(shown().map((x) => x.text), ['newest question', 'newest answer']);

    await chat.loadOlder();
    expect(shown().map((x) => x.text), ['older question', 'older answer', 'newest question', 'newest answer']);
    expect(chat.hasMoreOlder, false);

    final before = server.calls.length;
    await chat.loadOlder();
    expect(server.calls.length, before, reason: 'nothing more to ask for');
  });

  test('a conversation that no longer exists leaves a clean chat', () async {
    // no route for it: the fake server answers 404
    await convs.open(99);
    expect(c.read(conversationControllerProvider).activeId, isNull);
    expect(shown(), isEmpty);
  });

  test('deleting the open conversation starts a new chat; deleting another leaves it alone', () async {
    await chat.sendToDesktop('hello');
    server.routes['DELETE /conversations/5'] = (o) => {'status': 'deleted'};
    server.routes['DELETE /conversations/8'] = (o) => {'status': 'deleted'};
    expect(await convs.delete(8), true);
    expect(c.read(conversationControllerProvider).activeId, 5);
    expect(await convs.delete(5), true);
    expect(c.read(conversationControllerProvider).activeId, isNull);
    expect(shown(), isEmpty);
  });

  test('a failed delete keeps the conversation', () async {
    await chat.sendToDesktop('hello');
    expect(await convs.delete(5), false); // 404 from the fake server
    expect(c.read(conversationControllerProvider).activeId, 5);
  });

  test('renaming updates the title in the list and in the header', () async {
    await chat.sendToDesktop('hello');
    server.routes['PATCH /conversations/5'] = (o) => {'id': 5, 'title': 'My chat'};
    expect(await convs.rename(5, 'My chat'), true);
    expect(c.read(conversationControllerProvider).activeTitle, 'My chat');
    convs.onServerTitle(5, 'Better title');
    expect(c.read(conversationControllerProvider).activeTitle, 'Better title');
    convs.onServerTitle(77, 'Someone else');
    expect(c.read(conversationControllerProvider).activeTitle, 'Better title', reason: 'other chats do not change the header');
  });

  test('the history list loads from the server and archived chats can be shown', () async {
    server.routes['GET /conversations'] = (o) => [
          {'id': 1, 'title': 'Today chat', 'preview': 'hi', 'last_message_at': DateTime.now().toUtc().toIso8601String(), 'is_archived': false},
        ];
    server.routes['GET /conversations?archived=true'] = (o) => [
          {'id': 2, 'title': 'Old one', 'preview': '', 'last_message_at': '2020-01-01T00:00:00Z', 'is_archived': true},
        ];
    await convs.refreshList();
    expect(c.read(conversationControllerProvider).items.map((x) => x.title), ['Today chat']);
    await convs.setShowArchived(true);
    expect(c.read(conversationControllerProvider).items.single.isArchived, true);
  });

  test('history groups by day', () {
    final now = DateTime(2026, 10, 7, 15);
    expect(groupOf(DateTime(2026, 10, 7, 9), now: now), 'Today');
    expect(groupOf(DateTime(2026, 10, 6, 23), now: now), 'Yesterday');
    expect(groupOf(DateTime(2026, 10, 3), now: now), 'Previous 7 days');
    expect(groupOf(DateTime(2026, 9, 20), now: now), 'Previous 30 days');
    expect(groupOf(DateTime(2026, 9, 1), now: now), 'Earlier');
    expect(groupOf(null, now: now), 'Earlier');
  });

  test('search needs text and returns the matching conversations', () async {
    server.routes['GET /conversations/search?q=vs%20code'.replaceAll('%20', '+')] = (o) => [
          {'id': 5, 'title': 'Open VS Code', 'preview': '', 'match': 'Opened Visual Studio Code', 'is_archived': false},
        ];
    expect(await convs.search('   '), isEmpty);
    final hits = await convs.search('vs code');
    expect(hits.single.match, 'Opened Visual Studio Code');
  });
}
