// Guards a fix in our copy of flutter_riverpod (third_party/flutter_riverpod,
// see its PATCH.md). With the published 3.3.2 this test fails with
// "setState() or markNeedsBuild() called during build": a provider that has
// to be worked out again while a widget starts to watch it tells other
// providers, and the library asks for a rebuild in the middle of the build.
// In the app this happened on every sign-out followed by a sign-in.
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/state/app_state.dart';

final s = value<int?>(null);
final a = Provider<String>((ref) => 'a${ref.watch(s)}');
final b = Provider<String>((ref) => 'b-${ref.watch(a)}');
final c = StreamProvider<String>((ref) => Stream.value('c-${ref.watch(a)}'));

class Shell extends ConsumerWidget {
  const Shell({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final x = ref.watch(a);
    final y = ref.watch(b);
    final z = ref.watch(c).value;
    return Text('$x $y $z', textDirection: TextDirection.ltr);
  }
}

class Root extends ConsumerWidget {
  const Root({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref.watch(s) == null ? const SizedBox() : const Shell();
}

void main() {
  testWidgets('Signing out and in again does not ask for a rebuild in the middle of a build', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: Root()));
    final container = ProviderScope.containerOf(tester.element(find.byType(Root)));
    container.read(s.notifier).set(1);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('a1 b-a1'), findsOneWidget);
    container.read(s.notifier).set(null);
    await tester.pump();
    await tester.pump();
    container.read(s.notifier).set(2);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('a2 b-a2'), findsOneWidget);
  });
}
