import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/remote_view/remote_view_controller.dart';
import 'package:neurodesk/features/remote_view/remote_view_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

// a real 1x1 picture, so Image.memory can decode it (the app only needs bytes it can show)
final _jpeg = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

/// A fake server: a session that sends pictures, records the input and settings it receives, and can end the session.
class FakeRemote implements HttpClientAdapter {
  final calls = <String>[];
  final inputs = <Map<String, dynamic>>[];
  final settings = <Map<String, dynamic>>[];
  int startStatus = 200;
  Object startBody = {'ok': true, 'session_id': 'rv_t'};
  int seq = 0;
  bool sendFrames = true;
  int frameStatusAfterEnd = 200;
  bool ended = false;

  ResponseBody _json(Object o, [int code = 200]) => ResponseBody.fromString(jsonEncode(o), code, headers: {Headers.contentTypeHeader: ['application/json']});

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? s, Future<void>? c) async {
    final path = o.path.split('?').first;
    calls.add('${o.method} $path');
    if (path == '/screen/stream/start') return _json(startBody, startStatus);
    if (path == '/screen/stream/rv_t/frame') {
      if (ended) return ResponseBody.fromString('', frameStatusAfterEnd);
      if (!sendFrames) return ResponseBody.fromString('', 204);
      seq++;
      return ResponseBody.fromBytes(_jpeg, 200, headers: {'x-frame-seq': ['$seq'], 'x-frame-width': ['600'], 'x-frame-height': ['400'], Headers.contentTypeHeader: ['image/jpeg']});
    }
    if (path == '/screen/stream/rv_t/input') {
      inputs.add(Map<String, dynamic>.from(o.data as Map));
      return _json({'ok': true});
    }
    if (path == '/screen/stream/rv_t/settings') {
      settings.add(Map<String, dynamic>.from(o.data as Map));
      return _json({'ok': true});
    }
    if (path == '/screen/stream/stop') return _json({'ok': true});
    return _json({'detail': 'no route'}, 404);
  }

  @override
  void close({bool force = false}) {}
}

