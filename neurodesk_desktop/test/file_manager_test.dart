// File Management screen against a fake server/agent: real drives list, navigation, breadcrumbs, the actions that
// fit what is selected, and the delete confirmation.
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk_desktop/features/files/file_manager_screen.dart';

void main() {
  late List<Map<String, dynamic>> ops;
  var nextId = 1;
  final results = <int, Map<String, dynamic>>{};

  Map<String, dynamic> answer(String op, Map args) {
    switch (op) {
      case 'list_drives':
        return {'ok': true, 'drives': [
          {'letter': 'C:', 'path': 'C:\\', 'label': 'Windows', 'available': true, 'total': 500e9, 'free': 100e9, 'type': 'fixed'},
          {'letter': 'D:', 'path': 'D:\\', 'label': 'Data', 'available': true, 'total': 1000e9, 'free': 600e9, 'type': 'fixed'},
        ], 'places': []};
      case 'list_directory':
        if (args['path'] == 'D:\\') {
          return {'ok': true, 'path': 'D:\\', 'parent': null, 'truncated': false, 'items': [
            {'name': 'Projects', 'path': 'D:\\Projects', 'kind': 'folder', 'modified': '2026-10-10T10:00:00'},
            {'name': 'Resume.pdf', 'path': 'D:\\Resume.pdf', 'kind': 'file', 'ext': '.pdf', 'size': 2048, 'modified': '2026-10-09T10:00:00'},
          ]};
        }
        return {'ok': true, 'path': args['path'], 'parent': 'D:\\', 'truncated': false, 'items': []};
      default:
        return {'ok': true};
    }
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({'device_id': 1, 'access_token': 't'});
    ops = [];
  });

  Future<void> settle(WidgetTester tester, MockClient? _) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
  }

  testWidgets('shows the real drives, opens one, and offers actions that fit the selection', (tester) async {
    late MockClient client;
    client = MockClient((req) async {
      if (req.url.path == '/files/op') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        ops.add(body);
        final id = nextId++;
        results[id] = answer(body['op'] as String, body['args'] as Map);
        return http.Response(jsonEncode({'command_id': id, 'status': 'pending', 'conversation_id': null}), 200);
      }
      final m = RegExp(r'^/commands/(\d+)/result$').firstMatch(req.url.path);
      if (m != null) return http.Response(jsonEncode({'status': 'completed', 'output': jsonEncode(results[int.parse(m.group(1)!)])}), 200);
      return http.Response('{}', 404);
    });
    await http.runWithClient(() async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const ProviderScope(child: MaterialApp(home: FileManagerScreen())));
      await settle(tester, client);
      expect(find.text('Data (D:)'), findsWidgets);
      expect(find.textContaining('free of'), findsWidgets);

      await tester.tap(find.text('Data (D:)').last);
      await settle(tester, client);
      expect(ops.last['op'], 'list_directory');
      expect(ops.last['args']['path'], 'D:\\');
      expect(find.text('Resume.pdf'), findsOneWidget);
      expect(find.text('This PC'), findsWidgets); // breadcrumb back to the drives

      await tester.tap(find.text('Resume.pdf'));
      await tester.pump();
      expect(find.text('Send in chat'), findsOneWidget);
      expect(find.text('Send as ZIP'), findsNothing);

      await tester.tap(find.text('Resume.pdf'));
      await tester.tap(find.text('Projects'));
      await settle(tester, client);
      // tapping a folder's name opens it; select it with its checkbox instead
      expect(ops.last['args']['path'], 'D:\\Projects');
      await tester.tap(find.byTooltip('Back'));
      await settle(tester, client);
      await tester.tap(find.byType(Checkbox).at(1));
      await tester.pump(const Duration(milliseconds: 400)); // a row waits for a possible double-click
      expect(find.text('Send as ZIP'), findsOneWidget);
      expect(find.text('Send in chat'), findsNothing);

      final before = ops.length;
      await tester.tap(find.text('Delete'));
      await tester.pump();
      expect(find.text('Delete this item?'), findsOneWidget);
      expect(find.textContaining('Recycle Bin'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(ops.length, before); // nothing deleted without confirming
    }, () => client);
  });

  testWidgets('a PC that does not answer shows an error with Try again', (tester) async {
    final client = MockClient((req) async => http.Response(jsonEncode({'detail': 'Device not found'}), 404));
    await http.runWithClient(() async {
      await tester.pumpWidget(const ProviderScope(child: MaterialApp(home: FileManagerScreen())));
      await settle(tester, client);
      expect(find.text('Device not found'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    }, () => client);
  });
}
