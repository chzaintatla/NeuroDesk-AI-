class RemoteDevice {
  const RemoteDevice({required this.id, this.name = '', this.os = ''});

  factory RemoteDevice.fromJson(Map<String, dynamic> j) =>
      RemoteDevice(id: (j['id'] as num).toInt(), name: '${j['name'] ?? ''}', os: '${j['os'] ?? ''}');

  final int id;
  final String name;
  final String os;
}

class RemoteMonitor {
  const RemoteMonitor({required this.index, required this.width, required this.height, this.primary = false});

  factory RemoteMonitor.fromJson(Map<String, dynamic> j) => RemoteMonitor(
        index: (j['index'] as num?)?.toInt() ?? 0,
        width: (j['width'] as num?)?.toInt() ?? 0,
        height: (j['height'] as num?)?.toInt() ?? 0,
        primary: j['primary'] == true,
      );

  final int index;
  final int width;
  final int height;
  final bool primary;
}

class RemoteWindow {
  const RemoteWindow({required this.id, this.title = '', this.process = '', this.state = 'normal', this.active = false});

  factory RemoteWindow.fromJson(Map<String, dynamic> j) => RemoteWindow(
        id: (j['id'] as num).toInt(),
        title: '${j['title'] ?? ''}',
        process: '${j['process'] ?? ''}',
        state: '${j['state'] ?? 'normal'}',
        active: j['active'] == true,
      );

  final int id;
  final String title;
  final String process;
  final String state;
  final bool active;
}

class RemoteApp {
  const RemoteApp({required this.id, required this.name});

  factory RemoteApp.fromJson(Map<String, dynamic> j) => RemoteApp(id: '${j['id']}', name: '${j['name']}');

  final String id;
  final String name;
}
