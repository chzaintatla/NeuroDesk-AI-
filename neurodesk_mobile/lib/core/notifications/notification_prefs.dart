import 'package:shared_preferences/shared_preferences.dart';

/// Which kinds of alerts the user wants in the phone's notification shade (the Notifications screen always lists everything).
class NotificationPrefs {
  static const kinds = {
    'task': ('Task results', 'When a task finishes or fails'),
    'permission': ('Approval requests', 'When NeuroDesk needs your OK'),
    'schedule': ('Schedules', 'When a scheduled task runs or is missed'),
  };

  static String _key(String kind) => 'notif_pref_$kind';

  static Future<bool> isOn(String kind) async {
    final p = await SharedPreferences.getInstance();
    return p.getBool(_key(kind)) ?? true;
  }

  static Future<void> set(String kind, bool on) async => (await SharedPreferences.getInstance()).setBool(_key(kind), on);

  /// Kinds we do not know about (system messages) are always shown.
  static Future<bool> allows(String kind) async => kinds.containsKey(kind) ? isOn(kind) : true;
}
