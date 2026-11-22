import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_event.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_gestures.dart';
import 'package:neurodesk/features/remote_desktop/presentation/widgets/remote_keyboard.dart';

void main() {
  final view = ViewTransform(viewport: const Size(400, 225), aspect: 16 / 9);
  late List<RemoteEvent> sent;
  late DateTime now;
  late PointerMode mode;
  late GestureInterpreter g;

  setUp(() {
    sent = [];
    now = DateTime(2026);
    mode = PointerMode.mouse;
    g = GestureInterpreter(emit: sent.add, mode: () => mode, view: () => view, clock: () => now);
  });

  tearDown(() => g.dispose());

  test('a tap is a left click at that spot, with no waiting', () {
    g.down(1, const Offset(100, 50));
    g.up(1, const Offset(100, 50));
    expect(sent.single.type, RemoteEvent.mouseClick);
    expect(sent.single.data['x'], closeTo(0.25, 0.001));
    expect(sent.single.data['y'], closeTo(0.2222, 0.001));
  });

  test('a second tap soon after is a double click', () {
    for (var i = 0; i < 2; i++) {
      g.down(1, const Offset(100, 50));
      g.up(1, const Offset(100, 50));
      now = now.add(const Duration(milliseconds: 100));
    }
    expect(sent.map((e) => e.type), [RemoteEvent.mouseClick, RemoteEvent.mouseDoubleClick]);
    expect(sent.last.data['after_click'], true);
  });

  test('two fingers tapping together right-click', () {
    g.down(1, const Offset(100, 100));
    g.down(2, const Offset(140, 100));
    g.up(2, const Offset(140, 100));
    g.up(1, const Offset(100, 100));
    expect(sent.single.type, RemoteEvent.mouseRightClick);
  });

  test('a two-finger vertical swipe scrolls', () {
    g.down(1, const Offset(100, 100));
    g.down(2, const Offset(140, 100));
    now = now.add(const Duration(milliseconds: 50));
    g.move(1, const Offset(100, 140));
    g.move(2, const Offset(140, 140));
    g.up(2, const Offset(140, 140));
    g.up(1, const Offset(100, 140));
    final scrolls = sent.where((e) => e.type == RemoteEvent.mouseScroll);
    expect(scrolls, isNotEmpty);
    expect(scrolls.first.data['dy'], greaterThan(0));
  });

  test('a one-finger drag moves the pointer', () {
    g.down(1, const Offset(10, 10));
    now = now.add(const Duration(milliseconds: 50));
    g.move(1, const Offset(200, 100));
    g.up(1, const Offset(200, 100));
    expect(sent.every((e) => e.type == RemoteEvent.mouseMove), isTrue);
    expect(sent.last.data['x'], closeTo(0.5, 0.001));
  });

  test('events are clamped to the screen', () {
    expect(RemoteEvent.move(3, -2).data, {'x': 1.0, 'y': 0.0});
    expect(RemoteEvent.scroll(dy: 99999).data['dy'], 2400);
  });

  test('zoom keeps the picture inside the viewer', () {
    final z = view.zoomed(10, const Offset(0, 0), const Offset(0, 0));
    expect(z.scale, ViewTransform.maxScale);
    expect(z.rect.left, lessThanOrEqualTo(0));
    expect(z.rect.right, greaterThanOrEqualTo(400));
  });

  test('keyboard edits become backspaces and text', () {
    expect(textEdit(' ab', ' a'), (backspaces: 1, insert: ''));
    expect(textEdit(' a', ' abc'), (backspaces: 0, insert: 'bc'));
    expect(textEdit(' اب', ' ات'), (backspaces: 1, insert: 'ت'));
  });
}
