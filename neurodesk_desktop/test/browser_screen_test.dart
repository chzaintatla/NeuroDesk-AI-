import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk_desktop/features/browser/browser_screen.dart';

/// The Browser Automation screen against a pretend agent: every control sends its own operation, and closing a tab
/// never sends close_window.
void main() {
  late List<Map<String, dynamic>> sent;
  String windowState = 'normal';

  Map<String, dynamic> answer(Map<String, dynamic> req) {
    switch (req['op']) {
      case 'discover':
        return {'ok': true, 'browsers': [
          {'key': 'chrome', 'name': 'Google Chrome', 'running': true, 'can_automate': true, 'profiles': [
            {'id': 'Profile 1', 'name': 'Work', 'email': 'me@company.com', 'connected': true, 'install_id': 'i-work'},
            {'id': 'Default', 'name': 'Personal', 'email': null, 'connected': false, 'install_id': null},
          ]},
        ]};
      case 'state':
        return {'ok': true, 'tab_id': 12, 'window_id': 1, 'url': 'https://www.youtube.com/', 'title': 'YouTube'};
      case 'get_window_state':
        return {'ok': true, 'window_id': 1, 'state': windowState, 'tab_count': 3};
      case 'window':
        final action = req['args']['action'];
        windowState = {'minimize': 'minimized', 'maximize': 'maximized', 'restore': 'normal', 'fullscreen': 'fullscreen', 'exit_fullscreen': 'maximized'}[action]!;
        return {'ok': true, 'verified': true, 'window_id': 1, 'state': windowState, 'previous_state': 'maximized', 'tab_count': 3};
      case 'close_tab':
        return {'ok': true, 'verified': true, 'closed': [{'tab_id': 12}], 'tabs': [], 'replacement_tab_id': null};
      case 'close_window':
        return {'ok': true, 'verified': true, 'closed_window_id': 1, 'closed_tab_count': 3};
      default:
        return {'ok': true};
    }
  }

  Future<void> pump(WidgetTester tester) async {
    final client = MockClient((r) async {
      final req = (jsonDecode(r.body) as Map).cast<String, dynamic>();
      sent.add(req);
      return http.Response(jsonEncode(answer(req)), 200);
    });
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await tester.pumpWidget(ProviderScope(
      overrides: [browserAgentProvider.overrideWithValue(BrowserAgent(null, client: client))],
      child: const MaterialApp(home: BrowserScreen()),
    ));
    await tester.pumpAndSettle();
  }

  setUp(() {
    sent = [];
    windowState = 'normal';
    SharedPreferences.setMockInitialValues({});
  });

  List<String> ops() => sent.map((r) => r['op'] as String).toList();

  testWidgets('profiles are listed with what the browser reports, and a connected one is used', (tester) async {
    await pump(tester);
    expect(find.text('Work'), findsOneWidget);
    expect(find.textContaining('No account shown by the browser'), findsOneWidget);
    await tester.tap(find.text('Use'));
    await tester.pumpAndSettle();
    expect(ops(), containsAllInOrder(['discover', 'state', 'get_window_state']));
    expect(sent.firstWhere((r) => r['op'] == 'state')['install_id'], 'i-work');
    expect(find.textContaining('Connected: Chrome · Work (me@company.com)'), findsOneWidget);
  });

  testWidgets('close tab, window controls and close window are separate actions', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Use'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('close_tab')));
    await tester.pumpAndSettle();
    expect(sent.where((r) => r['op'] == 'close_tab').single['args'], {'tab_id': 12});
    expect(ops(), isNot(contains('close_window')));

    await tester.tap(find.byKey(const Key('maximize')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('restore')), findsOneWidget); // maximized: the button turns into Restore
    await tester.tap(find.byKey(const Key('fullscreen')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('exit_fullscreen')), findsOneWidget);
    await tester.tap(find.byKey(const Key('exit_fullscreen')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('minimize')));
    await tester.pumpAndSettle();
    final actions = sent.where((r) => r['op'] == 'window').map((r) => r['args']['action']).toList();
    expect(actions, ['maximize', 'fullscreen', 'exit_fullscreen', 'minimize']);
    expect(sent.where((r) => r['op'] == 'window').toList()[2]['args']['previous_state'], 'maximized'); // back to how it was

    await tester.tap(find.byKey(const Key('close_window')));
    await tester.pumpAndSettle();
    expect(find.textContaining('closes the whole window with its 3 tab(s)'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(ops(), isNot(contains('close_window')));
    await tester.tap(find.byKey(const Key('close_window')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close window').last);
    await tester.pumpAndSettle();
    expect(sent.where((r) => r['op'] == 'close_window').single['args'], {'window_id': 1});
  });
}
