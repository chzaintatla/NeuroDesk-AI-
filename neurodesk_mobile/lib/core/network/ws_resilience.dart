import 'dart:collection';
import 'dart:math';

/// Remembers the ids of the last events handled, so an event delivered twice (a resend after a reconnect)
/// is acted on once.
class SeenEvents {
  final int capacity;
  final _order = Queue<String>();
  final _ids = <String>{};
  SeenEvents({this.capacity = 500});

  /// true the first time [id] is seen; false for a repeat. Events without an id always count as new.
  bool firstTime(String? id) {
    if (id == null || id.isEmpty) return true;
    if (!_ids.add(id)) return false;
    _order.add(id);
    if (_order.length > capacity) _ids.remove(_order.removeFirst());
    return true;
  }
}

/// Wait before the next reconnect attempt: 2 s, 4 s, 8 s … up to a minute, with jitter so many clients
/// do not all hit the server at the same moment after an outage. [reset] once the server answers again.
class Backoff {
  final Duration first;
  final Duration max;
  final Random _random;
  int _attempt = 0;
  Backoff({this.first = const Duration(seconds: 2), this.max = const Duration(seconds: 60), Random? random}) : _random = random ?? Random();

  Duration next() {
    final base = first.inMilliseconds * (1 << min(_attempt, 10));
    _attempt++;
    final capped = min(base, max.inMilliseconds);
    return Duration(milliseconds: (capped * (0.75 + _random.nextDouble() * 0.5)).round().clamp(0, max.inMilliseconds));
  }

  void reset() => _attempt = 0;
}
