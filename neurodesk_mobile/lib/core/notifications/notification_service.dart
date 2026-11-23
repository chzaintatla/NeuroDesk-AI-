import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:neurodesk/core/notifications/notification_prefs.dart';

/// Local notifications for task results and approval requests.
///
/// Android 13+ and iOS both need the user's permission at runtime, in addition to the
/// declarations in AndroidManifest.xml / Info.plist. Call [requestPermission] once the
/// user is signed in (not on first launch, when a prompt would have no context).
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  static const _channelId = 'neurodesk_tasks';
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  int _nextId = 1;

  Future<void> init() async {
    if (_ready || kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        // Ask later, in context, via requestPermission().
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    try {
      await _plugin.initialize(settings: settings);
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(const AndroidNotificationChannel(
            _channelId,
            'Task updates',
            description: 'Results of tasks run on your computer and approval requests',
            importance: Importance.high,
          ));
      _ready = true;
    } catch (e) {
      debugPrint('[Notifications] init failed: $e');
    }
  }

  /// Returns true if notifications are allowed.
  Future<bool> requestPermission() async {
    await init();
    if (!_ready) return false;
    try {
      if (Platform.isAndroid) {
        final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        return await android?.requestNotificationsPermission() ?? true;
      }
      final ios = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
      return await ios?.requestPermissions(alert: true, badge: true, sound: true) ?? false;
    } catch (e) {
      debugPrint('[Notifications] permission request failed: $e');
      return false;
    }
  }

  /// Shows a notification only when the app isn't in the foreground (when it is, the
  /// chat screen already shows the update).
  Future<void> show(String title, String body, {bool onlyInBackground = true}) async {
    if (!_ready) return;
    if (onlyInBackground && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return;
    try {
      final silent = await NotificationPrefs.sound() == 'Silent';
      final vibrate = await NotificationPrefs.vibration() != 'Off';
      final hide = await NotificationPrefs.hideContent();
      await _plugin.show(
        id: _nextId++,
        title: title,
        body: body.length > 200 ? '${body.substring(0, 200)}…' : body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            'Task updates',
            channelDescription: 'Results of tasks run on your computer and approval requests',
            importance: Importance.high,
            priority: Priority.high,
            playSound: !silent,
            enableVibration: vibrate,
            // on the lock screen: only "NeuroDesk Ai" when the user hides the content
            visibility: hide ? NotificationVisibility.private : NotificationVisibility.public,
          ),
          iOS: DarwinNotificationDetails(presentAlert: true, presentSound: !silent, presentBadge: true),
        ),
      );
    } catch (e) {
      debugPrint('[Notifications] show failed: $e');
    }
  }
}
