import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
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

  test('running apps are parsed from the PC output, junk windows hidden', () {
    final apps = parseRunningApps('chrome|Gmail - Inbox | Google Chrome|4821\nApplicationFrameHost|Calculator|2292\nexplorer|Program Manager|1100\nbad line\nnotepad||77');
    expect(apps.map((a) => a.title), ['Gmail - Inbox | Google Chrome', 'Calculator']); // a title may contain "|"
    expect(apps.first.pid, '4821');
    expect(apps.first.process, 'chrome');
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

    await t.pumpWidget(const MaterialApp(home: SchedulesScreen()));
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
    await t.pumpWidget(const MaterialApp(home: SchedulesScreen()));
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
  testWidgets('apps: installed list is searchable and Open runs the app on the PC', (t) async {
    t.view.physicalSize = const Size(412, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    server.routes['GET /devices/1/inventory'] = (_) => {'installed_applications': ['Zoom', 'Google Chrome', 'Calculator', 'Google Chrome']};
    server.routes['POST /actions/run'] = (_) => {'command_id': 5, 'status': 'pending', 'label': 'Open Google Chrome'};
    server.routes['GET /commands/5/result'] = (_) => {'command_id': 5, 'status': 'completed', 'output': 'Opened Google Chrome'};

    await t.pumpWidget(const MaterialApp(home: AppsScreen()));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('Google Chrome'), findsOneWidget, reason: 'duplicates are listed once');
    expect(find.text('Search 3 apps'), findsOneWidget);

    await t.enterText(find.byType(TextField), 'goo');
    await t.pump();
    expect(find.text('Zoom'), findsNothing);
    expect(find.text('Google Chrome'), findsOneWidget);

    await t.tap(find.text('Open'));
    await t.pump(const Duration(seconds: 2)); // the screen polls once a second for the PC's answer
    await t.pump(const Duration(milliseconds: 100));
    expect(server.calls, containsAllInOrder(['POST /actions/run', 'GET /commands/5/result']));
    expect(server.bodies.firstWhere((b) => b['action'] == 'app_open')['params'], {'name': 'Google Chrome'});
    expect(find.text('Opened Google Chrome on your PC'), findsOneWidget);
    await t.pumpAndSettle(const Duration(seconds: 6)); // let the snackbar finish
  });

  testWidgets('apps: a PC that has not sent its app list gets a helpful message', (t) async {
    server.routes['GET /devices/1/inventory'] = (_) => (404, {'detail': 'No inventory recorded for this device yet'});
    await t.pumpWidget(const MaterialApp(home: AppsScreen()));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.textContaining('has not sent its app list yet'), findsOneWidget);
  });

  testWidgets('apps: running list asks for approval inline, then closes the chosen window by id', (t) async {
    t.view.physicalSize = const Size(412, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    server.routes['GET /devices/1/inventory'] = (_) => {'installed_applications': ['Zoom']};
    var asked = 0;
    server.routes['POST /actions/run'] = (o) {
      final action = (o.data as Map)['action'];
      if (action == 'apps_running') return {'command_id': 7, 'status': asked == 0 ? 'awaiting_permission' : 'pending', 'label': 'List running apps'};
      return {'command_id': 8, 'status': 'pending', 'label': 'Close app'};
    };
    server.routes['GET /permissions/requests/pending'] = (_) => [{'id': 21, 'command_id': 7, 'category': 'system', 'risk_level': 'safe'}];
    server.routes['POST /permissions/requests/21/respond'] = (_) {
      asked++;
      return {'status': 'allowed_once'};
    };
    server.routes['GET /commands/7/result'] = (_) => {'status': 'completed', 'output': 'chrome|Gmail|4821\nApplicationFrameHost|Calculator|2292'};
    server.routes['GET /commands/8/result'] = (_) => {'status': 'completed', 'output': 'Closed ApplicationFrameHost'};

    await t.pumpWidget(const MaterialApp(home: AppsScreen()));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    await t.tap(find.text('Running now'));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Allow this task?'), findsOneWidget);
    await t.tap(find.text('Allow once'));
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 200));
    expect(server.bodies.any((b) => b['decision'] == 'allow_once'), isTrue);
    expect(find.text('Gmail'), findsOneWidget);
    expect(find.text('Calculator'), findsOneWidget);

    // close Calculator: confirm, then the PC is told the exact process id
    await t.tap(find.byTooltip('Close').last);
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('Close this app?'), findsOneWidget);
    await t.tap(find.text('Close app'));
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 200));
    expect(server.bodies.firstWhere((b) => b['action'] == 'app_close')['params'], {'pid': '2292'});
    await t.pumpAndSettle(const Duration(seconds: 6));
  });
}
