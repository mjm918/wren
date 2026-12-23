// Recording a meeting: who is told, what is drawn, what is sent and when.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wren/data/record_store.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/meetings/recording/call_recorder.dart';
import 'package:wren/features/meetings/recording/recording_jobs.dart';
import 'package:wren/features/meetings/recording/recording_playback.dart';
import 'package:wren/features/meetings/recording/recording_state.dart';
import 'package:wren/features/meetings/recording/recordings.dart';
import 'package:wren/features/messenger/chat_media.dart' show openFileProvider;
import 'package:wren/state/clock.dart';

import 'recording_fakes.dart';

const me = '@aina:team', mei = '@mei:team';
final start = DateTime(2026, 12, 7, 11);

const aina = CallParticipant(id: 'me', name: 'Aina Rahman', isMe: true, cameraOn: true, personId: me);
const meiIn = CallParticipant(id: 'mei', name: 'Mei Tanaka', personId: mei);
const sam = CallParticipant(id: 'guest-sam', name: 'Sam Lee', guest: true, micOn: false);

final meeting = Meeting(id: 'weekly', title: 'Weekly sync', roomId: '!meet', code: 'weekly', start: start, live: true);

class _OneCall implements CallConnector {
  _OneCall(this.session);
  RecordableDemoCall session;
  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async => session;
}

