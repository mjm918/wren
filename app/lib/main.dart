import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:window_manager/window_manager.dart';

import 'app_overrides.dart';
import 'platform/platform_info.dart' show initWindowChrome;
import 'platform/window_buttons.dart';
import 'features/meetings/leave_call.dart';
import 'features/search/demo_search_index.dart';
import 'features/signin/signin_controller.dart';
import 'features/signin/signin_screen.dart';
import 'shell/app_shell.dart';
import 'src/rust/frb_generated.dart';
import 'state/app_state.dart';
import 'theme/tokens.dart';
import 'updates/updates.dart';
import 'widgets/surfaces.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  await windowManager.ensureInitialized();
  await initWindowChrome();

  // On the Mac the window itself is set up in MainFlutterWindow.swift.
  if (!Platform.isMacOS) {
    const options = WindowOptions(
      size: Size(1440, 900),
      minimumSize: Size(1080, 680),
      center: true,
      titleBarStyle: TitleBarStyle.hidden,
      title: 'Wren',
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }

  // `--dart-define=WREN_DEMO=true` runs on sample data with no server.
  const demo = bool.fromEnvironment('WREN_DEMO');
  // The sample data comes with its own search over the sample chats and docs.
  runApp(WrenRoot(overrides: [...await appOverrides(demo: demo), if (demo) ...demoSearch()]));
}

/// The app with its state. Signing out starts the state from zero.
class WrenRoot extends StatefulWidget {
  const WrenRoot({super.key, required this.overrides});
  final List<Override> overrides;

  @override
  State<WrenRoot> createState() => _WrenRootState();
}

class _WrenRootState extends State<WrenRoot> {
  int _round = 0;

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      key: ValueKey(_round),
      overrides: [
        ...widget.overrides,
        appRestartProvider.overrideWithValue(() {
          if (mounted) setState(() => _round++);
        }),
      ],
      child: const WrenApp(),
    );
  }
}

class WrenApp extends ConsumerWidget {
  const WrenApp({super.key, this.home});

  /// Tests pass a screen here. The app itself shows sign-in or the shell.
  final Widget? home;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      title: 'Wren',
      navigatorKey: appNavigator,
      debugShowCheckedModeBanner: false,
      theme: wrenTheme(dark: false),
      darkTheme: wrenTheme(dark: true),
      themeMode: ref.watch(themeModeProvider),
      themeAnimationDuration: const Duration(milliseconds: 280),
      builder: (context, child) => WindowFrame(child: child ?? const SizedBox.shrink()),
      home: home ?? const _Root(),
    );
  }
}

/// Sign-in until someone is signed in, then the app.
/// At start it first tries to bring back the last session of this device.
class _Root extends ConsumerStatefulWidget {
  const _Root();

  @override
  ConsumerState<_Root> createState() => _RootState();
}

class _RootState extends ConsumerState<_Root> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    try {
      final account = await ref.read(authBackendProvider).restore();
      if (mounted && account != null) ref.read(sessionProvider.notifier).set(account);
    } on Object {
      // No saved session, or it could not be read: show sign-in.
    }
    if (mounted) setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) {
    // Look for new versions from the start, signed in or not.
    ref.listen(updateProvider, (_, _) {});
    if (!_ready) return const Scaffold(body: WindowGround(child: SizedBox.expand()));
    final signedIn = ref.watch(sessionProvider) != null;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 420),
      switchInCurve: WMotion.easeOut,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: ScaleTransition(scale: Tween(begin: .985, end: 1.0).animate(a), child: child),
      ),
      child: signedIn ? const AppShell(key: ValueKey('app')) : const SignInScreen(key: ValueKey('signin')),
    );
  }
}
