// The recordings in the list of past meetings.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/meetings/recording/call_recorder.dart';
import 'package:wren/features/meetings/recording/recording_playback.dart';
import 'package:wren/features/meetings/recording/recording_row.dart';
import 'package:wren/features/meetings/recording/recording_state.dart';
import 'package:wren/features/meetings/recording/recordings.dart';
import 'package:wren/widgets/controls.dart';

import 'meetings_test.dart' show boardNow, close, open, small, wait;
import 'recording_fakes.dart';

class FakePlayer implements RecordingPlayer {
  final opened = <String>[];
  @override
  Future<void> open({required String id, required String title, required int bytes, required int partBytes, required Future<String> Function(int part) fetch, required void Function() closed}) async => opened.add('$id/$title');
  @override
  Future<void> close(String id) async {}
}

/// What is going on with my own recording, set by hand.
class SetState extends CallRecordingController {
  SetState(this.first);
  final CallRecordingState first;
  @override
  CallRecordingState build() => first;
  @override
  void dismiss() => state = const CallRecordingState();
}

MeetingRecording recording(String id, {String by = '@me:local', int minutes = 32, int mb = 214, int hour = 10}) => MeetingRecording(
  id: id,
  meetingId: 'weekly-sync',
  roomId: 'weekly-sync',
  by: by,
  at: DateTime(boardNow.year, boardNow.month, boardNow.day - 1, hour, 2),
  length: Duration(minutes: minutes),
  bytes: mb * 1000 * 1000,
  people: const ['@me:local'],
);

void main() {
  late MemoryRecordStore store;
  late FakeRecordingRoom room;
  late FakePlayer player;

  setUp(() {
    store = MemoryRecordStore();
    room = FakeRecordingRoom(Directory.systemTemp);
    player = FakePlayer();
  });

  overrides({CallRecordingState? state}) => [
    recordingNotesProvider.overrideWithValue(RecordingNotes(store)),
    recordingRoomProvider.overrideWithValue(room),
    recordingPlayerProvider.overrideWithValue(player),
    if (state != null) callRecordingProvider.overrideWith(() => SetState(state)),
  ];

  Future<void> add(MeetingRecording r) async {
    await RecordingNotes(store).add(r);
    room.sentKeys[r.id] = [for (var i = 0; i < r.parts; i++) RecordingPart(source: '$i', event: 'e$i')];
  }

  testWidgets('A past meeting shows its recording and plays it', (tester) async {
    await add(recording('r1'));
    await open(tester, overrides: overrides());
    expect(find.text('Recording'), findsOneWidget);
    expect(find.text('32 min, 214 MB, recorded by you'), findsOneWidget);
    await tester.tap(find.widgetWithText(WButton, 'Play'));
    await wait(tester, 300);
    expect(player.opened, ['r1/Weekly sync']);
    await close(tester);
  });

  testWidgets('Delete asks first, and only the person who recorded has it', (tester) async {
    await add(recording('mine', hour: 10));
    await add(recording('theirs', by: '@mei:local', hour: 11));
    await open(tester, overrides: overrides());
    expect(find.text('Recording from 10:02'), findsOneWidget);
    expect(find.text('Recording from 11:02'), findsOneWidget);

    await tester.tap(find.byTooltip('More for this recording').at(1));
    await wait(tester, 400);
    expect(find.text('Save to computer'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);
    await tester.tapAt(const Offset(700, 20));
    await wait(tester, 400);

    await tester.tap(find.byTooltip('More for this recording').first);
    await wait(tester, 400);
    await tester.tap(find.text('Delete'));
    await wait(tester, 500);
    expect(find.text('Delete this recording?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await wait(tester, 500);
    expect(room.deleted, isEmpty);

    await tester.tap(find.byTooltip('More for this recording').first);
    await wait(tester, 400);
    await tester.tap(find.text('Delete'));
    await wait(tester, 500);
    await tester.tap(find.widgetWithText(WButton, 'Delete'));
    await wait(tester, 600);
    expect(room.deleted, isNotEmpty);
    expect(find.byType(RecordingRows), findsWidgets);
    expect(find.text('Recording'), findsOneWidget, reason: 'the other one stays');
    await close(tester);
  });

  testWidgets('A recording that is still on its way is shown', (tester) async {
    await open(tester, size: small, overrides: overrides(state: const CallRecordingState(supported: true, phase: RecordingPhase.saving, mine: true, saved: .4)));
    expect(find.text('Saving your recording'), findsOneWidget);
    await close(tester);

    await open(tester, size: small, overrides: overrides(state: const CallRecordingState(supported: true, phase: RecordingPhase.saving, mine: true, waiting: true)));
    expect(find.text('Your recording waits for the connection'), findsOneWidget);
    await close(tester);

    await open(tester, size: small, overrides: overrides(state: const CallRecordingState(supported: true, phase: RecordingPhase.failed, problem: 'The recording stopped because the disk is full.')));
    expect(find.text('The recording stopped because the disk is full.'), findsOneWidget);
    await tester.tap(find.byTooltip('Hide this'));
    await wait(tester, 300);
    expect(find.text('The recording stopped because the disk is full.'), findsNothing);
    await close(tester);
  });

  test('Length and size in short words', () {
    expect([for (final s in [12, 62, 3120, 3600, 3900]) recordingLength(Duration(seconds: s))], ['12 s', '1 min', '52 min', '1 h', '1 h 5 min']);
    expect([for (final b in [40000, 2300000, 412000000, 1240000000]) recordingSize(b)], ['0.1 MB', '2.3 MB', '412 MB', '1.2 GB']);
  });
}