void main() {
  late Directory dir;
  late FakeRecorder recorder;
  late FakeRecordingRoom room;
  late MemoryRecordStore store;
  late RecordableDemoCall call;
  late ProviderContainer app;
  var now = start;

  ProviderContainer open({CallRecorder? with_, bool noRecorder = false}) {
    final c = ProviderContainer(
      overrides: [
        clockProvider.overrideWithValue(() => now),
        callConnectorProvider.overrideWithValue(_OneCall(call)),
        if (!noRecorder) callRecorderProvider.overrideWithValue(with_ ?? recorder),
        recordingShelfProvider.overrideWithValue(RecordingShelf(Directory(p.join(dir.path, 'recordings')))),
        recordingNotesProvider.overrideWithValue(RecordingNotes(store)),
        recordingRoomProvider.overrideWithValue(room),
      ],
    );
    c.listen(callRecordingProvider, (_, _) {});
    addTearDown(c.dispose);
    return c;
  }

  setUp(() {
    now = start;
    dir = Directory.systemTemp.createTempSync('wren-rec-test-');
    recorder = FakeRecorder();
    room = FakeRecordingRoom(Directory(p.join(dir.path, 'opened'))..createSync());
    store = MemoryRecordStore(me: me);
    call = RecordableDemoCall(now: () => now, people: const [aina, meiIn, sam]);
    addTearDown(() => call.leave());
    addTearDown(() => dir.deleteSync(recursive: true));
    app = open();
  });

  CallRecordingState state() => app.read(callRecordingProvider);
  CallRecordingController rec() => app.read(callRecordingProvider.notifier);
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 40));
  Future<void> join({Meeting? m, String roomId = '!meet'}) async {
    await app.read(activeCallProvider.notifier).join(m?.target ?? CallTarget(roomId: roomId, title: 'Mei'), meeting: m);
    await settle();
  }

  List<({String topic, Map<String, dynamic> data, String? to})> said() => call.sent.where((m) => m.topic == 'rec').toList();
  Directory shelf() => Directory(p.join(dir.path, 'recordings'));
  Future<List<MeetingRecording>> notes() => RecordingNotes(store).watch().first;

  test('Record tells everyone, stop saves it where the meeting is', () async {
    await join(m: meeting);
    expect(state(), const CallRecordingState(supported: true));

    await rec().start();
    expect(state().phase, RecordingPhase.on);
    expect(state().mine, isTrue);
    expect(state().by, 'Aina Rahman');
    expect(state().since, start);
    expect(call.kept, isTrue, reason: 'videos this window does not show keep coming');
    expect(said().single.data['on'], isTrue);
    expect(said().single.to, isNull);

    now = start.add(const Duration(minutes: 1));
    room.hold = Completer();
    final done = rec().stop();
    await settle();
    expect(said().last.data, {'on': false});
    expect(call.kept, isFalse);
    expect(state().phase, RecordingPhase.saving);
    expect(state().saved, 0);
    room.hold!.complete();
    await done;
    expect(state().phase, RecordingPhase.off);

    final kept = (await notes()).single;
    expect(room.files.single.room, '!meet');
    expect(room.files.single.bytes, recorder.content);
    expect((kept.meetingId, kept.roomId, kept.by, kept.at, kept.length, kept.bytes), ('weekly', '!meet', me, start, const Duration(seconds: 62), 25));
    // Guests are not of the team: they cannot open it later.
    expect(kept.people, [me, mei]);
    expect(room.sentKeys[kept.id]!.single.event, 'event-0');
    expect(shelf().listSync(), isEmpty, reason: 'no copy stays on this computer');
  });

  test('The note for the team says nothing that opens the recording', () async {
    await join(m: meeting);
    await rec().start();
    await rec().stop();
    final note = jsonEncode((await store.list(RecordingNotes.kind)).single.data);
    expect(note, isNot(contains('source')));
    expect(note, isNot(contains('event')));
  });

  test('Someone who comes in later is told too', () async {
    await join(m: meeting);
    await rec().start();
    now = start.add(const Duration(seconds: 90));
    call.people(const [aina, meiIn, sam, CallParticipant(id: 'tom', name: 'Tomas Berg', personId: '@tom:team')]);
    await settle();
    expect(said().last.to, 'tom');
    expect(said().last.data, {'on': true, 'sec': 90});
    await rec().stop();
    expect((await notes()).single.people, [me, mei, '@tom:team']);
  });

  test('A recording by somebody else is shown; a guest cannot say so', () async {
    await join(m: meeting);
    call.receive('guest-sam', 'rec', {'on': true});
    await settle();
    expect(state().phase, RecordingPhase.off);

    now = start.add(const Duration(minutes: 5));
    call.receive('mei', 'rec', {'on': true, 'sec': 60});
    await settle();
    expect(state().phase, RecordingPhase.on);
    expect(state().mine, isFalse);
    expect(state().by, 'Mei Tanaka');
    expect(state().since, start.add(const Duration(minutes: 4)));

    await rec().start();
    expect(recorder.on, isFalse, reason: 'one recording of a meeting is enough');

    call.receive('mei', 'rec', {'on': false});
    await settle();
    expect(state().phase, RecordingPhase.off);

    call.receive('mei', 'rec', {'on': true});
    await settle();
    call.people(const [aina, sam]);
    await settle();
    expect(state().phase, RecordingPhase.off, reason: 'who recorded has left');
  });

  test('Leaving the call saves the recording', () async {
    await join(m: meeting);
    await rec().start();
    await app.read(activeCallProvider.notifier).leave();
    await settle();
    expect(recorder.on, isFalse);
    expect(await notes(), hasLength(1));
    expect(state().phase, RecordingPhase.off);
  });

  test('Losing the call saves the recording', () async {
    await join(m: meeting);
    await rec().start();
    call.phase(CallPhase.reconnecting);
    await settle();
    expect(recorder.on, isTrue, reason: 'it may come back');
    call.phase(CallPhase.ended);
    await settle();
    expect(recorder.on, isFalse);
    expect(await notes(), hasLength(1));
  });

  test('A big one goes in parts, and goes on where it stopped after a restart', () async {
    final jobs = RecordingShelf(shelf());
    final job = jobs.begin(me: me, roomId: '!meet', meetingId: 'weekly', at: start, people: const [me, mei]);
    File(job.video).writeAsBytesSync(recorder.content);
    job.finish(const RecordingFacts(ms: 5000, bytes: 25));
    final seen = <double?>[];
    late RecordingSender sender;
    RecordingSender make() => sender = RecordingSender(shelf: jobs, recorder: recorder, room: room, notes: RecordingNotes(store), changed: () => seen.add(sender.progress), partBytes: 10, pauses: const [Duration(milliseconds: 60)]);

    // Two of three parts get through, then Wren is closed.
    make();
    unawaited(sender.run());
    while (room.files.length < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    room.hold = Completer();
    await settle();
    sender.close();
    room.hold!.completeError(const SocketException('closed'));
    await settle();
    room.hold = null;
    expect(room.files, hasLength(2));
    expect(await notes(), isEmpty);

    // The next start.
    make();
    await sender.run();
    expect([for (final f in room.files) f.name], [for (var i = 1; i <= 3; i++) 'wren-recording-${job.id}-$i.bin']);
    expect([for (final f in room.files) ...f.bytes], recorder.content);
    expect((await notes()).single.parts, 3);
    expect(seen, contains(closeTo(2 / 3, .001)));
    expect(sender.progress, isNull);
    expect(jobs.list(), isEmpty);
  });

  test('Without a connection it waits and tries again by itself', () async {
    final jobs = RecordingShelf(shelf());
    final job = jobs.begin(me: me, roomId: '!meet', meetingId: 'weekly', at: start, people: const []);
    File(job.video).writeAsBytesSync(recorder.content);
    job.finish(const RecordingFacts(ms: 5000, bytes: 25));
    room.failures = 2;
    final sender = RecordingSender(shelf: jobs, recorder: recorder, room: room, notes: RecordingNotes(store), changed: () {}, pauses: const [Duration(milliseconds: 30)]);
    await sender.run();
    expect(sender.waiting, isTrue);
    expect(sender.progress, 0);
    expect(jobs.list(), hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(sender.waiting, isFalse);
    expect(await notes(), hasLength(1));
    sender.close();
  });

  test('After a crash the recording is found and sent; what cannot be played is dropped', () async {
    app.dispose();
    final jobs = RecordingShelf(shelf());
    final good = jobs.begin(me: me, roomId: '!meet', meetingId: 'weekly', at: start, people: const [me]);
    File(good.video).writeAsBytesSync([1, 2, 3]);
    final empty = jobs.begin(me: me, roomId: '!meet', meetingId: 'weekly', at: start, people: const [me]);
    File(empty.video).writeAsBytesSync(const []);
    final notMine = jobs.begin(me: '@ravi:team', roomId: '!meet', meetingId: 'weekly', at: start, people: const []);
    File(notMine.video).writeAsBytesSync([9]);
    app = open();
    await settle();
    expect((await notes()).single.id, good.id);
    expect([for (final j in jobs.list()) j.id], [notMine.id], reason: 'another person of this computer sends their own');
    expect(room.swept, greaterThan(0));
  });

  test('A call in a chat: the video goes into the chat, with a name people understand', () async {
    await join(roomId: '!dm');
    await rec().start();
    await rec().stop();
    expect(room.files.single.room, '!dm');
    expect(room.files.single.name, 'Call recording 7 Dec 2026 11.00.mp4');
    expect(await notes(), isEmpty);
    expect(room.sentKeys, isEmpty);
    expect(shelf().listSync(), isEmpty);

    // A long one is cut into videos that each play.
    final jobs = RecordingShelf(shelf());
    final job = jobs.begin(me: me, roomId: '!dm', meetingId: null, at: start, people: const []);
    File(job.video).writeAsBytesSync(recorder.content);
    job.finish(const RecordingFacts(ms: 5000, bytes: 25));
    await RecordingSender(shelf: jobs, recorder: recorder, room: room, notes: RecordingNotes(store), changed: () {}, partBytes: 10).run();
    expect([for (final f in room.files.skip(1)) f.name], [for (var i = 1; i <= 3; i++) 'Call recording 7 Dec 2026 11.00 ($i of 3).mp4']);
  });

  test('What goes wrong is said in plain words', () async {
    await join(m: meeting);
    recorder.cannotStart = 'This Mac could not start the recording.';
    await rec().start();
    expect(state().phase, RecordingPhase.failed);
    expect(state().problem, 'This Mac could not start the recording.');
    expect(said(), isEmpty);
    expect(shelf().listSync(), isEmpty);
    rec().dismiss();
    expect(state().phase, RecordingPhase.off);

    // It breaks in the middle: what is there is kept.
    recorder.cannotStart = null;
    await rec().start();
    recorder.breakDown('The recording stopped because the disk is full.');
    await settle();
    expect(state().problem, 'The recording stopped because the disk is full.');
    expect(said().last.data, {'on': false});
    expect(await notes(), hasLength(1));
  });

  test('Windows and Linux say that they cannot, and still show who records', () async {
    app.dispose();
    app = open(noRecorder: true);
    await join(m: meeting);
    expect(state().supported, isFalse);
    await rec().start();
    expect(state().problem, 'Recording needs a Mac for now.');
    rec().dismiss();
    call.receive('mei', 'rec', {'on': true});
    await settle();
    expect(state().on, isTrue);
  });

  test('The picture: tracks, names, and who gets a tile', () async {
    await join(m: meeting);
    await rec().start();
    final first = recorder.scenes.first;
    final people = (first['people'] as List).cast<Map<String, Object?>>();
    expect(people[0], containsPair('video', 'me-cam'));
    expect(people[1], containsPair('video', null)); // camera off
    expect(people[1], containsPair('mic', 'mei-mic'));
    expect(people[2], allOf(containsPair('name', 'Sam Lee (guest)'), containsPair('initials', 'SL'), containsPair('micOn', false)));
    expect(first['screens'], isEmpty);

    call.showScreenOf(aina, id: 's1');
    await settle();
    expect(recorder.scenes.last['screens'], [
      {'track': 's1-screen', 'label': "Aina's screen"},
    ]);
    final many = recorder.scenes.length;
    call.phase(CallPhase.live);
    await settle();
    expect(recorder.scenes.length, many, reason: 'nothing changed');

    // Next to a screen there is room for five: who talks comes first.
    final crowd = CallSnapshot(
      phase: CallPhase.live,
      encrypted: true,
      participants: [for (var i = 0; i < 9; i++) CallParticipant(id: 'p$i', name: 'Person $i')],
      screens: const [SharedScreen(id: 's', ownerId: 'p0', ownerName: 'Person 0', mine: false, number: 2)],
      startedAt: start,
    );
    final scene = recordingScene(crowd, call, spoke: const {'p7': 2, 'p5': 1});
    expect([for (final x in scene['people'] as List) (x as Map)['id']], ['p7', 'p5', 'p0', 'p1', 'p2', 'p3', 'p4', 'p6', 'p8']);
    expect((scene['screens'] as List).single, containsPair('label', "Person's screen 2"));
  });

  test('Only people who were in the meeting see its recording', () async {
    MeetingRecording r(String id, List<String> people) => MeetingRecording(id: id, meetingId: 'weekly', roomId: '!meet', by: mei, at: start, length: const Duration(minutes: 1), bytes: 5, people: people);
    final all = RecordingNotes(store);
    await all.add(r('with-me', const [me, mei]));
    await all.add(r('without-me', const [mei]));
    await store.put(RecordingNotes.kind, 'broken', {'meeting': 4});
    expect([for (final x in await all.watch().first) x.id], ['with-me']);
  });

  group('Watching it', () {
    late MeetingRecording r;
    late String target;
    final opened = <String>[];

    ProviderContainer openPlayer([RecordingPlayer? player]) {
      final c = ProviderContainer(
        overrides: [
          recordingRoomProvider.overrideWithValue(room),
          recordingNotesProvider.overrideWithValue(RecordingNotes(store)),
          recordingPlayerProvider.overrideWithValue(player),
          recordingTempProvider.overrideWithValue(dir),
          recordingSavePlaceProvider.overrideWithValue((name) async => target),
          openFileProvider.overrideWithValue((path) async => opened.add(path)),
        ],
      );
      c.listen(recordingPlaybackProvider, (_, _) {});
      addTearDown(c.dispose);
      return c;
    }

    setUp(() async {
      opened.clear();
      target = p.join(dir.path, 'Weekly sync.mp4');
      final parts = <RecordingPart>[];
      for (var i = 0; i < 3; i++) {
        final f = File(p.join(dir.path, 'x$i'))..writeAsBytesSync(recorder.content.sublist(i * 10, i == 2 ? 25 : i * 10 + 10));
        parts.add(await room.send('!meet', f.path));
      }
      await room.sendKeys('!meet', 'r1', parts);
      r = MeetingRecording(id: 'r1', meetingId: 'weekly', roomId: '!meet', by: me, at: start, length: const Duration(minutes: 1), bytes: 25, partBytes: 10, people: const [me]);
      await RecordingNotes(store).add(r);
    });

    test('Save puts the parts together and leaves nothing open behind', () async {
      final c = openPlayer();
      await c.read(recordingPlaybackProvider.notifier).save(r, 'Weekly sync.mp4');
      expect(File(target).readAsBytesSync(), recorder.content);
      expect(room.opened, isEmpty);
      expect(c.read(recordingPlaybackProvider), isEmpty);
    });

    test('A lost connection is said, and no half file stays', () async {
      room.failures = 1;
      final c = openPlayer();
      await c.read(recordingPlaybackProvider.notifier).save(r, 'Weekly sync.mp4');
      expect(c.read(recordingPlaybackProvider)['r1']!.problem, startsWith('Could not save the recording.'));
      expect(File(target).existsSync() || File('$target.part').existsSync(), isFalse);
      // Trying again works.
      await c.read(recordingPlaybackProvider.notifier).save(r, 'Weekly sync.mp4');
      expect(File(target).existsSync(), isTrue);
    });

    test('Without the keys it says why it does not open', () async {
      room.sentKeys.clear();
      final c = openPlayer();
      await c.read(recordingPlaybackProvider.notifier).play(r, 'Weekly sync');
      expect(c.read(recordingPlaybackProvider)['r1']!.problem, contains('devices that were in the meeting'));
    });

    test('Without a player of its own the whole file opens in the computer\'s player', () async {
      final c = openPlayer();
      await c.read(recordingPlaybackProvider.notifier).play(r, 'Weekly sync');
      expect(File(opened.single).readAsBytesSync(), recorder.content);
    });

    test('The Mac player gets parts as it asks, once each, and they go when it closes', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('wren/recording');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Future<Object?> ask(String method, Map<String, Object?> args) async {
        final answer = Completer<Object?>();
        await messenger.handlePlatformMessage('wren/recording', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (data) => answer.complete(data == null ? null : const StandardMethodCodec().decodeEnvelope(data)));
        return answer.future;
      }

      final c = openPlayer(MacRecording(channel));
      await c.read(recordingPlaybackProvider.notifier).play(r, 'Weekly sync');
      expect(calls.single.method, 'play');
      expect(calls.single.arguments, {'id': 'r1', 'title': 'Weekly sync', 'bytes': 25, 'part': 10});
      final path = await ask('part', {'id': 'r1', 'number': 2}) as String;
      expect(File(path).readAsBytesSync(), recorder.content.sublist(20));
      expect(await ask('part', {'id': 'r1', 'number': 2}), path);
      room.failures = 1;
      expect(await ask('part', {'id': 'r1', 'number': 0}), isNull);
      expect(await ask('part', {'id': 'r1', 'number': 0}), isNotNull, reason: 'it can be asked for again');
      expect(room.opened, hasLength(2));
      await ask('closed', {'id': 'r1'});
      await settle();
      expect(room.opened, isEmpty);
    });

    test('Delete takes it away for everyone', () async {
      final c = openPlayer();
      await c.read(recordingPlaybackProvider.notifier).delete(r);
      expect(room.deleted, ['event-0', 'event-1', 'event-2']);
      expect(room.sentKeys, isEmpty);
      expect(await RecordingNotes(store).watch().first, isEmpty);
    });
  });
}
