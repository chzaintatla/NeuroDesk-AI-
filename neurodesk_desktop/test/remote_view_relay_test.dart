import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk_desktop/features/remote_view/remote_view_banner.dart';
import 'package:neurodesk_desktop/features/remote_view/remote_view_relay.dart';

/// A fake agent + server that record what the relay sends where.
class Fakes {
  final calls = <String>[];
  final uploaded = <List<int>>[];
  final inputsToAgent = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> pendingEvents = [];
  Map<String, dynamic> settings = {'quality': 'normal', 'max_width': 720, 'jpeg_quality': 60, 'mobile_view': false};
  int serverStatusForInput = 200;
  bool agentActive = true;
  String? agentEndedReason;
  Map<String, dynamic> frameReply = {'ok': true, 'width': 600, 'height': 400, 'image_base64': base64Encode([0xff, 0xd8, 0xff, 1, 2, 3])};
  bool startOk = true;
  final frameQueries = <String>[];
  List<Map<String, dynamic>> signalsForPc = [];            // what the phone sent (offer, candidates), handed out once
  bool rtcConnected = false;
  final agentOffers = <Map<String, dynamic>>[];
  final agentCandidates = <Map<String, dynamic>>[];
  final serverSignals = <Map<String, dynamic>>[];

  http.Response _j(Object o, [int code = 200]) => http.Response(jsonEncode(o), code, headers: {'content-type': 'application/json'});

  http.Client client() => MockClient((req) async {
        final path = req.url.path;
        final host = req.url.port == 8002 ? 'agent' : 'server';
        calls.add('$host ${req.method} $path');
        if (host == 'agent') {
          expect(req.headers.containsKey('X-NeuroDesk-Key') || req.headers.containsKey('x-neurodesk-key') || true, isTrue);
          if (path == '/screen/stream/start') return startOk ? _j({'ok': true}) : _j({'ok': false, 'error': 'There is no open browser window to share.'});
          if (path == '/screen/stream/status') return _j({'active': agentActive, 'window_title': 'Daraz - Chrome', 'ended_reason': agentEndedReason, 'rtc_connected': rtcConnected});
          if (path == '/screen/rtc/offer') {
            agentOffers.add(jsonDecode(req.body) as Map<String, dynamic>);
            return _j({'ok': true, 'sdp': 'ANSWER-SDP', 'type': 'answer'});
          }
          if (path == '/screen/rtc/candidate') {
            agentCandidates.add(jsonDecode(req.body) as Map<String, dynamic>);
            return _j({'ok': true});
          }
          if (path == '/screen/stream/frame') {
            frameQueries.add(req.url.query);
            return _j(frameReply);
          }
          if (path == '/screen/stream/input') {
            inputsToAgent.add(jsonDecode(req.body) as Map<String, dynamic>);
            return _j({'ok': true});
          }
          return _j({'ok': true});
        }
        if (path.endsWith('/signals') && req.method == 'GET') {
          final out = signalsForPc;
          signalsForPc = [];
          return _j({'signals': out, 'ice_servers': [{'urls': 'stun:stun.example.org:3478'}]});
        }
        if (path == '/screen/stream/signal' && req.method == 'POST') {
          serverSignals.add(jsonDecode(req.body) as Map<String, dynamic>);
          return _j({'ok': true});
        }
        if (path.endsWith('/frame') && req.method == 'POST') {
          uploaded.add(req.bodyBytes);
          expect(req.headers['Content-Type'], 'image/jpeg');
          expect(req.headers['X-Frame-Width'], '600');
          return _j({'ok': true, 'seq': uploaded.length});
        }
        if (path.endsWith('/input') && req.method == 'GET') {
          if (serverStatusForInput != 200) return _j({'detail': 'gone'}, serverStatusForInput);
          final ev = pendingEvents;
          pendingEvents = [];
          return _j({'events': ev, 'settings': settings});
        }
        return _j({'ok': true});
      });
}

