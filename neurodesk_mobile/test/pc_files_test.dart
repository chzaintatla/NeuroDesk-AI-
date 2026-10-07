import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/chat/views/chat_screen.dart';
import 'package:neurodesk/features/files/pc_files_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

void main() {
  test('the PC listing is parsed: places, drives, folders and files', () {
    final e = PcEntry.parse([
      r'place|Downloads|C:\Users\HP\Downloads||',
      r'drive|New Volume (F:)|F:\|198797078528|241172475904',
      r'folder|Fyp|F:\Fyp||2026-10-06 19:47',
      r'file|README.md|F:\Fyp\README.md|5301|2026-09-15 15:32',
      'At line:1 char:5',
      '',
    ].join('\n'));
    expect(e.map((x) => x.kind), ['place', 'drive', 'folder', 'file']);
    expect(e[1].size, 198797078528);
    expect(e[1].total, 241172475904);
    expect(e[3].size, 5301);
    expect(e[3].isDir, false);
    expect(e[2].isDir, true);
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
