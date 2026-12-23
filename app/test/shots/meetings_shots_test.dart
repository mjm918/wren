// The Meetings screens, drawn to PNG files. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/meetings_shots_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/meetings_screen.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';

import 'shot_helper.dart';

class _Probe implements AiProbe {
  @override
  Future<LocalModel?> findLocal() async => const LocalModel(name: 'Llama 3.2', baseUrl: 'http://127.0.0.1:11434/v1');
  @override
  Future<List<String>> listModels(String baseUrl, String? key) async => ['gpt'];
  @override
  Future<void> checkVoiceKey(String key) async {}

  @override
  Future<void> tryModel(String baseUrl, String? key, String model) async {}
}

/// Monday 7 December 2026, twelve and a half minutes into the 11:00 meeting.
/// The clock moves with the test's own time, so the call timer counts up.
DateTime Function() boardClock(WidgetTester t) {
  final base = DateTime(2026, 12, 7, 11, 12, 38);
  final zero = t.binding.clock.now();
  return () => base.add(t.binding.clock.now().difference(zero));
}

/// The board is drawn with AI set up and every part of the app in place, so
/// AI and the hooks to other parts are filled with stand-ins here.
List<Override> wired(WidgetTester t, {bool ai = true}) {
  final clock = boardClock(t);
  return [
    clockProvider.overrideWithValue(clock),
    callConnectorProvider.overrideWithValue(DemoCallConnector(now: clock, delay: const Duration(milliseconds: 300))),
    if (ai) ...[
      aiProbeProvider.overrideWithValue(_Probe()),
      callAiProvider.overrideWithValue(const DemoCallAi()),
      callAddTaskProvider.overrideWithValue((_) async {}),
      callShareNotesProvider.overrideWithValue(CallShareNotes(chatName: 'launch', send: (_) async {})),
    ],
  ];
}

Future<void> _wait(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Opens the pre-join sheet of the live "Pricing review" meeting.
Future<void> _prejoin(WidgetTester t) async {
  await t.tap(find.widgetWithText(WButton, 'Join').at(1));
  await _wait(t, 600);
}

/// Joins it with the camera on and waits until Mei is talking, like on the board.
Future<void> _join(WidgetTester t, {int waitMs = 2900}) async {
  await _prejoin(t);
  await t.tap(find.byType(WSwitch).at(1));
  await _wait(t, 300);
  await t.tap(find.text('Join now'));
  await _wait(t, 400);
  await _wait(t, waitMs);
}

void main() => shotGroup(() {
      const s = MeetingsScreen();
      const small = Size(1080, 680);

      Future<void> shot(
        WidgetTester t,
        String name, {
        required bool dark,
        bool ai = true,
        Size size = const Size(1440, 900),
        Future<void> Function(WidgetTester)? act,
      }) =>
          shotScreen(t, name, dark: dark, screen: s, section: Section.meetings, size: size, overrides: wired(t, ai: ai), act: act);

      testWidgets('home dark', (t) => shot(t, 'meetings-home-dark', dark: true));
      testWidgets('home light', (t) => shot(t, 'meetings-home-light', dark: false));
      testWidgets('home small', (t) => shot(t, 'meetings-home-small-light', dark: false, size: small));
      testWidgets('pre-join dark', (t) => shot(t, 'meetings-prejoin-dark', dark: true, act: _prejoin));

      Future<void> board(WidgetTester t) async {
        await _join(t, waitMs: 2200);
        await t.tap(find.text('Add to Tasks').first);
        await _wait(t, 700);
      }

      testWidgets('call dark', (t) => shot(t, 'meetings-call-dark', dark: true, act: board));
      testWidgets('call light', (t) => shot(t, 'meetings-call-light', dark: false, act: board));
      testWidgets('call small dark', (t) => shot(t, 'meetings-call-small-dark', dark: true, size: small, act: _join));
      testWidgets(
        'call small with notes',
        (t) => shot(t, 'meetings-call-small-notes-light', dark: false, size: small, act: (t) async {
          await _join(t, waitMs: 2600);
          await t.tap(find.text('AI notes').first);
          await _wait(t, 300);
        }),
      );
      testWidgets(
        'call speaker dark',
        (t) => shot(t, 'meetings-call-speaker-dark', dark: true, act: (t) async {
          await _join(t, waitMs: 2200);
          await t.tap(find.text('Speaker'));
          await _wait(t, 700);
        }),
      );
      testWidgets('call without AI', (t) => shot(t, 'meetings-call-noai-light', dark: false, ai: false, act: _join));
      testWidgets(
        'call tasks tab',
        (t) => shot(t, 'meetings-call-tasks-light', dark: false, act: (t) async {
          await _join(t, waitMs: 1900);
          await t.tap(find.text('Tasks').last);
          await _wait(t, 300);
          await t.tap(find.text('Add to Tasks').first);
          await _wait(t, 300);
          await t.tap(find.text('Add to Tasks').first);
          await _wait(t, 400);
        }),
      );
      testWidgets(
        'call people tab, hand up, muted',
        (t) => shot(t, 'meetings-call-people-dark', dark: true, act: (t) async {
          await _join(t, waitMs: 1700);
          await t.tap(find.text('People'));
          await t.tap(find.byTooltip('Raise your hand'));
          await t.tap(find.byTooltip('Mute'));
          await _wait(t, 1200);
        }),
      );
      testWidgets(
        'new meeting, alone',
        (t) => shot(t, 'meetings-call-alone-dark', dark: true, act: (t) async {
          await t.tap(find.text('Start a meeting'));
          await _wait(t, 600);
          await t.tap(find.text('Join now'));
          await _wait(t, 800);
        }),
      );
    });
