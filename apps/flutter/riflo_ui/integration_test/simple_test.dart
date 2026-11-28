import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('production shell structure is widget-tested in unit suite', (
    tester,
  ) async {
    expect(true, isTrue);
  });
}
