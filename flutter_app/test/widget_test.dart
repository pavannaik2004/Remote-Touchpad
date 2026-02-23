import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/main.dart';

void main() {
  testWidgets('App launches smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const RemoteTouchpadApp());
    expect(find.text('Remote\nTouchpad'), findsOneWidget);
  });
}