Future<void> until(bool Function() ok, {int ms = 3000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (!ok() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late FakeRemote server;

  setUp(() {
    SharedPreferences.setMockInitialValues({'access_token': 't'});
    server = FakeRemote();
    ApiClient().useAdapterForTesting(server);
  });

  RemoteViewController make({Duration noFrame = const Duration(seconds: 25)}) =>
      RemoteViewController(deviceId: 1, frameGap: const Duration(milliseconds: 10), noFrameLimit: noFrame);

  group('the controller', () {
    test('opens a session, receives pictures and works out the picture shape', () async {
      final c = make();
      await c.start();
      expect(c.sessionId, 'rv_t');
      await until(() => c.phase == RemoteViewPhase.live);
      expect(c.frame, isNotNull);
      expect(c.aspect, closeTo(1.5, 0.001));
      expect(c.frameSeq, greaterThan(0));
      await c.stop();
      c.dispose();
    });

    test('a tap is sent as a share of the picture, clamped to 0..1', () async {
      final c = make();
      await c.start();
      await c.tap(0.25, 0.5);
      await c.tap(2, -1);
      await c.longPress(0.1, 0.9);
      await c.doubleTap(0.5, 0.5);
      expect(server.inputs.map((e) => e['action']), ['tap', 'tap', 'long_press', 'double_tap']);
      expect(server.inputs[0], {'action': 'tap', 'x': 0.25, 'y': 0.5});
      expect(server.inputs[1], {'action': 'tap', 'x': 1.0, 'y': 0.0});
      await c.stop();
      c.dispose();
    });

    test('a drag becomes a scroll: finger up scrolls the page down, and a fast drag is not flooded', () async {
      final c = make();
      await c.start();
      await c.scroll(0.5, 0.5, -30);
      await c.scroll(0.5, 0.5, -30); // within 80 ms: dropped
      expect(server.inputs.length, 1);
      expect(server.inputs.first['delta'], -120); // negative = the wheel moves down
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await c.scroll(0.5, 0.5, 1000);
      expect(server.inputs.last['delta'], 1200); // held to the server's limit
      await c.stop();
      c.dispose();
    });

    test('text, keys and the address bar', () async {
      final c = make();
      await c.start();
      await c.typeText('hello');
      await c.key('enter');
      await c.goTo('  daraz.pk/chairs ');
      await c.goTo('   ');
      await c.back();
      await c.forward();
      await c.reload();
      await c.zoomIn();
      await c.zoomOut();
      expect(server.inputs.map((e) => e['action'] == 'key' ? e['key'] : e['text']),
          ['hello', 'enter', 'ctrl+l', 'daraz.pk/chairs', 'enter', 'alt+left', 'alt+right', 'f5', 'ctrl+=', 'ctrl+-']);
      await c.stop();
      c.dispose();
    });

    test('long text is sent in pieces the server accepts', () async {
      final c = make();
      await c.start();
      await c.typeText('a' * 950);
      expect(server.inputs.map((e) => (e['text'] as String).length), [400, 400, 150]);
      await c.stop();
      c.dispose();
    });

    test('quality and phone layout are told to the server', () async {
      final c = make();
      await c.start();
      await c.setQuality('low');
      await c.setPhoneView(true);
      expect(server.settings, [{'quality': 'low'}, {'mobile_view': true}]);
      expect(c.quality, 'low');
      expect(c.phoneView, isTrue);
      await c.stop();
      c.dispose();
    });

    test('Stop ends it on the server and nothing more is sent', () async {
      final c = make();
      await c.start();
      await until(() => c.phase == RemoteViewPhase.live);
      await c.stop();
      expect(c.phase, RemoteViewPhase.ended);
      expect(server.calls, contains('POST /screen/stream/stop'));
      final n = server.inputs.length;
      await c.tap(0.5, 0.5);
      expect(server.inputs.length, n);
      c.dispose();
    });

    test('when the PC ends the view the phone says so', () async {
      final c = make();
      await c.start();
      await until(() => c.phase == RemoteViewPhase.live);
      server.ended = true;
      server.frameStatusAfterEnd = 404;
      await until(() => c.phase == RemoteViewPhase.ended);
      expect(c.message, contains('ended on the PC'));
      c.dispose();
    });

    test('idle for 15 minutes is explained', () async {
      final c = make();
      await c.start();
      server.ended = true;
      server.frameStatusAfterEnd = 410;
      await until(() => c.phase == RemoteViewPhase.ended);
      expect(c.message, contains('15 minutes'));
      c.dispose();
    });

    test('a PC that never sends pictures is reported, and the session is closed', () async {
      server.sendFrames = false;
      final c = make(noFrame: const Duration(milliseconds: 150));
      await c.start();
      await until(() => c.phase == RemoteViewPhase.error);
      expect(c.phase, RemoteViewPhase.error);
      expect(c.message, contains('not sending pictures'));
      await until(() => server.calls.contains('POST /screen/stream/stop'));
      expect(server.calls, contains('POST /screen/stream/stop'));
      c.dispose();
    });

    test('the server\'s reason for refusing is shown (PC offline, already open)', () async {
      server.startStatus = 409;
      server.startBody = {'detail': {'code': 'pc_offline', 'message': 'The PC is not connected. Start NeuroDesk on it first.'}};
      final c = make();
      await c.start();
      expect(c.phase, RemoteViewPhase.error);
      expect(c.message, 'The PC is not connected. Start NeuroDesk on it first.');
      expect(c.sessionId, isNull);
      c.dispose();
    });

    test('leaving the screen ends the view', () async {
      final c = make();
      await c.start();
      c.dispose();
      await until(() => server.calls.contains('POST /screen/stream/stop'));
      expect(server.calls, contains('POST /screen/stream/stop'));
    });
  });

  group('the screen', () {
    // the session is started in real time (outside the test clock), so its picture loop really runs
    Future<RemoteViewController> open(WidgetTester tester, {bool waitForFrame = true}) async {
      final c = make();
      await tester.runAsync(() async {
        await c.start();
        if (waitForFrame) await until(() => c.phase == RemoteViewPhase.live);
      });
      await tester.pumpWidget(MaterialApp(home: RemoteViewScreen(deviceId: 1, controller: c)));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      return c;
    }

    // leaves nothing running: ends the view, removes the screen, and lets its last requests finish
    Future<void> close(WidgetTester tester, RemoteViewController c) async {
      await tester.runAsync(() => c.stop());
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    }

    testWidgets('shows the picture and a big Stop button, and a tap lands where it was made', (tester) async {
      final c = await open(tester);
      expect(find.byKey(const ValueKey('rv_surface')), findsOneWidget);
      expect(find.byKey(const ValueKey('rv_stop')), findsOneWidget);
      final rect = tester.getRect(find.byKey(const ValueKey('rv_surface')));
      await tester.runAsync(() async {
        await tester.tapAt(Offset(rect.left + rect.width * 0.25, rect.top + rect.height * 0.75));
        await until(() => server.inputs.any((e) => e['action'] == 'tap'), ms: 3000);
      });
      final tap = server.inputs.firstWhere((e) => e['action'] == 'tap');
      expect(tap['x'], closeTo(0.25, 0.03));
      expect(tap['y'], closeTo(0.75, 0.03));
      await close(tester, c);
    });

    testWidgets('a drag on the picture scrolls, a long press right-clicks', (tester) async {
      final c = await open(tester);
      final center = tester.getCenter(find.byKey(const ValueKey('rv_surface')));
      await tester.runAsync(() async {
        await tester.dragFrom(center, const Offset(0, -80));
        await until(() => server.inputs.any((e) => e['action'] == 'scroll'), ms: 3000);
      });
      expect(server.inputs.any((e) => e['action'] == 'scroll' && (e['delta'] as int) < 0), isTrue);
      // a long press needs the test clock to run for half a second while the finger is down
      final finger = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 700));
      await finger.up();
      await tester.runAsync(() => until(() => server.inputs.any((e) => e['action'] == 'long_press'), ms: 3000));
      expect(server.inputs.any((e) => e['action'] == 'long_press'), isTrue);
      await close(tester, c);
    });

    testWidgets('the toolbar sends back, reload and zoom as browser keys', (tester) async {
      final c = await open(tester);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('rv_back')));
        await tester.tap(find.byKey(const ValueKey('rv_reload')));
        await tester.tap(find.byTooltip('Zoom in'));
        await until(() => server.inputs.where((e) => e['action'] == 'key').length >= 3, ms: 3000);
      });
      expect(server.inputs.where((e) => e['action'] == 'key').map((e) => e['key']), containsAll(['alt+left', 'f5', 'ctrl+=']));
      await close(tester, c);
    });

    testWidgets('the keyboard sheet types into the page', (tester) async {
      final c = await open(tester);
      await tester.tap(find.byKey(const ValueKey('rv_keyboard')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('rv_text')), 'chairs under 5000');
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('rv_send')));
        await until(() => server.inputs.any((e) => e['action'] == 'text'), ms: 3000);
      });
      await tester.pump();
      expect(server.inputs.any((e) => e['action'] == 'text' && e['text'] == 'chairs under 5000'), isTrue);
      await close(tester, c);
    });

    testWidgets('the phone layout toggle reaches the server, and the quality menu changes the choice', (tester) async {
      final c = await open(tester);
      // taps that send something run in real time (outside the test clock), like the pictures do
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('rv_phoneview')));
        await until(() => server.settings.any((s) => s['mobile_view'] == true), ms: 3000);
      });
      expect(server.settings.any((s) => s['mobile_view'] == true), isTrue);
      expect(c.phoneView, isTrue);
      await tester.tap(find.byKey(const ValueKey('rv_quality')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Low (saves data)'));
      await tester.pumpAndSettle(); // the menu closes, then it reports the choice
      expect(c.quality, 'low');
      await close(tester, c);
    });

    testWidgets('Stop sharing ends the view and leaves the screen', (tester) async {
      final c = await open(tester);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('rv_stop')));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();
      expect(server.calls, contains('POST /screen/stream/stop'));
      await close(tester, c);
    });

    testWidgets('a refusal is shown with a way out', (tester) async {
      server.startStatus = 409;
      server.startBody = {'detail': {'code': 'busy', 'message': 'A remote view of this PC is already open. End it first.'}};
      final c = await open(tester, waitForFrame: false);
      expect(find.text('A remote view of this PC is already open. End it first.'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
      expect(find.byKey(const ValueKey('rv_stop')), findsNothing);
      await close(tester, c);
    });
  });
}
