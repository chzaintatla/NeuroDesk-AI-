import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_event.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';

/// Where the picture is inside the viewer, with the phone's own zoom.
@immutable
class ViewTransform {
  const ViewTransform({required this.viewport, required this.aspect, this.scale = 1, this.pan = Offset.zero});

  static const maxScale = 5.0;

  final Size viewport;
  final double aspect;
  final double scale;

  /// How far the picture's centre is from the viewer's.
  final Offset pan;

  Size get fitted {
    if (viewport.isEmpty) return Size.zero;
    return viewport.width / viewport.height > aspect
        ? Size(viewport.height * aspect, viewport.height)
        : Size(viewport.width, viewport.width / aspect);
  }

  Rect get rect => Rect.fromCenter(center: viewport.center(Offset.zero) + pan, width: fitted.width * scale, height: fitted.height * scale);

  Offset toScreen(Offset local) {
    final r = rect;
    if (r.isEmpty) return Offset.zero;
    return Offset(((local.dx - r.left) / r.width).clamp(0.0, 1.0), ((local.dy - r.top) / r.height).clamp(0.0, 1.0));
  }

  Offset toLocal(Offset screen) => Offset(rect.left + screen.dx * rect.width, rect.top + screen.dy * rect.height);

  ViewTransform clamped() {
    final s = scale.clamp(1.0, maxScale);
    final x = math.max(0.0, (fitted.width * s - viewport.width) / 2), y = math.max(0.0, (fitted.height * s - viewport.height) / 2);
    return ViewTransform(viewport: viewport, aspect: aspect, scale: s, pan: Offset(pan.dx.clamp(-x, x), pan.dy.clamp(-y, y)));
  }

  ViewTransform movedBy(Offset delta) => ViewTransform(viewport: viewport, aspect: aspect, scale: scale, pan: pan + delta).clamped();

  /// What was under [from] stays under [to].
  ViewTransform zoomed(double factor, Offset from, Offset to) {
    final s = (scale * factor).clamp(1.0, maxScale);
    final centre = viewport.center(Offset.zero);
    return ViewTransform(viewport: viewport, aspect: aspect, scale: s, pan: to - centre - (from - centre - pan) * (s / scale)).clamped();
  }

  /// Panned just enough to keep [screen] in sight.
  ViewTransform following(Offset screen, {double margin = 48}) {
    if (scale <= 1.01) return this;
    final p = toLocal(screen);
    final m = math.min(margin, viewport.shortestSide / 4);
    return movedBy(Offset(p.dx.clamp(m, viewport.width - m) - p.dx, p.dy.clamp(m, viewport.height - m) - p.dy));
  }
}

enum _Phase { idle, pending, moving, holding, dragging, two, scrolling, zooming, done }

