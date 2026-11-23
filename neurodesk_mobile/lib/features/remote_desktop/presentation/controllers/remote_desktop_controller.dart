import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/features/remote_desktop/data/remote_repository.dart';
import 'package:neurodesk/features/remote_desktop/data/remote_webrtc_service.dart';
import 'package:neurodesk/features/remote_desktop/data/remote_websocket.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_device.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_event.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';

/// One Remote Desktop session on the phone: connects, waits for the PC's Yes, keeps the video up (a new offer when the path drops)
/// and sends what the user does. Pointer and keys take the data channel, with the server as fallback; control (pause, stop, modes)
/// goes through the server so it is recorded, with the channel as fallback.
class RemoteDesktopController extends Notifier<RemoteSession> {
  RemoteDesktopController(this.deviceId);

  final int deviceId;

  static const _pingEvery = Duration(seconds: 2);
  static const _answerTimeout = Duration(seconds: 25);
  static const _dropGrace = Duration(seconds: 4);

  late RemoteRepository _repository;

  /// Where the pointer is on the streamed monitor (0..1), kept out of the state so following it does not rebuild the screen.
  final cursor = ValueNotifier<Offset?>(null);

  /// The low-bandwidth view: while the live video is not up (a slow or blocked network) small, light pictures of the PC are asked for one
  /// after another and shown instead. Kept out of the state, like the cursor. The video takes over by itself as soon as it connects.
  final snapshot = ValueNotifier<Uint8List?>(null);
  static const _snapshotAfter = Duration(seconds: 5);
  DateTime? _noVideoSince;
  bool _snapshotting = false;

  final _notices = StreamController<String>.broadcast();

  /// Short messages to show once (a refused action, an error).
  Stream<String> get notices => _notices.stream;

  RemoteTicket? _ticket;
  RemoteSocket? _socket;
  RemoteRtc? _rtc;
  final _socketSubs = <StreamSubscription<dynamic>>[];
  final _rtcSubs = <StreamSubscription<dynamic>>[];
  final _requests = <String, Completer<Map<String, dynamic>>>{};
  final _pendingCandidates = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _ice = const [];
  List<AgentTask> _serverTasks = const [], _pcTasks = const [];
  Timer? _ping, _rtcTimer;
  String? _offerId, _lastNotice;
  DateTime _lastNoticeAt = DateTime(0);
  bool _offerSent = false, _alive = true, _background = false;
  int _rtcFailures = 0, _nextId = 0, _run = 0, _lastPong = 0;
  int? _conversation;

  @override
  RemoteSession build() {
    _alive = true;
    _repository = ref.read(remoteRepositoryProvider);
    ref.onDispose(_dispose);
    Future.microtask(connect);
    return const RemoteSession();
  }

  Future<void> connect() async {
    if (!_alive) return;
    final run = ++_run;
    await _teardown(tellServer: true);
    if (!_alive || run != _run) return;
    state = RemoteSession(pointer: state.pointer, device: state.device);
    try {
      final ticket = await _repository.connect(deviceId);
      if (!_alive || run != _run) {
        await _repository.disconnect(ticket.sessionId);
        return;
      }
      _ticket = ticket;
      _ice = ticket.iceServers;
      state = state.copyWith(device: ticket.device, code: ticket.code);
      final socket = ref.read(remoteSocketFactoryProvider)();
      _socket = socket;
      _socketSubs
        ..add(socket.events.listen(_onEvent))
        ..add(socket.online.listen(_onOnline))
        ..add(socket.closed.listen((why) => _finish(why)));
      _ping = Timer.periodic(_pingEvery, (_) => _tick());
      await socket.open(ticket.wsPath, ticket.token);
    } on RemoteFailure catch (e) {
      if (_alive && run == _run) state = state.copyWith(phase: RemotePhase.error, message: e.message);
    } catch (e) {
      debugPrint('[RemoteDesktop] connect failed: $e');
      if (_alive && run == _run) state = state.copyWith(phase: RemotePhase.error, message: 'Could not start Remote Desktop.');
    }
  }

  /// The Reconnect button: the same session while it lives (the PC does not ask again), else a new one.
  Future<void> reconnect() async {
    if (state.over || _socket == null) return connect();
    state = state.copyWith(phase: RemotePhase.reconnecting);
    _rtcFailures = 0;
    await _closeRtc();
    await _socket?.reconnect();
  }

  Future<void> disconnect() async {
    if (!_alive) return;
    _run++;
    state = state.copyWith(phase: RemotePhase.ended, message: 'Disconnected.', video: false);
    await _teardown(tellServer: true);
  }

