import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/main.dart';
import 'package:riflo_ui/src/rust/frb_generated.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());
  testWidgets('Spike app boots', (WidgetTester tester) async {
    await tester.pumpWidget(const RifloSpikeApp());
    await tester.pump();
    expect(find.text('Riflo Faz 2 Spike'), findsOneWidget);
  });
}
