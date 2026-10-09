import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

const _files = r'C:\Users\HP\Downloads\Zain CV.pdf|182400|2026-10-01 09:12'
    '\n'
    r'C:\Users\HP\Documents\zain cv old.pdf|90112|2025-03-04 18:40';

void main() {
  late FakeServer server;
  late ProviderContainer c;
  late ChatViewModel vm;
  var nextId = 100;

  // ignore: unused_element
  Map<String, dynamic> lastBody(String route) => server.bodies.lastWhere((b) => b.containsKey('action') || b.containsKey('text') || b.containsKey('command'));

  setUp(() {
    SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
    server = FakeServer();
    nextId = 100;
    server.routes['POST /actions/run'] = (o) => {'command_id': nextId++, 'status': 'pending', 'label': 'x'};
    ApiClient().useAdapterForTesting(server);
    c = ProviderContainer();
    vm = c.read(chatViewModelProvider.notifier);
  });
  tearDown(() => c.dispose());

  List<ChatMessage> cards() => c.read(chatViewModelProvider).where((m) => m.isTask).toList();

  test('a file request lists the matches; picking one sends exactly that path', () async {
    server.routes['POST /flows/interpret'] = (o) => {
          'flow': 'find_file', 'query': 'zain cv.pdf', 'folder': 'downloads', 'title': 'Searching your Downloads folder...',
          'run': {'action': 'file_search', 'params': {'query': 'zain cv.pdf', 'folder': 'downloads'}},
        };
    await vm.sendToDesktop('find this file "zain cv.pdf" from downloads');
    expect(server.calls.where((k) => k == 'POST /commands/send'), isEmpty, reason: 'the planner must not also run');
    expect(cards().single.text, 'Searching your Downloads folder...');
    expect(cards().single.taskStatus, 'Running');

    vm.updateTaskStatus(100, 'Completed', _files);
    var card = cards().single;
    expect(card.taskStatus, 'Choose');
    expect(card.text, contains('2 files'));
    final data = jsonDecode(card.taskOutput!.replaceFirst('__choices:', '')) as Map;
    final items = data['items'] as List;
    expect(items.map((i) => i['label']), ['Zain CV.pdf', 'zain cv old.pdf']);
    expect(items.first['sub'], contains('178 KB'));
    expect(items.first['sub'], contains(r'C:\Users\HP\Downloads'));

    await vm.selectChoice(100, Map<String, dynamic>.from(items[1] as Map));
    final send = server.bodies.last;
    expect(send['action'], 'file_send');
    expect(send['params'], {'path': r'C:\Users\HP\Documents\zain cv old.pdf'});
    expect(cards().first.taskStatus, 'Resolved');
    expect(cards().length, 2);
  });

  test('no match offers a whole-PC search, which starts a new search', () async {
    server.routes['POST /flows/interpret'] = (o) => {
          'flow': 'find_file', 'query': 'tax', 'folder': 'main', 'title': 't',
          'run': {'action': 'file_search', 'params': {'query': 'tax', 'folder': 'main'}},
        };
    await vm.sendToDesktop('find tax file');
    vm.updateTaskStatus(100, 'Completed', '');
    expect(cards().single.text, contains('No file matching'));
    final items = (jsonDecode(cards().single.taskOutput!.replaceFirst('__choices:', '')) as Map)['items'] as List;
    expect(items.single['kind'], 'search_all');
    await vm.selectChoice(100, Map<String, dynamic>.from(items.single as Map));
    expect(server.bodies.last['params'], {'query': 'tax', 'folder': 'all'});
    // the second search can end in "nothing" with no further offer
    vm.updateTaskStatus(101, 'Completed', '');
    expect(cards().last.taskStatus, 'Completed');
    expect(cards().last.taskOutput, '');
  });

  test('result arriving before the POST returns is still turned into choices', () async {
    server.routes['POST /flows/interpret'] = (o) => {
          'flow': 'find_file', 'query': 'cv', 'folder': 'main', 'title': 't',
          'run': {'action': 'file_search', 'params': {'query': 'cv', 'folder': 'main'}},
        };
    vm.updateTaskStatus(100, 'Completed', _files); // buffered: no card yet
    await vm.sendToDesktop('where is my cv');
    expect(cards().single.taskStatus, 'Choose');
  });

  test('several profiles are listed with their account; the choice opens that profile with the site', () async {
    server.routes['POST /flows/interpret'] = (o) => {
          'flow': 'browser_profile', 'browser': 'chrome', 'url': 'https://www.youtube.com', 'title': 'Looking up your Chrome profiles...',
          'run': {'action': 'browser_profiles', 'params': {'browser': 'chrome'}},
        };
    await vm.sendToDesktop('open youtube on chrome');
    vm.updateTaskStatus(100, 'Completed', 'Default|Person 1|zain@gmail.com\nProfile 1|Person 1|work@corp.com\n');
    expect(cards().single.taskStatus, 'Choose');
    expect(cards().single.text, 'Which Chrome profile should I use?');
    final items = (jsonDecode(cards().single.taskOutput!.replaceFirst('__choices:', '')) as Map)['items'] as List;
    expect(items.map((i) => i['sub']), ['zain@gmail.com', 'work@corp.com']); // same name, told apart by account

    await vm.selectChoice(100, Map<String, dynamic>.from(items[1] as Map));
    expect(server.bodies.last['action'], 'browser_open_profile');
    expect(server.bodies.last['params'], {'browser': 'chrome', 'profile': 'Profile 1', 'url': 'https://www.youtube.com'});
  });

  test('a single profile opens straight away, without asking', () async {
    server.routes['POST /flows/interpret'] = (o) => {
          'flow': 'browser_profile', 'browser': 'firefox', 'url': null, 'title': 't',
          'run': {'action': 'browser_profiles', 'params': {'browser': 'firefox'}},
        };
    await vm.sendToDesktop('open firefox');
    vm.updateTaskStatus(100, 'Completed', 'default-release|default-release|');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(server.bodies.last['action'], 'browser_open_profile');
    expect(server.bodies.last['params'], {'browser': 'firefox', 'profile': 'default-release'});
  });

  test('a PC with no profiles says so', () async {
    server.routes['POST /flows/interpret'] = (o) => {
          'flow': 'browser_profile', 'browser': 'edge', 'url': null, 'title': 't',
          'run': {'action': 'browser_profiles', 'params': {'browser': 'edge'}},
        };
    await vm.sendToDesktop('open edge');
    vm.updateTaskStatus(100, 'Completed', '');
    expect(cards().single.taskStatus, 'Failed');
    expect(cards().single.text, contains('No Edge profiles'));
  });

  test('ordinary requests still go to the planner', () async {
    server.routes['POST /flows/interpret'] = (o) => {'flow': null};
    server.routes['POST /commands/send'] = (o) => {'id': 7, 'status': 'pending'};
    await vm.sendToDesktop('open notepad');
    expect(server.calls, contains('POST /commands/send'));
    expect(server.calls, isNot(contains('POST /actions/run')));
    expect(cards().single.commandId, 7);
  });

  test('if the flow service is unavailable the planner is used', () async {
    server.routes['POST /commands/send'] = (o) => {'id': 8, 'status': 'pending'};
    await vm.sendToDesktop('find zain cv.pdf'); // /flows/interpret -> 404
    expect(cards().single.commandId, 8);
  });

  test('a failed search is shown as failed, not as a list', () async {
    server.routes['POST /flows/interpret'] = (o) => {
          'flow': 'find_file', 'query': 'x1', 'folder': 'main', 'title': 't',
          'run': {'action': 'file_search', 'params': {'query': 'x1', 'folder': 'main'}},
        };
    await vm.sendToDesktop('find x1 file');
    vm.updateTaskStatus(100, 'Failed', 'Access denied');
    expect(cards().single.taskStatus, 'Failed');
    expect(cards().single.taskOutput, 'Access denied');
  });
}