  void onAppPaused() {
    if (_background) return;
    _background = true;
    _send(const RemoteEvent(RemoteEvent.connectionStatus, {'foreground': false})); // lets go of held keys on the PC
  }

  void onAppResumed() {
    if (!_background) return;
    _background = false;
    if (state.over) return;
    if (_socket?.isOnline != true) {
      unawaited(_socket?.reconnect());
    } else {
      _send(const RemoteEvent(RemoteEvent.connectionStatus, {'foreground': true}));
      if (!state.video) unawaited(_negotiate());
    }
  }

  // ---------------------------------------------------------------- sending

  bool _send(RemoteEvent event) {
    final rtc = _rtc, socket = _socket;
    if (event.isInput) return (rtc?.send(event) ?? false) || (socket?.send(event) ?? false);
    return (socket?.send(event) ?? false) || (rtc?.send(event) ?? false);
  }

  /// A mouse or keyboard event.
  void input(RemoteEvent event) {
    if (!state.controllable) return;
    final letsGo = event.type == RemoteEvent.keyUp || event.type == RemoteEvent.mouseUp;
    if (state.aiHasControl && !letsGo) {
      if (event.type != RemoteEvent.mouseMove) notify('The AI has control. Pause it or switch to Manual to take over.');
      return;
    }
    _send(event);
  }

  Future<Map<String, dynamic>> request(String type, [Map<String, dynamic> data = const {}, Duration timeout = const Duration(seconds: 30)]) async {
    final id = 'r${++_nextId}';
    final done = Completer<Map<String, dynamic>>();
    _requests[id] = done;
    if (!_send(RemoteEvent(type, data, id))) {
      _requests.remove(id);
      throw const RemoteFailure('Not connected to the PC right now.');
    }
    try {
      return await done.future.timeout(timeout);
    } on TimeoutException {
      throw const RemoteFailure('The PC did not answer.');
    } finally {
      _requests.remove(id);
    }
  }

  /// A request whose failure is just shown. True when it worked.
  Future<bool> act(String type, [Map<String, dynamic> data = const {}]) async {
    try {
      final result = await request(type, data);
      final message = result['message'];
      if (message is String && message.isNotEmpty) notify(message);
      return true;
    } on RemoteFailure catch (e) {
      notify(e.message);
      return false;
    }
  }

  Future<List<RemoteWindow>> windows() async => [
        for (final w in ((await request(RemoteEvent.windowList))['windows'] as List? ?? const [])) RemoteWindow.fromJson((w as Map).cast<String, dynamic>()),
      ];

  Future<List<RemoteApp>> apps() async => [
        for (final a in ((await request(RemoteEvent.appList, const {}, const Duration(seconds: 60)))['apps'] as List? ?? const []))
          RemoteApp.fromJson((a as Map).cast<String, dynamic>()),
      ];

  void setPointer(PointerMode mode) {
    if (state.dragLock) setDragLock(false);
    state = state.copyWith(pointer: mode);
  }

  /// Holds the left button down until switched off, for drags longer than one swipe.
  void setDragLock(bool on) {
    if (on == state.dragLock || (on && (!state.controllable || state.aiHasControl))) return;
    state = state.copyWith(dragLock: on);
    input(on ? RemoteEvent.down() : RemoteEvent.up());
  }

  Future<void> setMode(ControlMode mode) async {
    if (state.dragLock) setDragLock(false);
    await act(RemoteEvent.controlModeChange, {'mode': mode.name});
  }

  Future<void> pauseAi() => act(RemoteEvent.agentPause);
  Future<void> resumeAi() => act(RemoteEvent.agentResume);

  Future<void> stopAi() async {
    if (await act(RemoteEvent.agentStop)) await refreshTasks();
  }

  Future<void> setQuality(String quality) async {
    if (await act(RemoteEvent.qualityChange, {'quality': quality}) && _alive) state = state.copyWith(quality: quality);
  }

  Future<void> selectMonitor(int index) async {
    if (state.dragLock) setDragLock(false);
    cursor.value = null;
    await act(RemoteEvent.monitorSelect, {'index': index});
  }

  void confirm(PendingConfirmation c, bool approve) {
    state = state.copyWith(confirmations: [for (final x in state.confirmations) if (x.id != c.id) x]);
    unawaited(act(RemoteEvent.confirmAction, {'confirmation_id': c.id, 'approve': approve}));
  }

