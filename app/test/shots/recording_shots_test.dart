// The recordings in the list of past meetings, drawn to PNG files.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/recording_shots_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/meetings/meetings_screen.dart';
import 'package:wren/features/meetings/recording/recording_state.dart';
import 'package:wren/features/meetings/recording/recordings.dart';
import 'package:wren/state/app_state.dart';

import '../features/recording_fakes.dart';
import '../features/recording_home_test.dart' show SetState, recording;
import 'meetings_shots_test.dart' show wired;
import 'shot_helper.dart';

void main() => shotGroup(() {
  for (final dark in [false, true]) {
    final look = dark ? 'dark' : 'light';
    Future<void> shot(WidgetTester t, String name, {CallRecordingState? state, Future<void> Function(WidgetTester t)? act}) async {
      final store = MemoryRecordStore();
      final notes = RecordingNotes(store);
      await notes.add(recording('a'));
      await notes.add(recording('b', by: '@mei:local', minutes: 12, mb: 74, hour: 11));
      await shotScreen(
        t,
        'recording-$name-$look',
        dark: dark,
        section: Section.meetings,
        screen: const MeetingsScreen(),
        overrides: [
          ...wired(t),
          recordingNotesProvider.overrideWithValue(notes),
          recordingRoomProvider.overrideWithValue(FakeRecordingRoom(Directory.systemTemp)),
          if (state != null) callRecordingProvider.overrideWith(() => SetState(state)),
        ],
        act: act,
      );
    }

    testWidgets('home $look', (t) => shot(t, 'home', state: const CallRecordingState(supported: true, phase: RecordingPhase.saving, mine: true, saved: .4)));
    testWidgets('menu $look', (t) => shot(t, 'menu', act: (t) async => t.tap(find.byTooltip('More for this recording').first)));
  }
});
