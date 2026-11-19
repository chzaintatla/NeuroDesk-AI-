import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/chat/views/chat_screen.dart';
import 'package:neurodesk/features/files/pc_files_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

void main() {
  testWidgets('File Management: real drives, open a drive, select, and send a file into the chat', (tester) async {
    SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
    final server = FakeServer();
    var next = 1;
    final answers = <int, Map<String, dynamic>>{};
    final ops = <Map<String, dynamic>>[];
    Map<String, dynamic> reply(Map<String, dynamic> body) {
      switch (body['op']) {
        case 'list_drives':
          return {'ok': true, 'drives': [
            {'letter': 'C:', 'path': r'C:\', 'label': '', 'available': true, 'total': 500e9, 'free': 100e9, 'type': 'fixed'},
            {'letter': 'D:', 'path': r'D:\', 'label': 'Data', 'available': true, 'total': 1000e9, 'free': 600e9, 'type': 'fixed'},
          ], 'places': [{'name': 'Documents', 'path': r'C:\Users\me\Documents'}]};
        case 'list_directory':
          return {'ok': true, 'path': r'D:\', 'items': [
            {'name': 'Projects', 'path': r'D:\Projects', 'kind': 'folder'},
            {'name': 'Resume.pdf', 'path': r'D:\Resume.pdf', 'kind': 'file', 'ext': '.pdf', 'size': 2048, 'modified': '2026-10-09T10:00:00'},
          ]};
        case 'send':
          return {'ok': true, 'file_id': 'f', 'name': 'Resume.pdf', 'size': 2048};
        default:
          return {'ok': true};
      }
    }
    server.routes['POST /files/op'] = (o) {
      final body = Map<String, dynamic>.from(o.data as Map);
      ops.add(body);
      final id = next++;
      answers[id] = reply(body);
      return {'command_id': id, 'status': 'pending', 'conversation_id': body['conversation_id']};
    };
    for (var i = 1; i < 20; i++) {
      server.routes['GET /commands/$i/result'] = (o) => {'status': 'completed', 'output': jsonEncode(answers[i] ?? {'ok': true})};
    }
    server.routes['POST /conversations'] = (o) => {'id': 42, 'title': 'New conversation', 'preview': '', 'is_archived': false};
    server.routes['GET /conversations'] = (o) => [];
    server.routes['GET /conversations/42'] = (o) => {'id': 42, 'title': 'x', 'preview': '', 'is_archived': false};
    server.routes['GET /conversations/42/messages?limit=50'] = (o) => {'messages': [], 'has_more': false};
    ApiClient().useAdapterForTesting(server);

    await tester.pumpWidget(ProviderScope(child: MaterialApp(home: Builder(builder: (c) => TextButton(
      onPressed: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const PcFilesScreen())), child: const Text('go'))))));
    await tester.tap(find.text('go'));
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 120)));
        await tester.pump(const Duration(milliseconds: 700));
      }
    }
    await settle();
    expect(find.text('Data (D:)'), findsOneWidget);
    expect(find.text('Local Disk (C:)'), findsOneWidget);
    expect(find.text('Documents'), findsOneWidget);

    await tester.tap(find.text('Data (D:)'));
    await settle();
    expect(ops.last['op'], 'list_directory');
    expect(find.text('Resume.pdf'), findsOneWidget);

    await tester.longPress(find.text('Resume.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select')); // long-press opens the actions; Select starts picking several
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Actions').first);
    await tester.pumpAndSettle();
    expect(find.text('Send in chat'), findsOneWidget);
    expect(find.text('Send as ZIP'), findsNothing);
    await tester.tap(find.text('Send in chat'));
    await settle();
    final send = ops.firstWhere((o) => o['op'] == 'send');
    expect(send['args']['path'], r'D:\Resume.pdf');
    expect(send['conversation_id'], 42); // into the open chat (made here), which the app then shows
    expect(find.byType(PcFilesScreen), findsNothing);
  });

  testWidgets('Folder picker: only folders, no file actions, and "Use" returns the open folder path', (tester) async {
    SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
    final server = FakeServer();
    var next = 1;
    final answers = <int, Map<String, dynamic>>{};
    server.routes['POST /files/op'] = (o) {
      final body = Map<String, dynamic>.from(o.data as Map);
      final id = next++;
      answers[id] = body['op'] == 'list_drives'
          ? {'ok': true, 'drives': [{'letter': 'D:', 'path': r'D:\', 'label': 'Data', 'available': true, 'total': 1000e9, 'free': 600e9, 'type': 'fixed'}], 'places': []}
          : {'ok': true, 'path': r'D:\', 'items': [
              {'name': 'Projects', 'path': r'D:\Projects', 'kind': 'folder'},
              {'name': 'Resume.pdf', 'path': r'D:\Resume.pdf', 'kind': 'file', 'ext': '.pdf', 'size': 2048, 'modified': '2026-10-09T10:00:00'},
            ]};
      return {'command_id': id, 'status': 'pending'};
    };
    for (var i = 1; i < 20; i++) {
      server.routes['GET /commands/$i/result'] = (o) => {'status': 'completed', 'output': jsonEncode(answers[i] ?? {'ok': true})};
    }
    ApiClient().useAdapterForTesting(server);
    String? picked;
    await tester.pumpWidget(ProviderScope(child: MaterialApp(home: Builder(builder: (c) => TextButton(
      onPressed: () async => picked = await Navigator.of(c).push<String>(MaterialPageRoute(builder: (_) => const PcFilesScreen(pickFolder: true))), child: const Text('go'))))));
    await tester.tap(find.text('go'));
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 120)));
        await tester.pump(const Duration(milliseconds: 700));
      }
    }
    await settle();
    expect(find.text('Choose a folder'), findsOneWidget);
    expect(find.byKey(const Key('useThisFolder')), findsNothing);       // nothing chosen at "This PC"
    expect(find.text('Files'), findsNothing);                           // no file search in the picker
    await tester.tap(find.text('Data (D:)'));
    await settle();
    expect(find.text('Projects'), findsOneWidget);
    expect(find.text('Resume.pdf'), findsNothing);                      // folders only
    await tester.longPress(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.text('Delete'), findsNothing);                          // no actions (no delete) from the picker
    await tester.tap(find.byKey(const Key('useThisFolder')));
    await tester.pumpAndSettle();
    expect(picked, r'D:\');
    expect(find.byType(PcFilesScreen), findsNothing);
  });

  test('sizes read naturally', () {
    expect(humanSize(5301), '5.2 KB');
    expect(humanSize(198797078528), '185 GB');
    expect(humanSize(12), '12 B');
    expect(humanSize(null), '');
  });

  test('follow-up suggestions fit the task that just finished', () {
    expect(ChatScreenFollowUps.forCommand('Open VS Code').first, contains('VS Code'));
    expect(ChatScreenFollowUps.forCommand('open chrome').first, contains('profile'));
    expect(ChatScreenFollowUps.forCommand('open claude').first, contains('Claude'));
    expect(ChatScreenFollowUps.forCommand('give me zain cv.pdf'), contains('Send me the folder '));
    expect(ChatScreenFollowUps.forCommand(null), isNotEmpty);
  });

  group('folders in the chat', () {
    late FakeServer server;
    late ProviderContainer c;
    late ChatViewModel chat;
    var nextId = 100;

    setUp(() {
      SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
      server = FakeServer();
      nextId = 100;
      server.routes['POST /conversations'] = (o) => {'id': 5, 'title': 'New conversation', 'is_archived': false};
      server.routes['GET /conversations'] = (o) => [];
      server.routes['POST /actions/run'] = (o) => {'command_id': nextId++, 'status': 'pending', 'label': 'x'};
      ApiClient().useAdapterForTesting(server);
      c = ProviderContainer();
      chat = c.read(chatViewModelProvider.notifier);
    });
    tearDown(() => c.dispose());

    List<ChatMessage> cards() => c.read(chatViewModelProvider).where((m) => m.isTask).toList();
    Map<String, dynamic> lastRun(String action) => server.bodies.lastWhere((b) => b['action'] == action);

    test('"send me the Fyp folder": pick a match, it is zipped, then the zip is sent', () async {
      server.routes['POST /flows/interpret'] = (o) => {
            'flow': 'find_folder', 'query': 'Fyp', 'title': 'Looking for the folder...',
            'run': {'action': 'folder_search', 'params': {'query': 'Fyp'}},
          };
      await chat.sendToDesktop('send me the Fyp folder');
      expect(lastRun('folder_search')['prompt'], 'send me the Fyp folder');

      chat.updateTaskStatus(100, 'Completed', r'F:\Fyp|26|2026-10-07 02:14' '\n' r'D:\Backup\Fyp|3|2025-01-01 10:00');
      final card = cards().single;
      expect(card.taskStatus, 'Choose');
      final items = (jsonDecode(card.taskOutput!.replaceFirst('__choices:', '')) as Map)['items'] as List;
      expect(items.map((i) => i['label']), ['Fyp', 'Fyp']);
      expect(items.first['kind'], 'folder');

      await chat.selectChoice(100, Map<String, dynamic>.from(items.first as Map));
      expect(lastRun('folder_zip')['params'], {'path': r'F:\Fyp'});
      expect(lastRun('folder_zip')['conversation_id'], 5);

      // the PC reports the zip; the phone asks for exactly that file next, once
      const zipOut = 'Zipped 120 files from F:\\Fyp\nZIP:C:\\Users\\HP\\AppData\\Local\\Temp\\NeuroDesk\\Fyp.zip|5300000';
      chat.updateTaskStatus(101, 'Completed', zipOut);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(lastRun('file_send')['params'], {'path': r'C:\Users\HP\AppData\Local\Temp\NeuroDesk\Fyp.zip'});
      final sends = server.bodies.where((b) => b['action'] == 'file_send').length;
      chat.updateTaskStatus(101, 'Completed', zipOut); // the same result again
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.bodies.where((b) => b['action'] == 'file_send').length, sends, reason: 'never sent twice');
      final zipCard = cards().firstWhere((m) => m.commandId == 101);
      expect(zipCard.text, contains('Zipped 120 files'));
    });

    test('a failed zip (too big) is shown as failed and nothing is sent', () async {
      server.routes['POST /flows/interpret'] = (o) => {'flow': null};
      await chat.sendPcFolder(r'D:\Movies');
      expect(lastRun('folder_zip')['prompt'], 'Send me the Movies folder');
      chat.updateTaskStatus(100, 'Failed', 'That folder is 9000 MB; folders over 1024 MB are too big to send.');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.bodies.where((b) => b['action'] == 'file_send'), isEmpty);
      expect(cards().single.taskStatus, 'Failed');
    });

    test('a task the server adds (sending a screenshot) gets a card, once, and its file result lands on it', () async {
      final msg = {'command_id': 77, 'message_type': 'task', 'content': 'On it: Send the file Screenshot-1.png', 'meta': {'command': 'Send the file Screenshot-1.png'}, 'command_status': 'pending'};
      chat.addServerTask(msg);
      chat.addServerTask(msg);
      expect(cards().where((m) => m.commandId == 77).length, 1);
      expect(cards().single.text, 'On it! Send the file Screenshot-1.png');
      chat.updateTaskStatus(77, 'Completed', 'Sent\n__file_id:abc\n__file_name:Screenshot-1.png');
      expect(cards().single.taskOutput, contains('__file_id:abc'));
    });

    test('a file picked in the PC browser goes into the chat, with the user\'s words saved', () async {
      await chat.sendPcFile(r'C:\Users\HP\Downloads\Zain CV.pdf');
      final run = lastRun('file_send');
      expect(run['params'], {'path': r'C:\Users\HP\Downloads\Zain CV.pdf'});
      expect(run['conversation_id'], 5);
      expect(run['prompt'], 'Send me Zain CV.pdf');
      expect(c.read(chatViewModelProvider).first.isUser, true);
    });
  });
}