  Future<void> screenshot() async {
    try {
      final result = await request(RemoteEvent.screenshotRequest);
      await _repository.saveScreenshot(base64Decode(result['image_base64'] as String));
      notify('Saved to your gallery, in the NeuroDesk album.');
    } on RemoteFailure catch (e) {
      notify(e.message);
    } catch (e) {
      debugPrint('[RemoteDesktop] screenshot failed: $e');
      notify('Could not save the screenshot.');
    }
  }

  // ---------------------------------------------------------------- the AI

  Future<bool> runTask(String text) async {
    final task = text.trim();
    if (task.isEmpty || !state.controllable) return false;
    try {
      // giving it work is giving it control back
      if (state.paused) await request(RemoteEvent.agentResume);
      final id = _conversation ??= await _repository.newConversation();
      await _repository.sendTask(id, deviceId, task);
      await refreshTasks();
      return true;
    } on RemoteFailure catch (e) {
      notify(e.message);
      return false;
    }
  }

  Future<List<String>> replies() async {
    final id = _conversation;
    if (id == null) return const [];
    try {
      return await _repository.replies(id);
    } on RemoteFailure {
      return const [];
    }
  }

  Future<void> refreshTasks() async {
    try {
      _serverTasks = await _repository.tasks(deviceId);
      if (_alive) state = state.copyWith(tasks: _mergedTasks());
    } catch (e) {
      debugPrint('[RemoteDesktop] tasks: $e');
    }
  }

  List<AgentTask> _mergedTasks() {
    final pc = {for (final t in _pcTasks) t.id: t};
    return [for (final t in _serverTasks) t.live(pc.remove(t.id)), ...pc.values];
  }

  // ---------------------------------------------------------------- receiving

  void _onOnline(bool up) {
    if (!_alive || state.over) return;
    if (up) {
      if (state.phase == RemotePhase.connecting) state = state.copyWith(phase: RemotePhase.awaitingApproval);
    } else if (state.phase == RemotePhase.active) {
      state = state.copyWith(phase: RemotePhase.reconnecting);
    }
  }

  void _onEvent(RemoteEvent e) {
    if (!_alive) return;
    final d = e.data;
    switch (e.type) {
      case 'ready':
        final ice = d['ice_servers'];
        if (ice is List) _ice = [for (final s in ice) (s as Map).cast<String, dynamic>()];
      case RemoteEvent.connectionStatus:
        _onStatus(d);
      case 'answer':
        if (d['offer_id'] == null || d['offer_id'] == _offerId) unawaited(_setAnswer('${d['sdp']}'));
      case 'candidate':
        unawaited(_rtc?.addCandidate(d));
      case 'webrtc_error':
        debugPrint('[RemoteDesktop] video refused: ${d['error']}');
        _retryVideo(const Duration(seconds: 2));
      case 'cursor':
        final x = d['x'], y = d['y'];
        if (x is num && y is num) cursor.value = Offset(x.toDouble(), y.toDouble());
      case 'pong':
        final t = d['t'];
        if (d['via'] == null && t is num && t.toInt() > _lastPong) {
          _lastPong = t.toInt();
          final ms = DateTime.now().millisecondsSinceEpoch - _lastPong;
          if (ms >= 0 && ms < 30000) state = state.copyWith(rttMs: ms);
        }
      case RemoteEvent.confirmationRequired:
        final c = PendingConfirmation(
          id: '${d['confirmation_id']}',
          reason: '${d['reason'] ?? ''}',
          window: '${d['window'] ?? ''}',
          expires: DateTime.now().add(Duration(seconds: (d['expires_in'] as num?)?.toInt() ?? 45)),
        );
        state = state.copyWith(confirmations: [...state.confirmations, c]);
      case 'result':
        final waiting = e.id == null ? null : _requests.remove(e.id);
        if (d['ok'] == true) {
          waiting?.complete(((d['result'] as Map?) ?? const {}).cast<String, dynamic>());
        } else if (waiting != null) {
          waiting.completeError(RemoteFailure('${d['error'] ?? 'That did not work on the PC.'}'));
        } else {
          notify('${d['error'] ?? 'That did not work on the PC.'}');
        }
      case RemoteEvent.sessionEnd:
        _finish('${d['message'] ?? 'Remote access ended.'}', failed: d['reason'] == 'denied' || d['reason'] == 'no_answer' || d['reason'] == 'unavailable');
    }
  }

