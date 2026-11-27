import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:remote_touchpad/models/rtp_link.dart';
import 'package:remote_touchpad/screens/qr_scan_screen.dart';

const _valid = 'rtp://192.168.1.10:5000?pin=482913&name=PC';
const _validLink = RtpLink(
  host: '192.168.1.10',
  port: 5000,
  pin: '482913',
  name: 'PC',
);

void main() {
  late List<RtpLink?> results;
  late void Function(String) feed;

  setUp(() => results = []);

  /// Stands in for the camera: each button feeds the screen a code. The
  /// "twice" button delivers the same code on two consecutive "frames".
  Widget fakeScanner(
    BuildContext context,
    void Function(String) onCode,
    Widget overlay,
  ) {
    feed = onCode;
    final buttons = Column(
      children: [
        TextButton(onPressed: () => onCode(_valid), child: const Text('valid')),
        TextButton(
          onPressed: () {
            onCode(_valid);
            onCode(_valid);
          },
          child: const Text('twice'),
        ),
        TextButton(
          onPressed: () => onCode('https://example.com'),
          child: const Text('foreign'),
        ),
      ],
    );
    return Stack(children: [buttons, overlay]);
  }

  Widget host() => MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () async {
              results.add(
                await showQrScanner(context, scannerBuilder: fakeScanner),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(QrScanScreen), findsOneWidget);
  }

  testWidgets('a valid code pops with the link', (tester) async {
    await open(tester);
    await tester.tap(find.text('valid'));
    await tester.pumpAndSettle();
    expect(results, [_validLink]);
    expect(find.byType(QrScanScreen), findsNothing);
  });

  testWidgets('the same code twice pops once', (tester) async {
    await open(tester);
    await tester.tap(find.text('twice'));
    await tester.pumpAndSettle();
    expect(results, [_validLink]);
    // A second pop would have removed the host route too.
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('a foreign code shows the hint and keeps scanning', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('foreign'));
    await tester.pump();
    expect(find.text('Not a Remote Touchpad code'), findsOneWidget);
    expect(find.byType(QrScanScreen), findsOneWidget);
    expect(results, isEmpty);

    await tester.tap(find.text('valid'));
    await tester.pumpAndSettle();
    expect(results, [_validLink]);
  });

  testWidgets('the hint fades back after 2 s', (tester) async {
    await open(tester);
    await tester.tap(find.text('foreign'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Not a Remote Touchpad code'), findsNothing);
    expect(
      find.text("Point at the QR code on your PC's Remote Touchpad window"),
      findsOneWidget,
    );
  });

  testWidgets('a code during the exit animation after Back is ignored', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byTooltip('Back'));
    await tester.pump(); // the route is popping but still mounted
    feed(_valid);
    await tester.pumpAndSettle();
    expect(results, [null]);
    // A second pop would have removed the host route too.
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('Back closes with null', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(results, [null]);
  });

  testWidgets('a camera error is not drawn under the scanning overlay', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: QrScanScreen(
          // Like MobileScanner's errorBuilder: shows the error, and never
          // the overlay it was handed.
          scannerBuilder: (context, onCode, overlay) => ScanErrorView(
            code: MobileScannerErrorCode.permissionDenied,
            onBack: () {},
          ),
        ),
      ),
    );
    expect(
      find.text(scanErrorMessage(MobileScannerErrorCode.permissionDenied)),
      findsOneWidget,
    );
    expect(
      find.text("Point at the QR code on your PC's Remote Touchpad window"),
      findsNothing,
    );
    expect(find.byTooltip('Back'), findsOneWidget);
  });

  testWidgets('the error view shows the reason and a Back button', (
    tester,
  ) async {
    var popped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ScanErrorView(
              code: MobileScannerErrorCode.permissionDenied,
              onBack: () => popped = true,
            ),
          ),
        ),
      ),
    );
    expect(
      find.text(scanErrorMessage(MobileScannerErrorCode.permissionDenied)),
      findsOneWidget,
    );
    await tester.tap(find.text('Back'));
    expect(popped, isTrue);
  });

  test('scanErrorMessage', () {
    final denied = scanErrorMessage(MobileScannerErrorCode.permissionDenied);
    expect(denied, contains('camera'));
    expect(denied, contains('Settings'));
    expect(
      scanErrorMessage(MobileScannerErrorCode.unsupported),
      contains("can't scan"),
    );
    expect(
      scanErrorMessage(MobileScannerErrorCode.genericError),
      contains('camera'),
    );
  });
}
