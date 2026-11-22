import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_event.dart';

enum RtcState { connected, disconnected, failed }

/// The phone's end of the video connection, behind an interface so the controller is testable without the native plugin.
abstract class RemoteRtc {
  Stream<RtcState> get states;
  Stream<Map<String, dynamic>> get candidates;
  Stream<RemoteEvent> get messages;

  /// The offer: receive one video, open the "control" channel.
  Future<String> createOffer(List<Map<String, dynamic>> iceServers);
  Future<void> setAnswer(String sdp);
  Future<void> addCandidate(Map<String, dynamic> candidate);

  /// False when the channel cannot take it, so the caller uses the server instead.
  bool send(RemoteEvent event);
  Future<int?> framesPerSecond();
  Widget buildVideo();
  Future<void> close();
}

class RemoteWebRtcService implements RemoteRtc {
  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  final _renderer = RTCVideoRenderer();
  final _states = StreamController<RtcState>.broadcast();
  final _candidates = StreamController<Map<String, dynamic>>.broadcast();
  final _messages = StreamController<RemoteEvent>.broadcast();
  bool _rendererReady = false, _closed = false;
  ({num frames, DateTime at})? _decoded;

  @override
  Stream<RtcState> get states => _states.stream;
  @override
  Stream<Map<String, dynamic>> get candidates => _candidates.stream;
  @override
  Stream<RemoteEvent> get messages => _messages.stream;

  @override
  Future<String> createOffer(List<Map<String, dynamic>> iceServers) async {
    await _renderer.initialize();
    _rendererReady = true;
    final pc = await createPeerConnection({'iceServers': iceServers, 'sdpSemantics': 'unified-plan'});
    if (_closed) {
      await pc.close();
      await _renderer.dispose();
      throw StateError('closed');
    }
    _pc = pc;
    pc.onIceCandidate = (c) {
      if (!_closed && (c.candidate ?? '').isNotEmpty) {
        _candidates.add({'candidate': c.candidate, 'sdpMid': ?c.sdpMid, 'sdpMLineIndex': ?c.sdpMLineIndex});
      }
    };
    pc.onTrack = (e) {
      if (!_closed && e.track.kind == 'video' && e.streams.isNotEmpty) _renderer.srcObject = e.streams.first;
    };
    pc.onConnectionState = (s) {
      if (_closed) return;
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) _states.add(RtcState.connected);
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) _states.add(RtcState.disconnected);
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed || s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) _states.add(RtcState.failed);
    };
    await pc.addTransceiver(kind: RTCRtpMediaType.RTCRtpMediaTypeVideo, init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly));
    final channel = await pc.createDataChannel('control', RTCDataChannelInit()..ordered = true);
    channel.onMessage = (m) {
      if (_closed || m.isBinary) return;
      try {
        final event = RemoteEvent.fromJson(jsonDecode(m.text));
        if (event != null) _messages.add(event);
      } on FormatException {
        return;
      }
    };
    _channel = channel;
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    return offer.sdp!;
  }

  @override
  Future<void> setAnswer(String sdp) async => _pc?.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));

  @override
  Future<void> addCandidate(Map<String, dynamic> c) async =>
      _pc?.addCandidate(RTCIceCandidate(c['candidate'] as String?, c['sdpMid'] as String?, c['sdpMLineIndex'] as int?));

  @override
  bool send(RemoteEvent event) {
    final channel = _channel;
    if (_closed || channel == null || channel.state != RTCDataChannelState.RTCDataChannelOpen) return false;
    unawaited(channel.send(RTCDataChannelMessage(jsonEncode(event.toJson()))).catchError((Object e) => debugPrint('[RemoteDesktop] channel: $e')));
    return true;
  }

  @override
  Future<int?> framesPerSecond() async {
    final pc = _pc;
    if (_closed || pc == null) return null;
    for (final r in await pc.getStats()) {
      if (r.type != 'inbound-rtp') continue;
      final frames = r.values['framesDecoded'];
      if (frames is! num) continue;
      final now = DateTime.now();
      final before = _decoded;
      _decoded = (frames: frames, at: now);
      if (before == null) return null;
      final seconds = now.difference(before.at).inMilliseconds / 1000;
      return seconds > 0 && frames >= before.frames ? ((frames - before.frames) / seconds).round() : null;
    }
    return null;
  }

  @override
  Widget buildVideo() => _rendererReady && !_closed
      // Contain, never cover: the PC's shape is kept and touches map to the same place
      ? RTCVideoView(_renderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain, filterQuality: FilterQuality.medium)
      : const SizedBox.shrink();

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _channel?.close();
      await _pc?.close();
      await _pc?.dispose();
      if (_rendererReady) {
        _renderer.srcObject = null;
        await _renderer.dispose();
      }
    } catch (e) {
      debugPrint('[RemoteDesktop] closing video: $e');
    }
    await _states.close();
    await _candidates.close();
    await _messages.close();
  }
}

final remoteRtcFactoryProvider = Provider<RemoteRtc Function()>((ref) => RemoteWebRtcService.new);
