import 'package:flutter/widgets.dart';

/// Where in the app the user is working, sent with every request so the server can show a permission
/// request on the screen the task was started from (see backend services/permission_routing.py).
///
/// This is routing context only — never proof of identity or of permission. The server checks the signed-in
/// user and that the device is theirs, and decides every approval itself.
class TaskOrigin {
  TaskOrigin._();

  static const platform = 'mobile';
  static final List<({String surface, String route})> _stack = [];

  /// Remembered by the server's routing: chat | browser_automation | form_automation | file_manager |
  /// terminal | applications | other_tool. With no tool screen open the user is in chat.
  static String get surface => _stack.isEmpty ? 'chat' : _stack.last.surface;
  static String? get route => _stack.isEmpty ? null : _stack.last.route;

  /// A screen that is open registers itself and must call [leave] with the returned handle when it closes.
  static Object enter(String surface, String route) {
    final entry = (surface: surface, route: route);
    _stack.add(entry);
    return entry;
  }

  static void leave(Object handle) => _stack.remove(handle);

  /// The headers for one request. [deviceId] is the PC this phone controls, when known.
  static Map<String, String> headers({int? deviceId}) => {
        'X-ND-Platform': platform,
        'X-ND-Surface': surface,
        if (route != null) 'X-ND-Route': route!,
        if (deviceId != null) 'X-ND-Device': '$deviceId',
      };

  @visibleForTesting
  static void reset() => _stack.clear();
}

/// Mix into a tool screen's State: while the screen is open, tasks started from it are routed back to it.
///   class _FilesState extends State<Files> with TaskOriginScreen<Files> {
///     @override String get originSurface => 'file_manager';
///     @override String get originRoute => 'tools/file_manager';
mixin TaskOriginScreen<T extends StatefulWidget> on State<T> {
  String get originSurface;
  String get originRoute;
  Object? _originHandle;

  @override
  void initState() {
    super.initState();
    _originHandle = TaskOrigin.enter(originSurface, originRoute);
  }

  @override
  void dispose() {
    final h = _originHandle;
    if (h != null) TaskOrigin.leave(h);
    super.dispose();
  }
}
