import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:neurodesk_desktop/features/terminal/terminal_screen.dart';

/// The Terminal screen against a pretend agent: sessions stay separate, commands go to the selected session, risky
/// commands are confirmed, security-weakening ones are refused, Stop cancels only that session.
void main() {
  late List<Map<String, dynamic>> sent;
  var n = 0;

  Map<String, dynamic> answer(Map<String, dynamic> req) {
    final a = (req['args'] as Map).cast<String, dynamic>();
    switch (req['op']) {
      case 'discover':
        return {'ok': true, 'terminals': [
          {'type': 'powershell', 'name': 'Windows PowerShell', 'installed': true, 'version': '5.1'},
          {'type': 'pwsh', 'name': 'PowerShell 7', 'installed': false},
          {'type': 'cmd', 'name': 'Command Prompt', 'installed': true, 'version': '10.0'},
        ]};
      case 'list':
        return {'ok': true, 'sessions': []};
      case 'create':
        n++;
        return {'ok': true, 'session_id': 's$n', 'type': a['type'], 'name': a['type'], 'cwd': a['type'] == 'cmd' ? 'F:\\Fyp' : 'C:\\Users\\me'};
      case 'execute':
        if (a['command'] == 'ping -n 50 127.0.0.1') {
          return {'ok': true, 'state': 'running', 'stdout': 'Pinging', 'stderr': '', 'exit_code': null, 'cwd': 'C:\\Users\\me'};
        }
        return {'ok': true, 'state': 'completed', 'stdout': 'out of ${a['session_id']}', 'stderr': '', 'exit_code': 0, 'duration_s': 0.2, 'cwd': 'C:\\Users\\me'};
      case 'cancel':
        return {'ok': true, 'confirmed': true, 'stopped': [{'pid': 9, 'name': 'PING.EXE'}]};
      case 'output':
        return {'ok': true, 'state': 'cancelled', 'stdout': 'Pinging', 'stderr': '', 'exit_code': null};
      case 'close':
        return {'ok': true, 'closed': a['session_id'], 'confirmed': true};
      default:
        return {'ok': true};
    }
  }

  Future<Map<String, dynamic>?> risk(String c) async {
    if (c.contains('Set-MpPreference')) return {'level': 'blocked', 'reasons': ['would weaken the PC\'s security'], 'confirm': false};
    if (c.startsWith('Stop-Service')) return {'level': 'high', 'reasons': ['changes a Windows service'], 'confirm': true};
    return {'level': 'low', 'reasons': ['reads information only'], 'confirm': false};
  }

  Future<void> pump(WidgetTester t) async {
    sent = [];
    n = 0;
    final client = MockClient((r) async {
      final req = (jsonDecode(r.body) as Map).cast<String, dynamic>();
      sent.add(req);
      return http.Response(jsonEncode(answer(req)), 200);
    });
    await t.binding.setSurfaceSize(const Size(1300, 900));
    await t.pumpWidget(ProviderScope(
      overrides: [terminalAgentProvider.overrideWithValue(TerminalAgent(null, client: client, risk: risk))],
      child: const MaterialApp(home: TerminalScreen()),
    ));
    await t.pumpAndSettle();
  }

  Future<void> newSession(WidgetTester t, String name) async {
    await t.tap(find.byKey(const Key('new_session')));
    await t.pumpAndSettle();
    await t.tap(find.textContaining(name).last);
    await t.pumpAndSettle();
  }

  Future<void> type(WidgetTester t, String cmd) async {
    await t.enterText(find.byKey(const Key('command_input')), cmd);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
  }

  List<Map<String, dynamic>> executes() => sent.where((r) => r['op'] == 'execute').toList();

  testWidgets('two sessions, commands go to the selected one', (t) async {
    await pump(t);
    expect(find.text('PowerShell 7 is not installed.'), findsOneWidget);
    await newSession(t, 'Windows PowerShell');
    await newSession(t, 'Command Prompt');
    await type(t, 'dir');
    expect(executes().last['args']['session_id'], 's2');
    expect(find.text('out of s2'), findsOneWidget);
    await t.tap(find.byKey(const Key('tab_s1')));
    await t.pumpAndSettle();
    await type(t, 'Get-Location');
    expect(executes().last['args']['session_id'], 's1');
    expect(find.text('out of s2'), findsNothing); // the other session's output is not shown here
  });

  testWidgets('risky commands are confirmed and blocked ones refused', (t) async {
    await pump(t);
    await newSession(t, 'Windows PowerShell');
    await type(t, 'Set-MpPreference -DisableRealtimeMonitoring \$true');
    expect(find.textContaining('NeuroDesk will not run that'), findsOneWidget);
    expect(executes(), isEmpty);
    await type(t, 'Stop-Service Spooler');
    expect(find.text('HIGH risk command'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(executes(), isEmpty);
    await type(t, 'Stop-Service Spooler');
    await t.tap(find.text('Run it'));
    await t.pumpAndSettle();
    expect(executes().single['args']['command'], 'Stop-Service Spooler');
  });

  testWidgets('Stop cancels the running command in that session', (t) async {
    await pump(t);
    await newSession(t, 'Windows PowerShell');
    await type(t, 'ping -n 50 127.0.0.1');
    expect(find.byKey(const Key('stop')), findsOneWidget);
    await t.tap(find.byKey(const Key('stop')));
    await t.pumpAndSettle();
    expect(sent.where((r) => r['op'] == 'cancel').single['args'], {'session_id': 's1'});
    expect(find.textContaining('cancelled'), findsOneWidget);
    expect(find.byKey(const Key('run')), findsOneWidget);
  });
}
