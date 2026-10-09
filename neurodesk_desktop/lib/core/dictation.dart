import 'dart:io';

/// Speech to text with Windows' own recogniser (System.Speech), so no extra service or key is needed.
/// Listens once (up to [seconds]) and returns what was said, or throws a message the user can act on.
class Dictation {
  static Process? _running;

  static bool get listening => _running != null;

  static Future<String> listenOnce({int seconds = 8}) async {
    if (!Platform.isWindows) throw 'Voice input works on Windows only.';
    final script = 'Add-Type -AssemblyName System.Speech; '
        r'$r = New-Object System.Speech.Recognition.SpeechRecognitionEngine; '
        r'$r.SetInputToDefaultAudioDevice(); '
        r'$r.LoadGrammar((New-Object System.Speech.Recognition.DictationGrammar)); '
        r'$r.InitialSilenceTimeout = [TimeSpan]::FromSeconds(5); '
        r'$r.EndSilenceTimeout = [TimeSpan]::FromSeconds(1); '
        '\$res = \$r.Recognize([TimeSpan]::FromSeconds($seconds)); '
        r'if ($res) { [Console]::OutputEncoding = [Text.Encoding]::UTF8; $res.Text }';
    final p = await Process.start('powershell', ['-NoProfile', '-NonInteractive', '-Command', script]);
    _running = p;
    try {
      final out = await p.stdout.transform(const SystemEncoding().decoder).join();
      final err = await p.stderr.transform(const SystemEncoding().decoder).join();
      final code = await p.exitCode.timeout(Duration(seconds: seconds + 10), onTimeout: () {
        p.kill();
        return -1;
      });
      if (code != 0) {
        if (err.contains('No audio input') || err.contains('SetInputToDefaultAudioDevice')) throw 'No microphone was found.';
        if (err.contains('recognizer') || err.contains('Recognizer')) throw 'Windows speech recognition is not installed. Add it in Settings > Time & language > Speech.';
        throw 'Voice input did not work. Check the microphone and try again.';
      }
      final text = out.trim();
      if (text.isEmpty) throw 'I did not hear anything. Try again and start speaking right away.';
      return text;
    } finally {
      _running = null;
    }
  }

  static void cancel() => _running?.kill();
}
