import 'package:flutter_test/flutter_test.dart';
import 'package:kuber_flutter_mobile_app/main.dart';

void main() {
  testWidgets('Kuber app smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const KuberApp());
    expect(find.text('Kuber'), findsOneWidget);
  });
}