  void _onStatus(Map<String, dynamic> d) {
    if (state.over) return;
    final remote = d['state'];
    if (remote != 'active') {
      if (remote == 'awaiting_approval') state = state.copyWith(phase: RemotePhase.awaitingApproval);
      return;
    }
    final control = ((d['control'] as Map?) ?? const {}).cast<String, dynamic>();
    final video = ((d['video'] as Map?) ?? const {}).cast<String, dynamic>();
    final resolution = (d['resolution'] as Map?) ?? const {};
    final window = (d['active_window'] as Map?) ?? const {};
    _pcTasks = [for (final t in (control['tasks'] as List? ?? const [])) AgentTask.fromJson((t as Map).cast<String, dynamic>())];
    final monitors = d['monitors'];
    state = state.copyWith(
      phase: RemotePhase.active,
      platform: d['platform'] as String?,
      limitations: (d['limitations'] as List?)?.map((l) => '$l').toList(),
      monitors: monitors is List ? [for (final m in monitors) RemoteMonitor.fromJson((m as Map).cast<String, dynamic>())] : null,
      monitor: (d['monitor'] as num?)?.toInt(),
      width: (resolution['width'] as num?)?.toInt(),
      height: (resolution['height'] as num?)?.toInt(),
      mode: ControlMode.values.where((m) => m.name == control['mode']).firstOrNull,
      paused: control['paused'] == true,
      pauseReason: control['pause_reason'] as String?,
      working: control['working'] == true,
      agentError: control['error'] as String?,
      activeWindow: window['title'] as String?,
      activeApp: window['process'] as String?,
      secureScreen: d['secure_screen'] == true,
      network: video['network'] as String?,
      quality: video['quality'] as String?,
      codec: video['codec'] as String?,
      tasks: _mergedTasks(),
    );
    if (_rtc == null && !(_rtcTimer?.isActive ?? false) && !_background) unawaited(_negotiate());
  }

  Future<void> _tick() async {
    if (!_alive || state.over || _background) return;
    final ping = RemoteEvent('ping', {'t': DateTime.now().millisecondsSinceEpoch});
    _rtc?.send(ping); // first, so its answer is the one that measures the delay
    _socket?.send(ping); // also keeps the server knowing the phone is here
    _watchSnapshots();
    final now = DateTime.now();
    if (state.confirmations.any((c) => c.expires.isBefore(now))) {
      state = state.copyWith(confirmations: [for (final c in state.confirmations) if (c.expires.isAfter(now)) c]);
    }
    final rtc = _rtc;
    if (rtc == null || !state.video) return;
    try {
      final fps = await rtc.framesPerSecond();
      if (fps != null && _alive && rtc == _rtc) state = state.copyWith(fps: fps);
    } catch (e) {
      debugPrint('[RemoteDesktop] stats: $e');
    }
  }

  // ---------------------------------------------------------------- low-bandwidth view

  void _watchSnapshots() {
    final live = state.phase == RemotePhase.active && !state.over;
    if (state.video || !live) {
      _noVideoSince = null;
      if (snapshot.value != null) snapshot.value = null; // the video is up (or the session is not): no picture is kept
      return;
    }
    _noVideoSince ??= DateTime.now();
    if (!_snapshotting && !_background && DateTime.now().difference(_noVideoSince!) >= _snapshotAfter) unawaited(_snapshotLoop());
  }

  Future<void> _snapshotLoop() async {
    _snapshotting = true;
    var width = 720, quality = 45;
    try {
      while (_alive && !state.over && !state.video && !_background && state.phase == RemotePhase.active) {
        final started = DateTime.now();
        try {
          final r = await request(RemoteEvent.screenshotRequest, {'width': width, 'quality': quality, 'frame': true}, const Duration(seconds: 15));
          final picture = r['image_base64'];
          if (picture is String && _alive && !state.video) snapshot.value = base64Decode(picture);
        } on RemoteFailure {
          await Future<void>.delayed(const Duration(seconds: 2)); // the PC did not answer in time: try again, a little lighter
          width = 480;
          quality = 35;
        }
        final took = DateTime.now().difference(started);
        // a slower network gets a lighter picture, and no more than about one a second
        if (took > const Duration(seconds: 3)) {
          width = 480;
          quality = 35;
        } else if (took < const Duration(milliseconds: 800)) {
          width = 720;
          quality = 45;
        }
        if (took < const Duration(seconds: 1)) await Future<void>.delayed(const Duration(seconds: 1) - took);
      }
    } finally {
      _snapshotting = false;
    }
  }

  // ---------------------------------------------------------------- video

