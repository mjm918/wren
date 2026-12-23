// The guest parts of a call, drawn to PNG files. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/guests_shots_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/guest_door.dart';
import 'package:wren/features/meetings/guests_state.dart';
import 'package:wren/features/meetings/guests_ui.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import '../fakes/fake_guest_door.dart';
import 'shot_helper.dart';

Future<void> _wait(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() => shotGroup(() {
  final now = DateTime(2026, 12, 7, 11, 12, 41);
  const sam = CallParticipant(id: 'guest:g1', name: 'Sam Lee', guest: true, micOn: true);
  const mei = CallParticipant(id: 'mei', name: 'Mei Tanaka', micOn: true);

  /// The whole window, in a call of the meeting "Launch plan".
  Future<void> shot(
    WidgetTester t,
    String name, {
    required bool dark,
    Section section = Section.meetings,
    Size size = const Size(1440, 900),
    List<CallParticipant> others = const [],
    List<Guest> waiting = const [],
    bool link = true,
    Future<void> Function(ProviderContainer app)? act,
  }) async {
    final key = GlobalKey();
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = size * 2;
    addTearDown(t.view.reset);
    debugDisableShadows = false;
    final door = FakeGuestDoor();
    final session = KeyedSession(now);
    final meetings = DemoMeetingsRepository(now: () => now);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          clockProvider.overrideWithValue(() => now),
          callConnectorProvider.overrideWithValue(KeyedConnector(session)),
          meetingsRepositoryProvider.overrideWithValue(meetings),
          guestDoorProvider.overrideWithValue((roomId) => door),
          sectionProvider.overrideWith(() => Val(section)),
          themeModeProvider.overrideWith(() => Val(dark ? ThemeMode.dark : ThemeMode.light)),
        ],
        child: RepaintBoundary(
          key: key,
          child: const WrenApp(home: AppShell()),
        ),
      ),
    );
    await _wait(t, 1000);
    final app = ProviderScope.containerOf(t.element(find.byType(AppShell)));
    final made = await meetings.startInstant('Launch plan');
    await app.read(activeCallProvider.notifier).join(made.target, meeting: made);
    await _wait(t, 600);
    if (link) await app.read(callGuestsProvider.notifier).linkToShare();
    others.forEach(session.add);
    if (waiting.isNotEmpty) door.knock(waiting);
    await _wait(t, 600);
    await act?.call(app);
    await _wait(t, 1200);
    final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final image = await box.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$shotsDir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
    debugDisableShadows = true;
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  }

  for (final dark in [false, true]) {
    final look = dark ? 'dark' : 'light';
    testWidgets('invite $look', (t) => shot(t, 'guests-invite-$look', dark: dark, act: (_) => t.tap(find.text('Invite'))));
    testWidgets(
      'knock $look',
      (t) => shot(
        t,
        'guests-knock-$look',
        dark: dark,
        others: const [mei],
        waiting: const [
          Guest(id: 'g1', name: 'Sam Lee'),
          Guest(id: 'g2', name: 'Ann Berg'),
        ],
      ),
    );
    testWidgets(
      'people $look',
      (t) => shot(
        t,
        'guests-people-$look',
        dark: dark,
        others: const [mei, sam],
        act: (app) async {
          app.read(callNotesTabProvider.notifier).set(2);
          await _wait(t, 900);
          await t.tap(find.byTooltip('Take Sam Lee out of the call'));
        },
      ),
    );
  }
  testWidgets(
    'knock elsewhere',
    (t) => shot(
      t,
      'guests-knock-tasks',
      dark: false,
      section: Section.tasks,
      others: const [mei],
      waiting: const [Guest(id: 'g1', name: 'Sam Lee')],
    ),
  );
  testWidgets('first invite, small window', (t) => shot(t, 'guests-small', dark: false, size: const Size(1080, 680), link: false, act: (_) => t.tap(find.byType(InviteButton))));
});
