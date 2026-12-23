// Shared by the tests that run the real app against real servers.
import 'package:wren/src/rust/api/vault.dart' as rust_vault;
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:window_manager/window_manager.dart';
import 'package:wren/backend/core_streams.dart';
import 'package:wren/src/rust/frb_generated.dart';

bool _started0 = false;

/// Starts the Rust core's bridge and sizes the window. Safe to call from
/// every test file: it runs once per app start.
Future<void> startRealApp() async {
  if (_started0) return;
  _started0 = true;
  WidgetsBinding.instance.addObserver(_KeepDrawing());
  _KeepDrawing.fix(WidgetsBinding.instance.lifecycleState);
  await RustLib.init();
  await windowManager.ensureInitialized();
  await windowManager.setSize(const Size(1280, 800));
}

/// macOS tells the app it is hidden when its window is covered or on another
/// desktop (someone working in a full-screen app is enough), and Flutter then
/// stops drawing. A test waiting for the next frame would hang for good. So
/// during these tests a hidden app is told it is only "not in front", which
/// keeps frames coming.
class _KeepDrawing with WidgetsBindingObserver {
  static void fix(AppLifecycleState? state) {
    final next = switch (state) {
      AppLifecycleState.paused => AppLifecycleState.hidden,
      AppLifecycleState.hidden => AppLifecycleState.inactive,
      _ => null,
    };
    if (next == null) return;
    scheduleMicrotask(() {
      if (WidgetsBinding.instance.lifecycleState == state) WidgetsBinding.instance.handleAppLifecycleStateChanged(next);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => fix(state);
}

const server = String.fromEnvironment('WREN_TEST_SERVER', defaultValue: 'localhost:8008');
// The sign-up code of the local test server (server/compose.dev.yml).
const signUpCode = String.fromEnvironment('WREN_TEST_CODE', defaultValue: 'wren-dev-token');

/// Deletes a test's data folder. The core may still be closing its own files
/// for a moment, so a first failure is tried again and then let go: a left
/// over temporary folder must not fail a test.
Future<void> removeFolder(Directory folder) async {
  // Each app folder has a vault with a key in the system keychain. Take the
  // keys out too, so tests leave nothing in the person's keychain.
  if (folder.existsSync()) {
    for (final f in folder.listSync(recursive: true).whereType<File>()) {
      if (f.uri.pathSegments.last != 'vault.bin') continue;
      try {
        await rust_vault.vaultForget(dir: f.parent.path).timeout(const Duration(seconds: 10));
      } on Object catch (e) {
        debugPrint('Could not remove the test vault in ${f.parent.path}: $e');
      }
    }
  }
  for (var i = 0; i < 3; i++) {
    try {
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }
}

final _started = Stopwatch()..start();

/// Says in the log which step the test is on, and when.
void step(String what) => debugPrint('STEP ${(_started.elapsedMilliseconds / 1000).toStringAsFixed(1)}s  $what');

Future<void> settle(WidgetTester tester, [int ms = 300]) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Pumps until [what] is on screen. Fails with [why] after [seconds].
Future<void> waitFor(WidgetTester tester, Finder what, {int seconds = 30, String? why}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (what.evaluate().isNotEmpty) {
      // Let cross-fades finish, so there is one of everything to tap.
      await settle(tester, 700);
      return;
    }
  }
  final onScreen = [
    for (final e in find.byType(Text).evaluate())
      if ((e.widget as Text).data case final String d when d.trim().isNotEmpty) d,
  ];
  fail('Waited $seconds s for ${why ?? what.toString()}. On screen: ${onScreen.take(90).map((t) => t.replaceAll('\n', ' / ')).join(' | ')}');
}

/// Waits until [s] gives a value that passes [ok].
Future<T> until<T>(Stream<T> s, bool Function(T) ok, {int seconds = 40, required String why}) =>
    s.quick.firstWhere(ok).timeout(Duration(seconds: seconds), onTimeout: () => fail('Waited $seconds s for $why'));

/// Leaves the call that is on: the button, then yes to the question.
Future<void> leaveCall(WidgetTester tester) async {
  await tester.tap(find.text('Leave'));
  await settle(tester, 700);
  final yes = find.text('End meeting').evaluate().isNotEmpty ? find.text('End meeting') : find.text('Leave meeting');
  await waitFor(tester, yes, why: 'the question before leaving');
  await tester.tap(yes);
}
