import 'package:shared_preferences/shared_preferences.dart';

/// Which alerts the user wants in the phone's notification shade (the Notifications screen always lists
/// everything): a master switch, a switch per category, quiet hours, sound, vibration and whether the
/// text is hidden on the lock screen.
class NotificationPrefs {
  /// key → (title, description). The server sends kinds task | permission | schedule | system; the
  /// categories below are worked out from the kind and the title (see [categoryOf]).
  static const kinds = {
    'task_done': ('Task completed', 'When a task on your PC finishes'),
    'task_failed': ('Task failed', 'When a task could not be done'),
    'permission': ('Approval requests', 'When NeuroDesk needs your OK'),
    'schedule': ('Schedules ran', 'When a scheduled task runs or is missed'),
    'pc': ('PC connected / disconnected', 'When your PC comes online or goes offline'),
    'suggestion': ('Smart suggestions', 'Ideas based on what you do often'),
    'updates': ('Updates & tips', 'New features and how to use them'),
  };

  static const soundOptions = ['Default', 'Silent'];
  static const vibrationOptions = ['Default', 'Off'];

  static String _key(String kind) => 'notif_pref_$kind';

  static Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  static Future<bool> isOn(String kind) async => (await _p).getBool(_key(kind)) ?? true;
  static Future<void> set(String kind, bool on) async => (await _p).setBool(_key(kind), on);

  static Future<bool> masterOn() async => (await _p).getBool('notif_master') ?? true;
  static Future<void> setMaster(bool on) async => (await _p).setBool('notif_master', on);

  static Future<bool> hideContent() async => (await _p).getBool('notif_hide_content') ?? false;
  static Future<void> setHideContent(bool on) async => (await _p).setBool('notif_hide_content', on);

  static Future<String> sound() async => (await _p).getString('notif_sound') ?? 'Default';
  static Future<void> setSound(String v) async => (await _p).setString('notif_sound', v);
  static Future<String> vibration() async => (await _p).getString('notif_vibration') ?? 'Default';
  static Future<void> setVibration(String v) async => (await _p).setString('notif_vibration', v);

  /// Quiet hours as minutes after midnight; on by default from 23:00 to 07:00 once switched on.
  static Future<({bool on, int start, int end})> quietHours() async {
    final p = await _p;
    return (on: p.getBool('notif_quiet') ?? false, start: p.getInt('notif_quiet_start') ?? 23 * 60, end: p.getInt('notif_quiet_end') ?? 7 * 60);
  }

  static Future<void> setQuietHours({bool? on, int? start, int? end}) async {
    final p = await _p;
    if (on != null) await p.setBool('notif_quiet', on);
    if (start != null) await p.setInt('notif_quiet_start', start);
    if (end != null) await p.setInt('notif_quiet_end', end);
  }

  static bool inQuietHours(int start, int end, DateTime now) {
    final m = now.hour * 60 + now.minute;
    return start <= end ? (m >= start && m < end) : (m >= start || m < end); // the range may cross midnight
  }

  static String categoryOf(String kind, String title) {
    final t = title.toLowerCase();
    switch (kind) {
      case 'task':
        return RegExp(r'fail|error|could not|couldn').hasMatch(t) ? 'task_failed' : 'task_done';
      case 'permission':
      case 'schedule':
        return kind;
      default:
        if (RegExp(r'connect|offline|online').hasMatch(t)) return 'pc';
        if (RegExp(r'suggest|habit').hasMatch(t)) return 'suggestion';
        return 'updates';
    }
  }

  /// Whether an alert of this kind may be shown now. Approval requests still come through in quiet
  /// hours: a task is waiting on them.
  static Future<bool> allows(String kind, [String title = '']) async {
    if (!await masterOn()) return false;
    final category = categoryOf(kind, title);
    if (category != 'permission') {
      final q = await quietHours();
      if (q.on && inQuietHours(q.start, q.end, DateTime.now())) return false;
    }
    return isOn(category);
  }
}
