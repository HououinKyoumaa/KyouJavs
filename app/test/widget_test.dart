import 'package:flutter_test/flutter_test.dart';
import 'package:kyoucodej/main.dart';

void main() {
  testWidgets('KyouCodeJ renders 4 tabs', (WidgetTester tester) async {
    await tester.pumpWidget(const KyouCodeJApp());
    expect(find.text('KyouCodeJ'), findsWidgets);
    expect(find.text('Inicio'), findsOneWidget);
    expect(find.text('Buscar'), findsOneWidget);
    expect(find.text('Mi lista'), findsWidgets);
    expect(find.text('Ajustes'), findsWidgets);
  });
}
