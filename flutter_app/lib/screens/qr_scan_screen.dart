import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../models/rtp_link.dart';

/// Builds the camera view; calls `onCode` with the raw text of every code it
/// sees, and draws `overlay` (scrim + hint) over the live preview only, never
/// over a camera error. Tests pass a stand-in so no camera is needed.
typedef ScannerBuilder =
    Widget Function(
      BuildContext context,
      void Function(String raw) onCode,
      Widget overlay,
    );

/// Opens the scanner. Completes with the first valid connect code, or null
/// when the user goes back.
Future<RtpLink?> showQrScanner(
  BuildContext context, {
  ScannerBuilder? scannerBuilder,
}) {
  return Navigator.of(context).push<RtpLink>(
    MaterialPageRoute(
      builder: (_) => QrScanScreen(scannerBuilder: scannerBuilder),
    ),
  );
}

/// What to tell the user when the camera can't start.
String scanErrorMessage(MobileScannerErrorCode code) {
  switch (code) {
    case MobileScannerErrorCode.permissionDenied:
      return 'Remote Touchpad needs the camera to scan the code. Allow it in '
          'Settings › Apps › Remote Touchpad › Permissions, or go back and '
          'type the address.';
    case MobileScannerErrorCode.unsupported:
      return "This phone can't scan codes. Go back and type the address "
          'shown on your PC.';
    default:
      return 'The camera could not start. Go back and try again, or type '
          'the address shown on your PC.';
  }
}

const String _hint = "Point at the QR code on your PC's Remote Touchpad window";
const String _foreign = 'Not a Remote Touchpad code';
const double _windowSize = 240;

class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key, this.scannerBuilder});

  final ScannerBuilder? scannerBuilder;

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  // The camera reports the same code on many consecutive frames; only the
  // first valid one may pop, or a second pop would close the screen below.
  bool _done = false;
  bool _showForeign = false;
  Timer? _foreignTimer;

  void _onCode(String raw) {
    // After Back (button, gesture or error view) the route keeps the camera
    // running through its exit animation; a pop from here would then close
    // the screen underneath instead.
    if (_done || !mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    final link = RtpLink.parse(raw);
    if (link == null) {
      _foreignTimer?.cancel();
      _foreignTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _showForeign = false);
      });
      if (!_showForeign) setState(() => _showForeign = true);
      return;
    }
    _done = true;
    Navigator.of(context).pop(link);
  }

  Widget _camera(
    BuildContext context,
    void Function(String) onCode,
    Widget overlay,
  ) {
    // The widget owns its controller, so it pauses and resumes the camera
    // with the app lifecycle by itself. It calls overlayBuilder only while
    // the preview is live, so errors are never drawn under the scrim.
    return MobileScanner(
      overlayBuilder: (_, _) => overlay,
      onDetect: (capture) {
        for (final barcode in capture.barcodes) {
          final raw = barcode.rawValue;
          if (raw != null) onCode(raw);
        }
      },
      errorBuilder: (context, error) => ScanErrorView(
        code: error.errorCode,
        onBack: () => Navigator.of(context).pop(),
      ),
    );
  }

  @override
  void dispose() {
    _foreignTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final builder = widget.scannerBuilder ?? _camera;
    final overlay = SizedBox.expand(
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            const CustomPaint(painter: _ScrimPainter()),
            Align(
              alignment: const Alignment(0, 0.62),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 40),
                child: Text(
                  _showForeign ? _foreign : _hint,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _showForeign ? Colors.redAccent : Colors.white70,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          builder(context, _onCode, overlay),
          SafeArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown in place of the camera when it can't start.
class ScanErrorView extends StatelessWidget {
  const ScanErrorView({super.key, required this.code, required this.onBack});

  final MobileScannerErrorCode code;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.no_photography, color: Colors.white38, size: 40),
              const SizedBox(height: 16),
              Text(
                scanErrorMessage(code),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 14),
              ),
              const SizedBox(height: 20),
              OutlinedButton(onPressed: onBack, child: const Text('Back')),
            ],
          ),
        ),
      ),
    );
  }
}

/// Darkens everything but a rounded square in the middle, where the code
/// should go.
class _ScrimPainter extends CustomPainter {
  const _ScrimPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final window = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: size.center(Offset.zero),
        width: _windowSize,
        height: _windowSize,
      ),
      const Radius.circular(16),
    );
    final scrim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(window);
    canvas.drawPath(scrim, Paint()..color = const Color(0x99000000));
    canvas.drawRRect(
      window,
      Paint()
        ..color = Colors.white70
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_ScrimPainter oldDelegate) => false;
}
