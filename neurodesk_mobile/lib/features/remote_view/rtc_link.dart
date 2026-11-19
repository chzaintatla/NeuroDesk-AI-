import 'dart:async';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// The phone's end of a direct video connection to the PC (WebRTC). The remote view controller talks to this small interface, so the
/// connection logic can be tested without the native WebRTC plugin; [WebRtcLink] is the real one.
abstract class RtcLink {
  /// Makes the offer: this phone wants to receive one video and opens an "input" channel for taps and keys. Returns the offer's SDP.
  Future<String> createOffer(List<Map<String, dynamic>> iceServers);

  /// The PC's answer.
  Future<void> setAnswer(String sdp);

  /// A candidate from the PC (the PC's answer already carries its own, so this is rarely used).
  Future<void> addCandidate(Map<String, dynamic> candidate);

  /// Candidates found on this phone, to be sent to the PC as they appear: `{candidate, sdpMid, sdpMLineIndex}`.
  Stream<Map<String, dynamic>> get localCandidates;

  /// True when a direct path is up, false when it fails or drops.
  Stream<bool> get connected;

  /// The video's width / height once known (null before).
  ValueListenable<double?> get aspect;

  bool get channelOpen;
  void sendInput(String json);

  /// The picture itself, to place where the relay's pictures go.
  Widget buildVideo();

  Future<void> close();
}

class WebRtcLink implements RtcLink {
  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  final _renderer = RTCVideoRenderer();
  final _candidates = StreamController<Map<String, dynamic>>.broadcast();
  final _connected = StreamController<bool>.broadcast();
  final _aspect = ValueNotifier<double?>(null);

  @override
  Stream<Map<String, dynamic>> get localCandidates => _candidates.stream;
  @override
  Stream<bool> get connected => _connected.stream;
  @override
  ValueListenable<double?> get aspect => _aspect;
  @override
  bool get channelOpen => _channel?.state == RTCDataChannelState.RTCDataChannelOpen;

  @override
  Future<String> createOffer(List<Map<String, dynamic>> iceServers) async {
    await _renderer.initialize();
    _renderer.onResize = () {
      final w = _renderer.videoWidth, h = _renderer.videoHeight;
      if (w > 0 && h > 0) _aspect.value = w / h;
    };
    final pc = await createPeerConnection({'iceServers': iceServers, 'sdpSemantics': 'unified-plan'});
    _pc = pc;
    pc.onIceCandidate = (c) {
      if (c.candidate != null && c.candidate!.isNotEmpty) _candidates.add({'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex});
    };
    pc.onTrack = (e) {
      if (e.track.kind == 'video' && e.streams.isNotEmpty) _renderer.srcObject = e.streams.first;
    };
    pc.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) _connected.add(true);
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
          s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        _connected.add(false);
      }
    };
    await pc.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );
    _channel = await pc.createDataChannel('input', RTCDataChannelInit()..ordered = true);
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
  void sendInput(String json) => _channel?.send(RTCDataChannelMessage(json));

  @override
  Widget buildVideo() => RTCVideoView(_renderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain);

  @override
  Future<void> close() async {
    try {
      await _channel?.close();
      await _pc?.close();
      _renderer.srcObject = null;
      await _renderer.dispose();
    } catch (_) {}
    await _candidates.close();
    await _connected.close();
  }
}
