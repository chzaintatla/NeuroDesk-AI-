import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk_desktop/core/network/task_origin.dart';

class _Tool extends StatefulWidget {
  const _Tool();
  @override
  State<_Tool> createState() => _ToolState();
}

class _ToolState extends State<_Tool> with TaskOriginScreen<_Tool> {
  @override
  String get originSurface => 'file_manager';
  @override
  String get originRoute => 'tools/file_manager';
  @override
  Widget build(BuildContext context) => const Text('tool');
}

void main() {
  setUp(TaskOrigin.reset);

  test('chat is the default; headers name the desktop app and this PC', () {
    final h = TaskOrigin.headers(deviceId: 7);
    expect(h, {'X-ND-Platform': 'desktop', 'X-ND-Surface': 'chat', 'X-ND-Device': '7'});
    expect(TaskOrigin.headers().containsKey('X-ND-Device'), isFalse);
  });

  test('the newest open screen wins, and closing it restores the one below', () {
    final files = TaskOrigin.enter('file_manager', 'tools/file_manager');
    final apps = TaskOrigin.enter('applications', 'tools/applications');
    expect(TaskOrigin.surface, 'applications');
    TaskOrigin.leave(files); // closed out of order: the screen on top is still the apps screen
    expect(TaskOrigin.surface, 'applications');
    TaskOrigin.leave(apps);
    expect(TaskOrigin.surface, 'chat');
    expect(TaskOrigin.route, isNull);
  });

  testWidgets('a tool screen registers while open and leaves when closed', (t) async {
    await t.pumpWidget(const MaterialApp(home: _Tool()));
    expect(TaskOrigin.headers()['X-ND-Surface'], 'file_manager');
    expect(TaskOrigin.headers()['X-ND-Route'], 'tools/file_manager');
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(TaskOrigin.surface, 'chat');
  });
}
