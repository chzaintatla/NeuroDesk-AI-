/// One message of the remote desktop protocol: `{type, data, id?}`. The server and the PC both check every one.
class RemoteEvent {
  const RemoteEvent(this.type, [this.data = const {}, this.id]);

  static RemoteEvent? fromJson(Object? json) {
    if (json is! Map || json['type'] is! String) return null;
    final data = json['data'];
    final id = json['id'];
    return RemoteEvent(json['type'] as String, data is Map ? data.cast<String, dynamic>() : const {}, id is String ? id : null);
  }

  factory RemoteEvent.move(double x, double y) => RemoteEvent(mouseMove, {'x': _unit(x), 'y': _unit(y)});
  factory RemoteEvent.moveBy(double dx, double dy) => RemoteEvent(mouseMove, {'dx': dx.clamp(-1.0, 1.0), 'dy': dy.clamp(-1.0, 1.0)});
  factory RemoteEvent.click({double? x, double? y, String button = 'left'}) =>
      RemoteEvent(mouseClick, {..._point(x, y), if (button != 'left') 'button': button});
  factory RemoteEvent.rightClick({double? x, double? y}) => RemoteEvent(mouseRightClick, _point(x, y));

  /// [afterClick]: the first click was already sent, so a single tap never waits for a possible second one.
  factory RemoteEvent.doubleClick({double? x, double? y, bool afterClick = false}) =>
      RemoteEvent(mouseDoubleClick, {..._point(x, y), if (afterClick) 'after_click': true});
  factory RemoteEvent.down({double? x, double? y}) => RemoteEvent(mouseDown, _point(x, y));
  factory RemoteEvent.up({double? x, double? y}) => RemoteEvent(mouseUp, _point(x, y));
  factory RemoteEvent.scroll({int dx = 0, int dy = 0, double? x, double? y}) =>
      RemoteEvent(mouseScroll, {..._point(x, y), 'dx': dx.clamp(-2400, 2400), 'dy': dy.clamp(-2400, 2400)});
  factory RemoteEvent.text(String text) => RemoteEvent(keyboardType, {'text': text});
  factory RemoteEvent.key(String key) => RemoteEvent(keyboardPress, {'key': key});
  factory RemoteEvent.shortcut(List<String> keys) => RemoteEvent(keyboardShortcut, {'keys': keys});

  final String type;
  final Map<String, dynamic> data;
  final String? id;

  RemoteEvent withId(String value) => RemoteEvent(type, data, value);
  Map<String, dynamic> toJson() => {'type': type, 'data': data, 'id': ?id};

  bool get isInput => _input.contains(type);

  static double _unit(double v) => v.clamp(0.0, 1.0);
  static Map<String, dynamic> _point(double? x, double? y) => x == null || y == null ? {} : {'x': _unit(x), 'y': _unit(y)};

  static const mouseMove = 'mouse_move';
  static const mouseClick = 'mouse_click';
  static const mouseDoubleClick = 'mouse_double_click';
  static const mouseRightClick = 'mouse_right_click';
  static const mouseDown = 'mouse_down';
  static const mouseUp = 'mouse_up';
  static const mouseScroll = 'mouse_scroll';
  static const keyboardType = 'keyboard_type';
  static const keyboardPress = 'keyboard_press';
  static const keyboardShortcut = 'keyboard_shortcut';
  static const keyDown = 'key_down';
  static const keyUp = 'key_up';
  static const windowList = 'window_list';
  static const windowSwitch = 'window_switch';
  static const windowAction = 'window_action';
  static const appList = 'app_list';
  static const appOpen = 'app_open';
  static const appClose = 'app_close';
  static const browserAction = 'browser_action';
  static const monitorSelect = 'monitor_select';
  static const qualityChange = 'quality_change';
  static const screenshotRequest = 'screenshot_request';
  static const controlModeChange = 'control_mode_change';
  static const agentPause = 'agent_pause';
  static const agentResume = 'agent_resume';
  static const agentStop = 'agent_stop';
  static const confirmAction = 'confirm_action';
  static const connectionStatus = 'connection_status';
  static const confirmationRequired = 'confirmation_required';
  static const sessionEnd = 'session_end';

  static const _input = {mouseMove, mouseClick, mouseDoubleClick, mouseRightClick, mouseDown, mouseUp, mouseScroll, keyboardType, keyboardPress, keyboardShortcut, keyDown, keyUp};
}
