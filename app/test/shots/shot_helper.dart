// Shared helper: draws a screen to a PNG file so the look can be checked by eye.
//
// Use from a test file:
//   void main() => shotGroup(() {
//     testWidgets('tasks dark', (t) => shotScreen(t, 'tasks-dark', dark: true, screen: const TasksScreen()));
//   });
// Run: WREN_SHOTS=/some/folder flutter test test/shots/<file>
// Without WREN_SHOTS the tests in the group are skipped.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/widgets/surfaces.dart';

final String? shotsDir = Platform.environment['WREN_SHOTS'];

Future<void> loadShotFonts() async {
  final sf = File('/System/Library/Fonts/SFNS.ttf');
  if (sf.existsSync()) {
    final bytes = sf.readAsBytesSync();
    await (FontLoader('.AppleSystemUIFont')..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
  }
  for (final style in ['Fill', 'Bold']) {
    await (FontLoader('Phosphor$style')..addFont(rootBundle.load('assets/fonts/Phosphor/Phosphor-$style.ttf'))).load();
  }
}

/// Wraps tests so they only run when WREN_SHOTS is set, with fonts loaded.
void shotGroup(void Function() body) {
  if (shotsDir == null) {
    test('screenshots are off (set WREN_SHOTS to a folder to turn them on)', () {});
    return;
  }
  setUpAll(loadShotFonts);
  body();
}

/// Draws [screen] beside the real sidebar, like in the app, and saves a PNG.
///
/// [section] picks which sidebar row is shown as selected. [act] runs after
/// the first settle (tap things, type...), then the picture is taken.
/// With [bare] the screen fills the whole window (no sidebar), for sign-in.
Future<void> shotScreen(
  WidgetTester tester,
  String name, {
  required bool dark,
  required Widget screen,
  Section section = Section.messenger,
  List<Override> overrides = const [],
  Size size = const Size(1440, 900),
  bool bare = false,
  Future<void> Function(WidgetTester tester)? act,
}) async {
  final key = GlobalKey();
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = size * 2;
  addTearDown(tester.view.reset);
  debugDisableShadows = false;

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        themeModeProvider.overrideWith(() => Val(dark ? ThemeMode.dark : ThemeMode.light)),
        sectionProvider.overrideWith(() => Val(section)),
        fakeTrafficLightsProvider.overrideWith(() => Val(true)),
        ...overrides,
      ],
      child: RepaintBoundary(
        key: key,
        child: WrenApp(
          home: Scaffold(
            body: WindowGround(
              child: bare ? screen : Row(children: [const Sidebar(), Expanded(child: screen)]),
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (act != null) {
    await act(tester);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  File('$shotsDir/$name.png')
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes!);

  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
  debugDisableShadows = true;
}
