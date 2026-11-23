import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/tools/services/schedule_permissions.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Server implements HttpClientAdapter {
  _Server(this.status, this.body);
  final int status;
  final Object body;
  Map<String, dynamic>? sent;

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    if (o.data is Map) sent = Map<String, dynamic>.from(o.data as Map);
    return ResponseBody.fromString(jsonEncode(body), status, headers: {Headers.contentTypeHeader: ['application/json']});
  }

  @override
  void close({bool force = false}) {}
}

const _restart = {
  'needs': [
    {'category': 'system', 'label': 'System (lock, restart, shut down)', 'risk': 'critical', 'actions': ['Restart the PC']}
  ],
  'blocked': [],
  'note': null,
};

Future<(List<String>?, _Server)> run(WidgetTester tester, Object body, {int status = 200, String tap = ''}) async {
  AppTheme.useGoogleFonts = false;
  SharedPreferences.setMockInitialValues({'access_token': 't'});
  final server = _Server(status, body);
  ApiClient().useAdapterForTesting(server);
  List<String>? result = const ['unset'];
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme,
    home: Scaffold(body: Builder(builder: (ctx) => TextButton(onPressed: () async => result = await approveScheduleNeeds(ctx, deviceId: 1, actionId: 'sys_restart'), child: const Text('go')))),
  ));
  await tester.tap(find.text('go'));
  await tester.pumpAndSettle();
  if (tap.isNotEmpty) {
    await tester.tap(find.byKey(ValueKey(tap)));
    await tester.pumpAndSettle();
  }
  return (result, server);
}

void main() {
  testWidgets('what the task needs is shown once, and Allow returns those categories', (tester) async {
    final (result, server) = await run(tester, _restart, tap: 'schedule_allow');
    expect(server.sent, containsPair('action_id', 'sys_restart'));
    expect(result, ['system']);
  });

  testWidgets('the sheet names the category, the risk and the action', (tester) async {
    await run(tester, _restart);
    expect(find.text('This schedule needs your permission'), findsOneWidget);
    expect(find.text('System (lock, restart, shut down)'), findsOneWidget);
    expect(find.text('Critical'), findsOneWidget);
    expect(find.text('• Restart the PC'), findsOneWidget);
  });

  testWidgets('Cancel saves nothing (null)', (tester) async {
    final (result, _) = await run(tester, _restart, tap: 'schedule_cancel');
    expect(result, isNull);
  });

  testWidgets('nothing to ask means no sheet and an empty list', (tester) async {
    final (result, _) = await run(tester, {'needs': [], 'blocked': [], 'note': null});
    expect(result, isEmpty);
    expect(find.text('This schedule needs your permission'), findsNothing);
  });

  testWidgets('a category set to Never allow is explained, and saving anyway approves nothing', (tester) async {
    final blocked = {
      'needs': [],
      'blocked': [
        {'category': 'files', 'label': 'Files and folders', 'actions': ['Delete old.txt']}
      ],
      'note': null,
    };
    final (result, _) = await run(tester, blocked, tap: 'schedule_allow');
    expect(result, isEmpty);
  });

  testWidgets('when the server cannot be asked the schedule is saved as before (it will ask when it runs)', (tester) async {
    final (result, _) = await run(tester, {'detail': 'down'}, status: 500);
    expect(result, isEmpty);
  });
}
