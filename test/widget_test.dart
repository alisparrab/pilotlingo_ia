import 'package:flutter_test/flutter_test.dart';
import 'package:pilotlingo_ia/main.dart';

void main() {
  testWidgets('LingoPilotApp carga correctamente', (WidgetTester tester) async {
    await tester.pumpWidget(const LingoPilotApp());
    expect(find.text('LingoPilot IA'), findsOneWidget);
  });
}