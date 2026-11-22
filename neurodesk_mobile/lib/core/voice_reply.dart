import 'package:flutter_tts/flutter_tts.dart';

import 'i18n.dart';

/// Speaks the assistant's answer aloud after a request that was given by voice, so a spoken command gets a spoken reply.
class VoiceReply {
  VoiceReply._();

  static final FlutterTts _tts = FlutterTts();
  static bool _waiting = false;

  /// True between a voice command being sent and its answer being spoken.
  static bool get waiting => _waiting;

  static void expectReply() => _waiting = true;

  /// What is worth reading out: no markdown, no internal `__payload:` lines, kept short.
  static String clean(String text) {
    final lines = text.split('\n').where((l) => !l.trimLeft().startsWith('__')).join(' ');
    final s = lines.replaceAll(RegExp(r'[*_`#>|]+'), ' ').replaceAll(RegExp(r'https?://\S+'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.length > 300 ? '${s.substring(0, 300)}…' : s;
  }

  static Future<void> speak(String text) async {
    _waiting = false;
    final say = clean(text);
    if (say.isEmpty) return;
    try {
      await _tts.setLanguage(lang == 'ur' ? 'ur-PK' : 'en-US');
      await _tts.stop();
      await _tts.speak(say);
    } catch (_) {/* no speech engine on this phone: the answer is still on screen */}
  }

  static Future<void> stop() async {
    _waiting = false;
    try {
      await _tts.stop();
    } catch (_) {}
  }
}
