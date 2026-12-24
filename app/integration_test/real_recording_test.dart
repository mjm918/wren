// A real meeting is recorded: a guest in a browser shows a moving picture and
// beeps, the app records it, sends it locked to the team's own server, and
// gets it back. The app's own microphone and camera stay off.
//
// Needs the local team server and Google Chrome:
//
//   ../server/local-up.sh
//   flutter test integration_test/real_recording_test.dart -d macos \
//     --dart-define=WREN_CALL_CODE="$(grep '^registration_token' ../server/.local/tuwunel.toml | cut -d'"' -f2)" \
//     --dart-define=WREN_GUEST_URL=http://localhost:8020/meet \
//     --dart-define=WREN_GUEST_LINK=/tmp/wren-guest-link --dart-define=WREN_REC_OUT=/tmp/wren-recording
//   integration_test/recording_guest.mjs says how to start the guest (at the same time)
//
// The recording ends up in WREN_REC_OUT, to look at and listen to.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/app_overrides.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/guests_state.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/meetings/recording/recording_playback.dart';
import 'package:wren/features/meetings/recording/recording_state.dart';
import 'package:wren/features/meetings/recording/recordings.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;
import 'package:wren/state/app_state.dart';

import 'support.dart';

const callServer = String.fromEnvironment('WREN_CALL_SERVER', defaultValue: 'localhost:8009');
const callCode = String.fromEnvironment('WREN_CALL_CODE');
const linkFile = String.fromEnvironment('WREN_GUEST_LINK');
const out = String.fromEnvironment('WREN_REC_OUT');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(startRealApp);

  testWidgets('A meeting is recorded, kept locked on the server, and played', skip: callCode.isEmpty || linkFile.isEmpty || out.isEmpty, (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-recording-');
    Directory(out).createSync(recursive: true);
    final file = File(linkFile);
    if (file.existsSync()) file.deleteSync();
    addTearDown(() async {
      if (file.existsSync()) file.deleteSync();
      await rust.shutdown();
      await removeFolder(root);
    });

    Future<void> wait(bool Function() ok, String what, {int seconds = 30}) async {
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (!ok()) {
        if (DateTime.now().isAfter(end)) fail('Waited $seconds s for $what.');
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<ProviderContainer> openApp() async {
      final overrides = await appOverrides(dataDir: root);
      await tester.pumpWidget(WrenRoot(key: UniqueKey(), overrides: [...overrides, recordingSavePlaceProvider.overrideWithValue((name) async => '$out/$name')]));
      await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
      final app = ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
      app.listen(callRecordingProvider, (_, _) {});
      app.listen(callGuestsProvider, (_, _) {});
      app.listen(recordingsProvider, (_, _) {});
      app.listen(recordingPlaybackProvider, (_, _) {});
      return app;
    }

    List<File> openedCopies() => [
      for (final f in Directory('${root.path}/matrix/media').listSync(recursive: true))
        if (f is File) f,
    ];

    step('rec 1. Aina makes an account and starts a meeting with a guest link.');
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    await rust.coreStart(dataDir: '${root.path}/matrix', deviceName: 'Aina test device');
    // An account made for this run on the test server, like in the other real tests.
    final nameA = 'aina$stamp', passA = 'A-$stamp-Tz81-pw';
    await rust.registerWithToken(homeserver: 'http://$callServer', username: nameA, password: passA, registrationToken: callCode);
    await rust.setDisplayName(name: 'Aina Rahman');
    await rust.shutdown();
    var app = await openApp();
    app.read(sectionProvider.notifier).set(Section.meetings);
    await settle(tester, 600);
    final meeting = await app.read(meetingsRepositoryProvider).startInstant('Weekly sync');
    await app.read(activeCallProvider.notifier).join(meeting.target, mic: false, meeting: meeting);
    CallSnapshot? snap() => app.read(activeCallProvider)?.session.state.value;
    await wait(() => snap()?.phase == CallPhase.live, 'the call to be live', seconds: 60);
    final link = await app.read(callGuestsProvider.notifier).linkToShare();
    expect(link, isNotNull, reason: app.read(callGuestsProvider).problem);
    file.writeAsStringSync(link!);

    step('rec 2. Sam comes in with a camera and a beep.');
    await wait(() => app.read(callGuestsProvider).waiting.isNotEmpty, 'Sam to ask', seconds: 90);
    await app.read(callGuestsProvider.notifier).letIn(app.read(callGuestsProvider).waiting.first);
    await wait(() => snap()?.others.firstOrNull?.cameraOn ?? false, 'Sam to be in with a camera');
    await settle(tester, 1500);

    step('rec 3. Record. After five seconds Aina looks at the Messenger.');
    await app.read(callRecordingProvider.notifier).start();
    CallRecordingState state() => app.read(callRecordingProvider);
    expect(state().phase, RecordingPhase.on, reason: state().problem);
    await settle(tester, 5000);
    app.read(sectionProvider.notifier).set(Section.messenger);
    await settle(tester, 7000);
    app.read(sectionProvider.notifier).set(Section.meetings);

    step('rec 4. She leaves. The recording is saved and goes to the server.');
    final watch = Stopwatch()..start();
    await app.read(activeCallProvider.notifier).leave();
    List<MeetingRecording> all() => app.read(recordingsProvider).value ?? const [];
    await wait(() => all().isNotEmpty && state().phase == RecordingPhase.off, 'the recording to be on the server (${state().phase} ${state().problem})', seconds: 60);
    debugPrint('REC sent after ${watch.elapsedMilliseconds} ms: ${all().single.toData()..remove('people')}');
    final kept = all().single;
    expect(kept.length.inMilliseconds, inInclusiveRange(11500, 25000));
    expect(Directory('${root.path}/recordings').listSync(), isEmpty);
    await waitFor(tester, find.text('Recording'), why: 'the row in the list');

    step('rec 5. It comes back whole.');
    final playback = app.read(recordingPlaybackProvider.notifier);
    await playback.save(kept, 'recording.mp4');
    expect(app.read(recordingPlaybackProvider), isEmpty, reason: app.read(recordingPlaybackProvider)[kept.id]?.problem);
    expect(File('$out/recording.mp4').lengthSync(), kept.bytes);
    expect(openedCopies(), isEmpty);
    // It was locked before it was sent: a locked file has its keys next to
    // its address, an open one would only have the address.
    final keys = (await app.read(recordingRoomProvider)!.keys(kept.roomId, kept.id))!;
    for (final part in keys) {
      final source = jsonDecode(part.source) as Map;
      expect(source.keys, ['file']);
      expect((source['file'] as Map)['url'], startsWith('mxc://'));
    }

    step('rec 6. It plays in a window of its own.');
    await playback.play(kept, 'Weekly sync');
    await wait(() => openedCopies().isNotEmpty, 'the player to ask for the first part');
    await settle(tester, 2500);
    await playback.close(kept.id);
    await wait(() => openedCopies().isEmpty, 'the opened copy to be gone');

    step('rec 7. Wren was killed in the middle of a recording: the next start finds it.');
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 500);
    await rust.shutdown();
    final left = Directory('${root.path}/recordings/abc')..createSync(recursive: true);
    File('$out/recording.mp4').copySync('${left.path}/video.mp4');
    File('${left.path}/job.json').writeAsStringSync(jsonEncode({'me': kept.by, 'room': kept.roomId, 'meeting': kept.meetingId, 'at': kept.at.millisecondsSinceEpoch, 'people': kept.people}));
    app = await openApp();
    await wait(() => all().length == 2, 'the second recording', seconds: 60);
    expect(all().map((r) => r.id), contains('abc'));

    step('rec 8. Delete.');
    for (final r in all().toList()) {
      await app.read(recordingPlaybackProvider.notifier).delete(r);
    }
    await wait(() => all().isEmpty, 'both to be gone');
    expect(await app.read(recordingRoomProvider)!.keys(kept.roomId, kept.id), isNull);
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 300);
  });
}