/// Turns fingers into remote events (the gesture table in docs/remote-desktop/README.md):
///
///   tap / double tap       click / double click      drag          move the pointer
///   long press             right click               hold + drag   drag with the left button
///   two-finger tap         right click               two-finger swipe  scroll
///   pinch                  zoom the picture here
///
/// It works from raw pointers, not gesture recognisers, so a single tap never waits to see whether a second follows.
class GestureInterpreter {
  GestureInterpreter({
    required this.emit,
    required this.mode,
    required this.view,
    this.setView,
    this.dragLock,
    this.onHold,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  static const slop = 9.0;
  static const holdFor = Duration(milliseconds: 550);
  static const doubleTapWithin = Duration(milliseconds: 280);
  static const doubleTapSlop = 32.0;
  static const sendEvery = Duration(milliseconds: 25);
  static const wheelPerPixel = 3.0;
  static const padSpeed = 1.4;

  final void Function(RemoteEvent) emit;
  final PointerMode Function() mode;
  final ViewTransform Function() view;

  /// Null on the touchpad, which has nothing to zoom.
  final void Function(ViewTransform)? setView;
  final bool Function()? dragLock;
  final VoidCallback? onHold;
  final DateTime Function() _now;

  final _points = <int, Offset>{};
  _Phase _phase = _Phase.idle;
  Offset _start = Offset.zero, _last = Offset.zero, _centre = Offset.zero, _firstCentre = Offset.zero;
  double _span = 0, _firstSpan = 0;
  Timer? _hold;
  DateTime _startedAt = DateTime(0), _sentAt = DateTime(0), _tapAt = DateTime(0);
  Offset? _tapPoint, _tapTarget;
  Offset _wheel = Offset.zero, _relative = Offset.zero;

  /// Mouse mode aims with the finger; the touchpad moves the pointer from where it is.
  bool get _aimed => mode() != PointerMode.touchpad;
  bool get _canDrag => mode() == PointerMode.mouse || mode() == PointerMode.touchpad;

  Offset? _target(Offset local) => _aimed ? view().toScreen(local) : null;

  void down(int pointer, Offset p) {
    _points[pointer] = p;
    if (_points.length == 1) {
      _phase = _Phase.pending;
      _start = _last = p;
      _startedAt = _now();
      _wheel = _relative = Offset.zero;
      _hold?.cancel();
      if (_canDrag && !(dragLock?.call() ?? false)) _hold = Timer(holdFor, _held);
    } else if (_points.length == 2 && (_phase == _Phase.pending || _phase == _Phase.moving || _phase == _Phase.holding)) {
      _hold?.cancel();
      final v = _points.values.toList();
      _centre = _firstCentre = (v[0] + v[1]) / 2;
      _span = _firstSpan = (v[0] - v[1]).distance;
      // a second finger that comes late is not a two-finger tap
      _phase = _Phase.two;
      _startedAt = _now();
    }
  }

  void _held() {
    if (_phase != _Phase.pending) return;
    _phase = _Phase.holding;
    onHold?.call();
  }

  void move(int pointer, Offset p) {
    if (!_points.containsKey(pointer)) return;
    _points[pointer] = p;
    if (_points.length >= 2) {
      _twoFingers();
      return;
    }
    final delta = p - _last;
    switch (_phase) {
      case _Phase.pending:
        if ((p - _start).distance < slop) return;
        _hold?.cancel();
        _phase = _Phase.moving;
        _drag(p, p - _start);
      case _Phase.holding:
        if ((p - _start).distance < slop) return;
        final at = _target(_start);
        emit(RemoteEvent.down(x: at?.dx, y: at?.dy));
        _phase = _Phase.dragging;
        _drag(p, p - _start);
      case _Phase.moving:
      case _Phase.dragging:
        _drag(p, delta);
      default:
        return;
    }
    _last = p;
  }

  void _drag(Offset p, Offset delta) {
    switch (mode()) {
      case PointerMode.pan:
        setView?.call(view().movedBy(delta));
      case PointerMode.scroll:
        _scroll(delta, p);
      case PointerMode.mouse:
        if (!_due()) return;
        _move(p);
      case PointerMode.touchpad:
        final r = view().rect;
        if (r.isEmpty) return;
        _relative += Offset(delta.dx / r.width, delta.dy / r.height) * padSpeed;
        if (!_due()) return;
        emit(RemoteEvent.moveBy(_relative.dx, _relative.dy));
        _relative = Offset.zero;
    }
  }

  void _move(Offset p) {
    final t = view().toScreen(p);
    emit(RemoteEvent.move(t.dx, t.dy));
  }

  bool _due() {
    final now = _now();
    if (now.difference(_sentAt) < sendEvery) return false;
    _sentAt = now;
    return true;
  }

  void _scroll(Offset delta, Offset at) {
    _wheel += delta;
    if (_due()) _sendWheel(at);
  }

  void _sendWheel(Offset at) {
    // the content follows the finger: down shows what is above, right shows what is to the left
    final dx = (-_wheel.dx * wheelPerPixel).round(), dy = (_wheel.dy * wheelPerPixel).round();
    _wheel = Offset.zero;
    if (dx == 0 && dy == 0) return;
    final t = _target(at);
    emit(RemoteEvent.scroll(dx: dx, dy: dy, x: t?.dx, y: t?.dy));
  }

  void _twoFingers() {
    if (_phase != _Phase.two && _phase != _Phase.scrolling && _phase != _Phase.zooming) return;
    final v = _points.values.toList();
    final centre = (v[0] + v[1]) / 2;
    final span = (v[0] - v[1]).distance;
    if (_phase == _Phase.two) {
      final moved = (centre - _firstCentre).distance, spread = (span - _firstSpan).abs();
      // the fingers report one after the other, so wait for enough movement before deciding
      if (math.max(moved, spread) < slop * 1.6) return;
      _phase = setView != null && spread > moved * 1.2 ? _Phase.zooming : _Phase.scrolling;
      _centre = _firstCentre;
      _span = _firstSpan;
    }
    if (_phase == _Phase.zooming) {
      if (_span > 0) setView?.call(view().zoomed(span / _span, _centre, centre));
    } else {
      _scroll(centre - _centre, _firstCentre);
    }
    _centre = centre;
    _span = span;
  }

  void up(int pointer, Offset p) {
    if (_points.remove(pointer) == null) return;
    _hold?.cancel();
    switch (_phase) {
      case _Phase.two:
        if (_now().difference(_startedAt) < holdFor) {
          final t = _target(_firstCentre);
          emit(RemoteEvent.rightClick(x: t?.dx, y: t?.dy));
        }
      case _Phase.scrolling:
        _sendWheel(_firstCentre);
      case _Phase.holding:
        final t = _target(_start);
        emit(RemoteEvent.rightClick(x: t?.dx, y: t?.dy));
      case _Phase.dragging:
        if (_relative != Offset.zero) emit(RemoteEvent.moveBy(_relative.dx, _relative.dy));
        final t = _target(p);
        emit(RemoteEvent.up(x: t?.dx, y: t?.dy));
      case _Phase.moving:
        if (mode() == PointerMode.mouse) _move(p); // where the finger left, not where the last send was
        if (mode() == PointerMode.scroll) _sendWheel(p);
        if (_relative != Offset.zero) emit(RemoteEvent.moveBy(_relative.dx, _relative.dy));
      case _Phase.pending:
        _tap(p);
      default:
        break;
    }
    _relative = Offset.zero;
    _phase = _points.isEmpty ? _Phase.idle : _Phase.done;
  }

  void _tap(Offset p) {
    if (mode() == PointerMode.pan || (dragLock?.call() ?? false)) return;
    final now = _now();
    final before = _tapPoint;
    if (before != null && now.difference(_tapAt) <= doubleTapWithin && (p - before).distance <= doubleTapSlop) {
      // at exactly the first click's place, or the OS does not see a double click
      emit(RemoteEvent.doubleClick(x: _tapTarget?.dx, y: _tapTarget?.dy, afterClick: true));
      _tapPoint = null;
      return;
    }
    final t = _target(p);
    emit(RemoteEvent.click(x: t?.dx, y: t?.dy));
    _tapPoint = p;
    _tapTarget = t;
    _tapAt = now;
  }

  void cancel() {
    _hold?.cancel();
    if (_phase == _Phase.dragging) emit(RemoteEvent.up());
    _points.clear();
    _phase = _Phase.idle;
  }

  void dispose() => cancel();
}
