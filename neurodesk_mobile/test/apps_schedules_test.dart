import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/features/tools/views/apps_screen.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A stand-in server: answers by method + path and remembers every request it was sent.
class FakeServer implements HttpClientAdapter {
  final List<String> calls = [];
  final List<Map<String, dynamic>> bodies = [];
  final Map<String, Object? Function(RequestOptions)> routes = {};

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final key = '${o.method} ${o.path}';
    calls.add(key);
    if (o.data is Map) bodies.add(Map<String, dynamic>.from(o.data as Map));
    final handler = routes[key];
    if (handler == null) {
      return ResponseBody.fromString(jsonEncode({'detail': 'no route $key'}), 404, headers: {Headers.contentTypeHeader: ['application/json']});
    }
    final result = handler(o);
    final status = result is (int, Object?) ? result.$1 : 200;
    final body = result is (int, Object?) ? result.$2 : result;
    return ResponseBody.fromString(jsonEncode(body), status, headers: {Headers.contentTypeHeader: ['application/json']});
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> schedule(int id, String name, {String kind = 'daily', bool enabled = true, String? status}) => {
      'id': id, 'name': name, 'command': name, 'action_id': null, 'params': {}, 'device_id': 1, 'kind': kind,
      'time': '09:00', 'date': kind == 'once' ? '2030-01-02' : null, 'days': kind == 'weekly' ? [0, 2, 4] : [],
      'enabled': enabled, 'tz_offset_minutes': 300,
      'next_run_at': enabled ? DateTime.now().toUtc().add(const Duration(hours: 5)).toIso8601String() : null,
      'last_run_at': null, 'last_status': status,
    };

void main() {
  late FakeServer server;

  setUp(() {
    SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't'});
    server = FakeServer();
    ApiClient().useAdapterForTesting(server);
  });

  // ----------------------------------------------------------------- pure helpers
  test('schedule summaries read naturally', () {
    expect(scheduleSummary({'kind': 'daily', 'time': '09:00'}), 'Every day at 09:00');
    expect(scheduleSummary({'kind': 'weekly', 'time': '10:00', 'days': [0, 1, 2, 3, 4]}), 'Weekdays at 10:00');
    expect(scheduleSummary({'kind': 'weekly', 'time': '10:00', 'days': [4, 0]}), 'Mon, Fri at 10:00');
    expect(scheduleSummary({'kind': 'weekly', 'time': '10:00', 'days': [0, 1, 2, 3, 4, 5, 6]}), 'Every day at 10:00');
    expect(scheduleSummary({'kind': 'once', 'time': '15:00', 'date': '2030-01-02'}), 'Once on Wed 2 Jan at 15:00');
  });

  test('next run is shown relative to today in the phone\'s time zone', () {
    final now = DateTime(2026, 10, 7, 12, 0);
    String iso(DateTime local) => local.toUtc().toIso8601String();
    expect(formatNextRun(iso(DateTime(2026, 10, 7, 18, 30)), now: now), 'Today 18:30');
    expect(formatNextRun(iso(DateTime(2026, 10, 8, 9, 0)), now: now), 'Tomorrow 09:00');
    expect(formatNextRun(iso(DateTime(2026, 10, 12, 9, 0)), now: now), 'Mon 12 Oct, 09:00');
    expect(formatNextRun(null), 'Not scheduled');
  });

  test('PowerShell error noise is trimmed to the message', () {
    expect(cleanOutput('Could not find an app named Foo\nAt line:1 char:380\n+ ... stack'), 'Could not find an app named Foo');
    expect(cleanOutput('Opened Calculator'), 'Opened Calculator');
  });

  // ----------------------------------------------------------------- Schedules screen
  testWidgets('schedules: list, toggle, and create sends the right request', (t) async {
    t.view.physicalSize = const Size(412, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var items = [schedule(1, 'Lock the PC', status: 'Sent to your PC'), schedule(2, 'Standup', kind: 'weekly', enabled: false, status: 'Missed: the server was asleep at the scheduled time')];
    server.routes['GET /schedules/'] = (_) => items;
    server.routes['PATCH /schedules/2'] = (o) {
      items = [items[0], {...items[1], 'enabled': true}];
      return items[1];
    };
    server.routes['GET /actions/catalog'] = (_) => {
          'groups': [
            {'id': 'system', 'actions': [
              {'id': 'sys_lock', 'label': 'Lock PC', 'params': []},
              {'id': 'web_search', 'label': 'Search the web', 'params': [{'name': 'query'}]},
            ]},
          ]
        };
    server.routes['POST /schedules/'] = (o) => schedule(3, 'Lock PC');

    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: SchedulesScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('Lock the PC'), findsOneWidget);
    expect(find.text('Every day at 09:00'), findsOneWidget);
    expect(find.text('Mon, Wed, Fri at 09:00'), findsOneWidget);
    expect(find.textContaining('Missed'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);

    // turn the second one on
    await t.tap(find.byType(Switch).last);
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(server.calls, contains('PATCH /schedules/2'));
    expect(server.bodies.firstWhere((b) => b.containsKey('enabled'))['enabled'], true);

    // create: pick the "Lock PC" shortcut, daily
    await t.tap(find.text('New schedule'));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('Lock PC'), findsOneWidget);
    expect(find.text('Search the web'), findsNothing, reason: 'actions that need typed input are not offered as one-tap shortcuts');
    await t.tap(find.text('Lock PC'));
    await t.pump();
    await t.ensureVisible(find.text('Create schedule'));
    await t.tap(find.text('Create schedule'));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    final posted = server.bodies.last;
    expect(posted['action_id'], 'sys_lock');
    expect(posted['command'], '');
    expect(posted['kind'], 'daily');
    expect(posted['time'], '09:00');
    expect(posted['device_id'], 1);
    expect(posted['tz_offset_minutes'], DateTime.now().timeZoneOffset.inMinutes);
    expect(find.text('Schedule created'), findsOneWidget);
  });

  testWidgets('schedules: creating with nothing to run is stopped before any request', (t) async {
    t.view.physicalSize = const Size(412, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    server.routes['GET /schedules/'] = (_) => [];
    server.routes['GET /actions/catalog'] = (_) => {'groups': []};
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: SchedulesScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('No schedules yet'), findsOneWidget);
    await t.tap(find.text('New schedule'));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    await t.ensureVisible(find.text('Create schedule'));
    await t.tap(find.text('Create schedule'));
    await t.pump();
    expect(find.textContaining('Pick something to run'), findsOneWidget);
    expect(server.calls.where((c) => c.startsWith('POST')), isEmpty);
  });

  // ----------------------------------------------------------------- Apps screen
  Map<String, dynamic> pcApp(String id, String name, {String? version, String? publisher, String category = 'Other', bool launchable = true}) => {
        'app_id': id, 'name': name, 'version': version, 'publisher': publisher, 'category': category, 'launchable': launchable,
        'type': 'desktop', 'scope': 'machine', 'source': 'start_menu+registry', 'capabilities': {}, 'limitations': <String>[], 'duplicate_name': false,
      };
  final apps = [
    pcApp('a' * 16, 'Visual Studio Code', version: '1.95', publisher: 'Microsoft', category: 'Development'),
    pcApp('b' * 16, 'Notepad', category: 'Productivity'),
    pcApp('c' * 16, 'Zoom', version: '6.0', category: 'Communication'),
  ];
  final now = DateTime.now().toUtc().toIso8601String();
  Map<String, dynamic> listOf(List<Map<String, dynamic>> a, {bool online = true, String status = 'ready', String? error}) =>
      {'device_online': online, 'status': status, 'refreshed_at': now, 'stale': false, 'error': error, 'applications': a};

  void wide(WidgetTester t) {
    t.view.physicalSize = const Size(412, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  testWidgets('apps: the real list from the PC is searchable and filterable', (t) async {
    wide(t);
    server.routes['GET /devices/1/applications'] = (_) => listOf(apps);
    server.routes['GET /devices/1/applications/running'] = (_) => {'observed_at': null, 'running': []};
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: AppsScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('Visual Studio Code'), findsOneWidget);
    expect(find.text('1.95 · Microsoft'), findsOneWidget);
    expect(find.text('Development'), findsWidgets); // category pill (and its filter chip)
    expect(find.textContaining('3 apps · updated'), findsOneWidget);
    expect(server.calls.where((c) => c.contains('discover')), isEmpty, reason: 'a fresh list is not discovered again');
    await t.enterText(find.byType(TextField), 'micro');
    await t.pump();
    expect(find.text('Notepad'), findsNothing);
    expect(find.text('Visual Studio Code'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'zzz');
    await t.pump();
    expect(find.text('No apps match "zzz".'), findsOneWidget);
    await t.enterText(find.byType(TextField), '');
    await t.pump();
    await t.dragUntilVisible(find.widgetWithText(ChoiceChip, 'Communication'), find.byType(ListView).first, const Offset(-80, 0));
    await t.ensureVisible(find.widgetWithText(ChoiceChip, 'Communication'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ChoiceChip, 'Communication'));
    await t.pump();
    expect(find.text('Zoom'), findsOneWidget);
    expect(find.text('Notepad'), findsNothing);
  });

  testWidgets('apps: a PC never scanned is asked to find its apps, and the list appears', (t) async {
    wide(t);
    var discovered = false;
    server.routes['GET /devices/1/applications'] = (_) => discovered ? listOf(apps) : listOf([], status: 'never');
    server.routes['GET /devices/1/applications/running'] = (_) => {'observed_at': null, 'running': []};
    server.routes['POST /devices/1/applications/discover'] = (_) => {'command_id': 9, 'status': 'pending'};
    server.routes['GET /commands/9/result'] = (_) {
      discovered = true;
      return {'status': 'completed', 'output': jsonEncode({'ok': true, 'count': 3})};
    };
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: AppsScreen())));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('Finding the apps installed on your PC'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(server.calls, contains('POST /devices/1/applications/discover'));
    expect(find.text('Zoom'), findsOneWidget);
  });

  testWidgets('apps: offline PC shows the saved list and says so; never-loaded offline says what to do', (t) async {
    wide(t);
    server.routes['GET /devices/1/applications'] = (_) => listOf(apps, online: false);
    server.routes['GET /devices/1/applications/running'] = (_) => {'observed_at': null, 'running': []};
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: AppsScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.textContaining('Your PC is offline — showing the list from'), findsOneWidget);
    expect(find.text('Notepad'), findsOneWidget);

    server.routes['GET /devices/1/applications'] = (_) => listOf([], online: false, status: 'never');
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: AppsScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.textContaining('Your PC is offline, and its app list has not been loaded before'), findsOneWidget);
    expect(find.textContaining('has not sent its app list'), findsNothing);
  });

  testWidgets('apps: a failed refresh keeps the list and shows the real error', (t) async {
    wide(t);
    server.routes['GET /devices/1/applications'] = (_) => listOf(apps, status: 'failed', error: 'Get-StartApps timed out');
    server.routes['GET /devices/1/applications/running'] = (_) => {'observed_at': null, 'running': []};
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: AppsScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.textContaining('Refresh failed: Get-StartApps timed out'), findsOneWidget);
    expect(find.text('Zoom'), findsOneWidget);
  });

  testWidgets('apps: unpaired phone is told to pair', (t) async {
    SharedPreferences.setMockInitialValues({'access_token': 't'});
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: AppsScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.textContaining('No PC is paired yet'), findsOneWidget);
  });

  testWidgets('apps: details open the app on the PC and report the checked result', (t) async {
    wide(t);
    server.routes['GET /devices/1/applications'] = (_) => listOf(apps);
    server.routes['GET /devices/1/applications/running'] = (_) => {'observed_at': null, 'running': []};
    server.routes['GET /devices/1/applications/${'b' * 16}'] = (_) => {...apps[1], 'running': [], 'running_observed_at': null};
    server.routes['POST /devices/1/applications/${'b' * 16}/launch'] = (_) => {'command_id': 11, 'status': 'pending'};
    server.routes['GET /commands/11/result'] = (_) => {'status': 'completed', 'output': jsonEncode({'ok': true, 'verified': true, 'app': {'name': 'Notepad'}})};
    server.routes['POST /devices/1/applications/running'] = (_) => {'command_id': 12, 'status': 'pending'};
    server.routes['GET /commands/12/result'] = (_) => {'status': 'completed', 'output': jsonEncode({'ok': true, 'running': []})};
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: AppsScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    await t.tap(find.text('Notepad'));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('Productivity'), findsOneWidget);
    await t.tap(find.text('Open'));
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('Opened Notepad (checked on the PC).'), findsOneWidget);
    expect(server.bodies.firstWhere((b) => b.containsKey('new_instance')), {'new_instance': false});
    await t.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('apps: running windows are listed separately and minimize targets the exact window', (t) async {
    wide(t);
    server.routes['GET /devices/1/applications'] = (_) => listOf(apps);
    server.routes['GET /devices/1/applications/running'] = (_) => {'observed_at': null, 'running': []};
    final running = [
      {'name': 'Visual Studio Code', 'app_id': 'a' * 16, 'active': true, 'window_count': 2, 'windows': [
        {'hwnd': 101, 'pid': 40, 'title': 'main.dart - mobile', 'state': 'normal', 'active': true},
        {'hwnd': 102, 'pid': 40, 'title': 'chat.py - backend', 'state': 'maximized', 'active': false}]},
    ];
    server.routes['POST /devices/1/applications/running'] = (_) => {'command_id': 20, 'status': 'pending'};
    server.routes['GET /commands/20/result'] = (_) => {'status': 'completed', 'output': jsonEncode({'ok': true, 'running': running, 'observed_at': now})};
    server.routes['POST /devices/1/applications/windows/action'] = (_) => {'command_id': 21, 'status': 'pending'};
    server.routes['GET /commands/21/result'] = (_) => {'status': 'completed', 'output': jsonEncode({'ok': true, 'verified': true, 'window': {'state': 'minimized'}})};
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: AppsScreen())));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    await t.tap(find.text('Running now'));
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle(const Duration(milliseconds: 300));
    expect(find.text('main.dart - mobile'), findsOneWidget);
    expect(find.text('chat.py - backend'), findsOneWidget);
    expect(find.byTooltip('Restore'), findsOneWidget); // the maximized one offers Restore
    await t.tap(find.byTooltip('Minimize').first);
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 200));
    expect(server.bodies.firstWhere((b) => b['action'] == 'minimize'), {'hwnd': 101, 'pid': 40, 'action': 'minimize', 'title': 'main.dart - mobile'});
    expect(find.text('Done (checked on the PC).'), findsOneWidget);
    await t.pumpAndSettle(const Duration(seconds: 6));
  });
}
