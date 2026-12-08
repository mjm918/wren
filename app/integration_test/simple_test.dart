import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/main.dart';
import 'package:wren/src/rust/api/simple.dart';
import 'package:wren/src/rust/frb_generated.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());

  testWidgets('The app starts and the Rust core answers', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: WrenApp()));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Join your team'), findsOneWidget);
    expect(greet(name: 'Wren'), 'Hello, Wren!');
  });
}