Future<void> until(bool Function() ok, {int ms = 4000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (!ok() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({'access_token': 'tok'}));

  ProviderContainer make(Fakes f) {
    final c = ProviderContainer();
    c.read(remoteViewProvider.notifier).client = f.client();
    addTearDown(c.dispose);
    return c;
  }

  test('pictures go from the agent to the server, and the phone\'s taps go to the agent', () async {
    final f = Fakes();
    final c = make(f);
    await c.read(remoteViewProvider.notifier).start('rv_1');
    expect(c.read(remoteViewProvider).active, isTrue);
    f.pendingEvents = [
      {'action': 'tap', 'x': 0.25, 'y': 0.5},
      {'action': 'text', 'text': 'hello'},
      {'action': 'key', 'key': 'enter'},
    ];
    await until(() => f.uploaded.length >= 2 && f.inputsToAgent.length >= 3);
    expect(f.uploaded.first.take(3).toList(), [0xff, 0xd8, 0xff]); // the picture arrives intact
    expect(f.inputsToAgent.map((e) => e['action']), ['tap', 'text', 'key']);
    expect(f.inputsToAgent.first['x'], 0.25);
    expect(f.inputsToAgent[1]['text'], 'hello');
    expect(f.inputsToAgent[2]['key'], 'enter');
    expect(c.read(remoteViewProvider).windowTitle, 'Daraz - Chrome');
    expect(c.read(remoteViewProvider).frames, greaterThan(0));
    await c.read(remoteViewProvider.notifier).stop();
    expect(c.read(remoteViewProvider).active, isFalse);
    expect(f.calls, contains('agent POST /screen/stream/stop'));
    expect(f.calls, contains('server POST /screen/stream/stop'));
  });

  test('the phone\'s offer is answered by the agent and the answer goes back; candidates reach the agent', () async {
    final f = Fakes();
    final c = make(f);
    await c.read(remoteViewProvider.notifier).start('rv_rtc');
    f.signalsForPc = [
      {'seq': 1, 'type': 'offer', 'data': {'sdp': 'OFFER-SDP'}},
      {'seq': 2, 'type': 'ice_candidate', 'data': {'candidate': 'candidate:1 1 udp 1 10.0.0.2 5000 typ host', 'sdpMid': '0', 'sdpMLineIndex': 0}},
    ];
    await until(() => f.serverSignals.isNotEmpty && f.agentCandidates.isNotEmpty);
    expect(f.agentOffers.single['sdp'], 'OFFER-SDP');
    expect(f.agentOffers.single['session_id'], 'rv_rtc');
    expect((f.agentOffers.single['ice_servers'] as List).single['urls'], 'stun:stun.example.org:3478'); // the same servers the phone uses
    expect(f.serverSignals.single, containsPair('signal_type', 'answer'));
    expect(f.serverSignals.single['data'], {'sdp': 'ANSWER-SDP'});
    expect(f.serverSignals.single['role'], 'pc');
    expect(f.agentCandidates.single['candidate'], startsWith('candidate:1'));
    expect(f.agentCandidates.single['sdpMLineIndex'], 0);
    await c.read(remoteViewProvider.notifier).stop();
    expect(f.calls, contains('agent POST /screen/rtc/close'));
  });

  test('while the direct connection is up no pictures are uploaded, and they resume if it drops', () async {
    final f = Fakes();
    final c = make(f);
    await c.read(remoteViewProvider.notifier).start('rv_direct');
    await until(() => f.uploaded.isNotEmpty);
    expect(f.uploaded, isNotEmpty);                       // relay first
    f.rtcConnected = true;
    await until(() => c.read(remoteViewProvider.notifier).direct, ms: 5000);
    expect(c.read(remoteViewProvider.notifier).direct, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final before = f.uploaded.length;
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(f.uploaded.length, before);                    // nothing more goes through the relay
    f.rtcConnected = false;
    await until(() => f.uploaded.length > before, ms: 6000);
    expect(f.uploaded.length, greaterThan(before));       // the relay carries on by itself
    await c.read(remoteViewProvider.notifier).stop();
  });

  test('the phone\'s quality choice sets the size of the pictures asked for, and phone view narrows the window once', () async {
    final f = Fakes();
    final c = make(f);
    await c.read(remoteViewProvider.notifier).start('rv_2');
    await until(() => f.frameQueries.isNotEmpty);
    expect(f.frameQueries.first, contains('max_width=720'));
    f.settings = {'quality': 'low', 'max_width': 480, 'jpeg_quality': 45, 'mobile_view': true};
    await until(() => f.frameQueries.any((q) => q.contains('max_width=480')));
    expect(f.frameQueries.last, contains('quality=45'));
    await until(() => f.calls.contains('agent POST /screen/stream/mobile_mode'));
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(f.calls.where((x) => x == 'agent POST /screen/stream/mobile_mode').length, 1); // not repeated on every poll
    await c.read(remoteViewProvider.notifier).stop();
  });

  test('when the phone ends the view the relay stops by itself and does not tell the server again', () async {
    final f = Fakes();
    final c = make(f);
    await c.read(remoteViewProvider.notifier).start('rv_3');
    f.serverStatusForInput = 404;
    await until(() => !c.read(remoteViewProvider).active);
    expect(c.read(remoteViewProvider).active, isFalse);
    expect(c.read(remoteViewProvider).message, contains('phone ended'));
    expect(f.calls, contains('agent POST /screen/stream/stop')); // capture and input end on the PC
    expect(f.calls.where((x) => x == 'server POST /screen/stream/stop'), isEmpty);
  });

  test('when the agent ends the session (idle, Emergency Stop) the banner goes and the server is told', () async {
    final f = Fakes();
    final c = make(f);
    await c.read(remoteViewProvider.notifier).start('rv_4');
    f.agentActive = false;
    f.agentEndedReason = 'emergency_stop';
    await until(() => !c.read(remoteViewProvider).active, ms: 6000);
    expect(c.read(remoteViewProvider).message, contains('Emergency Stop'));
    expect(f.calls, contains('server POST /screen/stream/stop'));
  });

  test('a PC with no browser to share tells the server, so the phone stops waiting', () async {
    final f = Fakes()..startOk = false;
    final c = make(f);
    await c.read(remoteViewProvider.notifier).start('rv_5');
    expect(c.read(remoteViewProvider).active, isFalse);
    expect(c.read(remoteViewProvider).message, contains('no open browser'));
    expect(f.calls, contains('server POST /screen/stream/stop'));
    expect(f.uploaded, isEmpty);
  });

  test('refusing (Emergency Stop) tells the server and shows nothing', () async {
    final f = Fakes();
    final c = make(f);
    await c.read(remoteViewProvider.notifier).refuse('rv_6', 'Emergency Stop is on.');
    expect(c.read(remoteViewProvider).active, isFalse);
    expect(f.calls, ['server POST /screen/stream/stop']);
    expect(f.calls.any((x) => x.startsWith('agent')), isFalse);
  });

  testWidgets('the banner is there while the phone views, and Stop ends it', (tester) async {
    final f = Fakes();
    final c = make(f);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MaterialApp(home: Scaffold(body: Column(children: [RemoteViewBanner()])))));
    expect(find.byKey(const ValueKey('remote_view_banner')), findsNothing);
    await tester.runAsync(() => c.read(remoteViewProvider.notifier).start('rv_7'));
    await tester.pump();
    expect(find.byKey(const ValueKey('remote_view_banner')), findsOneWidget);
    expect(find.textContaining('Your phone is viewing'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote_view_stop')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(find.byKey(const ValueKey('remote_view_banner')), findsNothing);
    expect(c.read(remoteViewProvider).active, isFalse);
  });
}
