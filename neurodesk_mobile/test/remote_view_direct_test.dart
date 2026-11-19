import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/remote_view/remote_view_controller.dart';
import 'package:neurodesk/features/remote_view/rtc_link.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _jpeg = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

/// The server's side of one remote view: pictures, input, and the WebRTC mailboxes (the PC's answer is handed to the phone).
class FakeServer implements HttpClientAdapter {
  final calls = <String>[];
  final inputs = <Map<String, dynamic>>[];
  final signalsFromPhone = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> signalsForPhone = [];
  int frames = 0;
  int signalStatus = 200;

  ResponseBody _json(Object o, [int code = 200]) => ResponseBody.fromString(jsonEncode(o), code, headers: {Headers.contentTypeHeader: ['application/json']});

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? s, Future<void>? c) async {
    final path = o.path.split('?').first;
    calls.add('${o.method} $path');
    if (path == '/screen/stream/start') {
      return _json({'ok': true, 'session_id': 'rv_d', 'ice_servers': [{'urls': 'stun:stun.example.org:3478'}]});
    }
    if (path == '/screen/stream/rv_d/frame') {
      frames++;
      return ResponseBody.fromBytes(_jpeg, 200, headers: {'x-frame-seq': ['$frames'], 'x-frame-width': ['600'], 'x-frame-height': ['400'], Headers.contentTypeHeader: ['image/jpeg']});
    }
    if (path == '/screen/stream/rv_d/input') {
      inputs.add(Map<String, dynamic>.from(o.data as Map));
      return _json({'ok': true});
    }
    if (path == '/screen/stream/signal') {
      signalsFromPhone.add(Map<String, dynamic>.from(o.data as Map));
      return _json({'ok': true});
    }
    if (path == '/screen/stream/rv_d/signals') {
      if (signalStatus != 200) return _json({'detail': 'gone'}, signalStatus);
      final out = signalsForPhone;
      signalsForPhone = [];
      return _json({'signals': out});
    }
    if (path == '/screen/stream/stop') return _json({'ok': true});
    return _json({'detail': 'no route'}, 404);
  }

  @override
  void close({bool force = false}) {}
}

/// A stand-in for the native WebRTC connection.
class FakeLink implements RtcLink {
  List<Map<String, dynamic>>? servers;
  String? answer;
  final added = <Map<String, dynamic>>[];
  final sent = <String>[];
  bool open = false;
  bool closed = false;
  final _cands = StreamController<Map<String, dynamic>>.broadcast();
  final _conn = StreamController<bool>.broadcast();
  @override
  final ValueNotifier<double?> aspect = ValueNotifier<double?>(null);

  void candidate(Map<String, dynamic> c) => _cands.add(c);
  void connect(bool up) {
    open = up;
    _conn.add(up);
  }

  @override
  Future<String> createOffer(List<Map<String, dynamic>> iceServers) async {
    servers = iceServers;
    return 'OFFER-SDP';
  }

  @override
  Future<void> setAnswer(String sdp) async => answer = sdp;
  @override
  Future<void> addCandidate(Map<String, dynamic> c) async => added.add(c);
  @override
  Stream<Map<String, dynamic>> get localCandidates => _cands.stream;
  @override
  Stream<bool> get connected => _conn.stream;
  @override
  bool get channelOpen => open;
  @override
  void sendInput(String json) => sent.add(json);
  @override
  Widget buildVideo() => const SizedBox(key: ValueKey('video'));
  @override
  Future<void> close() async => closed = true;
}

