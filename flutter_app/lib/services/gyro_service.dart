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

  double sensitivity = 1.0;

  StreamSubscription<GyroscopeEvent>? _sub;
  DateTime _lastEmit = DateTime.fromMillisecondsSinceEpoch(0);

  final _controller = StreamController<(int dx, int dy)>.broadcast();

  /// Stream of (dx, dy) cursor deltas at ~60 Hz.
  Stream<(int dx, int dy)> get deltas => _controller.stream;

  void start() {
    _sub ??= gyroscopeEventStream(
      samplingPeriod: const Duration(milliseconds: 16),
    ).listen(_onEvent);
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
  }

  void _onEvent(GyroscopeEvent event) {
    final now = DateTime.now();
    if (now.difference(_lastEmit) < _throttle) return;
    _lastEmit = now;

    // Gyro axes (per spec):
    //   event.y positive → cursor LEFT  (dx negative)
    //   event.y negative → cursor RIGHT (dx positive)
    //   event.x positive → cursor UP    (dy negative)
    //   event.x negative → cursor DOWN  (dy positive)
    //   event.z → discarded
    final scale = _baseScale * sensitivity;
    final dx = (-event.y * scale).round();
    final dy = (-event.x * scale).round();

    if (dx != 0 || dy != 0) {
      _controller.add((dx, dy));
    }
  }

  void dispose() {
    stop();
    _controller.close();
  }
}
