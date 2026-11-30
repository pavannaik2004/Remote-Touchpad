import 'dart:async';
import 'package:sensors_plus/sensors_plus.dart';

/// Wraps the device gyroscope and maps rotation events to (dx, dy) cursor deltas.
///
/// The gyroscope reports angular velocity in rad/s.
/// We scale by [sensitivity] and a factor that maps a comfortable wrist rotation rate
/// to a reasonable pixel-per-frame cursor delta.
class GyroService {
  static const double _baseScale =
      8.0; // pixels per rad/s per frame at sensitivity=1
  static const Duration _throttle = Duration(milliseconds: 16); // ~60 Hz

  double sensitivity = 1.5;

  /// Set to true when the device is held in landscape so the axes are remapped.
  bool isLandscape = false;

  StreamSubscription<GyroscopeEvent>? _sub;
  DateTime _lastEmit = DateTime.fromMillisecondsSinceEpoch(0);

  final _controller = StreamController<(int dx, int dy)>.broadcast();

  /// Stream of (dx, dy) cursor deltas at ~60 Hz.
  Stream<(int dx, int dy)> get deltas => _controller.stream;

  void start() {
    _sub ??= gyroscopeEventStream(
      samplingPeriod: const Duration(milliseconds: 16),
    ).listen(_onEvent, onError: (Object _) {}); // no gyroscope: stay still
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
  }

  void _onEvent(GyroscopeEvent event) {
    final now = DateTime.now();
    if (now.difference(_lastEmit) < _throttle) return;
    _lastEmit = now;

    final scale = _baseScale * sensitivity;
    int dx, dy;

    if (isLandscape) {
      // Landscape mapping (phone rotated 90°):
      //   event.x positive → cursor LEFT  (dx negative)
      //   event.x negative → cursor RIGHT (dx positive)
      //   event.y positive → cursor DOWN  (dy positive)
      //   event.y negative → cursor UP    (dy negative)
      dx = (-event.x * scale).round();
      dy = (event.y * scale).round();
    } else {
      // Portrait mapping:
      //   event.y positive → cursor LEFT  (dx negative)
      //   event.y negative → cursor RIGHT (dx positive)
      //   event.x positive → cursor UP    (dy negative)
      //   event.x negative → cursor DOWN  (dy positive)
      dx = (-event.y * scale).round();
      dy = (-event.x * scale).round();
    }

    if (dx != 0 || dy != 0) {
      _controller.add((dx, dy));
    }
  }

  void dispose() {
    stop();
    _controller.close();
  }
}