  Future<void> _negotiate() async {
    final socket = _socket;
    if (!_alive || state.over || _rtc != null || socket == null || !socket.isOnline) return;
    _rtcTimer?.cancel();
    final rtc = ref.read(remoteRtcFactoryProvider)();
    _rtc = rtc;
    _offerSent = false;
    _pendingCandidates.clear();
    final id = _offerId = 'o${++_nextId}';
    _rtcSubs
      ..add(rtc.candidates.listen((c) {
        if (_rtc != rtc) return;
        if (_offerSent) {
          _socket?.send(RemoteEvent('candidate', c));
        } else {
          _pendingCandidates.add(c); // the PC has nowhere to put it before the offer
        }
      }))
      ..add(rtc.messages.listen(_onEvent))
      ..add(rtc.states.listen((s) => _onRtc(rtc, s)));
    try {
      final sdp = await rtc.createOffer(_ice);
      if (!_alive || _rtc != rtc) return;
      if (!socket.send(RemoteEvent('offer', {'sdp': sdp, 'offer_id': id}))) throw StateError('signalling is offline');
      _offerSent = true;
      for (final c in _pendingCandidates) {
        socket.send(RemoteEvent('candidate', c));
      }
      _pendingCandidates.clear();
      _rtcTimer = Timer(_answerTimeout, () => _retryVideo(Duration.zero));
    } catch (e) {
      debugPrint('[RemoteDesktop] offer failed: $e');
      if (_rtc == rtc) _retryVideo(const Duration(seconds: 2));
    }
  }

  Future<void> _setAnswer(String sdp) async {
    try {
      await _rtc?.setAnswer(sdp);
    } catch (e) {
      debugPrint('[RemoteDesktop] answer: $e');
      _retryVideo(const Duration(seconds: 2));
    }
  }

  void _onRtc(RemoteRtc rtc, RtcState s) {
    if (!_alive || _rtc != rtc) return;
    switch (s) {
      case RtcState.connected:
        _rtcTimer?.cancel();
        _rtcFailures = 0;
        state = state.copyWith(video: true, videoTrouble: false);
      case RtcState.disconnected: // often comes back by itself
        state = state.copyWith(video: false);
        _rtcTimer?.cancel();
        _rtcTimer = Timer(_dropGrace, () => _retryVideo(Duration.zero));
      case RtcState.failed:
        _retryVideo(const Duration(seconds: 1));
    }
  }

  void _retryVideo(Duration delay) {
    if (!_alive || state.over) return;
    _rtcFailures++;
    unawaited(_closeRtc());
    state = state.copyWith(video: false, fps: 0, videoTrouble: _rtcFailures >= 3);
    final wait = delay + Duration(seconds: _rtcFailures >= 3 ? 5 : 0);
    _rtcTimer = Timer(wait, () {
      if (!_background) unawaited(_negotiate());
    });
  }

  Widget? buildVideo() => state.video ? _rtc?.buildVideo() : null;

  Future<void> _closeRtc() async {
    _rtcTimer?.cancel();
    final rtc = _rtc;
    _rtc = null;
    _offerId = null;
    if (_alive && state.video) state = state.copyWith(video: false, fps: 0);
    for (final s in _rtcSubs) {
      unawaited(s.cancel());
    }
    _rtcSubs.clear();
    await rtc?.close();
  }

  // ---------------------------------------------------------------- ending

  void notify(String message) {
    final now = DateTime.now();
    if (message == _lastNotice && now.difference(_lastNoticeAt) < const Duration(seconds: 3)) return; // one per burst of input
    _lastNotice = message;
    _lastNoticeAt = now;
    if (!_notices.isClosed) _notices.add(message);
  }

  void _finish(String message, {bool failed = false}) {
    if (!_alive || state.over) return;
    state = state.copyWith(phase: failed ? RemotePhase.error : RemotePhase.ended, message: message, video: false, dragLock: false, confirmations: const []);
    unawaited(_teardown(tellServer: false));
  }

  Future<void> _teardown({required bool tellServer}) async {
    _ping?.cancel();
    for (final r in _requests.values) {
      if (!r.isCompleted) r.completeError(const RemoteFailure('The session ended.'));
    }
    _requests.clear();
    final socket = _socket;
    final ticket = _ticket;
    _socket = null;
    _ticket = null;
    for (final s in _socketSubs) {
      unawaited(s.cancel());
    }
    _socketSubs.clear();
    if (tellServer) socket?.send(const RemoteEvent(RemoteEvent.sessionEnd));
    await _closeRtc();
    await socket?.close();
    if (tellServer && ticket != null) await _repository.disconnect(ticket.sessionId);
  }

  void _dispose() {
    _alive = false;
    _run++;
    cursor.dispose();
    snapshot.dispose();
    unawaited(_notices.close());
    unawaited(_teardown(tellServer: true)); // leaving the screen ends remote access
  }
}

final remoteDesktopProvider =
    NotifierProvider.autoDispose.family<RemoteDesktopController, RemoteSession, int>(RemoteDesktopController.new);