Future<void> until(bool Function() ok, {int ms = 3000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (!ok() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late FakeServer server;
  late FakeLink link;

  setUp(() {
    SharedPreferences.setMockInitialValues({'access_token': 't'});
    server = FakeServer();
    link = FakeLink();
    ApiClient().useAdapterForTesting(server);
  });

  RemoteViewController make({Duration directTimeout = const Duration(seconds: 3), RtcLink Function()? factory}) => RemoteViewController(
        deviceId: 1,
        frameGap: const Duration(milliseconds: 10),
        signalGap: const Duration(milliseconds: 20),
        directTimeout: directTimeout,
        rtcFactory: factory ?? () => link,
      );

  test('the phone offers, takes the PC\'s answer from the server, and goes direct when the path is up', () async {
    final c = make();
    await c.start();
    await until(() => server.signalsFromPhone.any((s) => s['signal_type'] == 'offer'));
    expect(link.servers!.single['urls'], 'stun:stun.example.org:3478');          // the servers the server handed out
    final offer = server.signalsFromPhone.firstWhere((s) => s['signal_type'] == 'offer');
    expect(offer['data'], {'sdp': 'OFFER-SDP'});
    expect(offer['role'], 'phone');
    expect(offer['session_id'], 'rv_d');

    link.candidate({'candidate': 'candidate:1 1 udp 1 10.0.0.5 5000 typ host', 'sdpMid': '0', 'sdpMLineIndex': 0});
    await until(() => server.signalsFromPhone.any((s) => s['signal_type'] == 'ice_candidate'));
    expect(server.signalsFromPhone.last['data']['sdpMLineIndex'], 0);

    server.signalsForPhone = [{'seq': 1, 'type': 'answer', 'data': {'sdp': 'ANSWER-SDP'}}];
    await until(() => link.answer != null);
    expect(link.answer, 'ANSWER-SDP');
    expect(c.direct, isFalse);                                                    // not yet: the path is not up

    link.connect(true);
    await until(() => c.direct);
    expect(c.direct, isTrue);
    expect(c.phase, RemoteViewPhase.live);

    final framesBefore = server.frames;                                           // the relay's pictures pause while direct
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.frames - framesBefore, lessThanOrEqualTo(1));

    await c.tap(0.25, 0.5);                                                       // input goes through the channel, not the server
    await c.key('enter');
    expect(link.sent.map((j) => (jsonDecode(j) as Map)['action']), ['tap', 'key']);
    expect(jsonDecode(link.sent.first)['x'], 0.25);
    expect(server.inputs, isEmpty);

    await c.stop();
    expect(link.closed, isTrue);
    expect(c.direct, isFalse);
    c.dispose();
  });

  test('when the direct path does not come up in time the relay carries on and the link is dropped', () async {
    final c = make(directTimeout: const Duration(milliseconds: 150));
    await c.start();
    await until(() => link.closed, ms: 2000);
    expect(link.closed, isTrue);
    expect(c.direct, isFalse);
    await until(() => c.phase == RemoteViewPhase.live);
    expect(c.frame, isNotNull);                                                   // the relay shows the pictures
    await c.tap(0.5, 0.5);
    expect(server.inputs.single['action'], 'tap');                                // and input goes by the server
    c.dispose();
  });

  test('when the direct path drops, the relay and server input take over again', () async {
    final c = make();
    await c.start();
    await until(() => server.signalsFromPhone.isNotEmpty);
    link.connect(true);
    await until(() => c.direct);
    await c.tap(0.1, 0.1);
    expect(server.inputs, isEmpty);
    link.connect(false);
    await until(() => !c.direct);
    expect(c.direct, isFalse);
    final before = server.frames;
    await until(() => server.frames > before + 1);                                // pictures flow through the relay again
    expect(server.frames, greaterThan(before + 1));
    await c.tap(0.2, 0.2);
    expect(server.inputs.single['x'], 0.2);
    c.dispose();
  });

  test('a phone without the WebRTC plugin (or a failing one) just uses the relay', () async {
    final c = make(factory: () => throw StateError('no plugin'));
    await c.start();
    await until(() => c.phase == RemoteViewPhase.live);
    expect(c.phase, RemoteViewPhase.live);
    expect(c.direct, isFalse);
    expect(server.signalsFromPhone, isEmpty);
    c.dispose();
  });

  test('when the server ends the view while it is direct, the phone notices', () async {
    final c = make();
    await c.start();
    await until(() => server.signalsFromPhone.isNotEmpty);
    link.connect(true);
    await until(() => c.direct);
    server.signalStatus = 410;
    await until(() => c.phase == RemoteViewPhase.ended, ms: 8000);
    expect(c.phase, RemoteViewPhase.ended);
    expect(c.message, contains('15 minutes'));
    c.dispose();
  });
}
