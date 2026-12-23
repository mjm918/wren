// Guests in a real call: Aina's app makes a guest link, two people without
// Wren open it in a browser, and everyone hears from and sees each other,
// encrypted end to end between the app and the browsers.
//
// Needs the local team server and Google Chrome:
//
//   ../server/local-up.sh
//   flutter test integration_test/real_guest_test.dart -d macos \
//     --dart-define=WREN_CALL_CODE="$(grep '^registration_token' ../server/.local/tuwunel.toml | cut -d'"' -f2)" \
//     --dart-define=WREN_GUEST_URL=http://localhost:8020/meet \
//     --dart-define=WREN_GUEST_LINK=/tmp/wren-guest-link
//   node ../server/guests/web/e2e/app.mjs /tmp/wren-guest-link   (at the same time)
//
// The app writes the link into that file; app.mjs waits for it and plays the
// guests. Without these settings the test is skipped. The app's own microphone
// and camera stay off, so macOS does not ask for them. To test the way from
// the app to the browsers, the app sends a guest's picture back to everyone.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:wren/app_overrides.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/guests_state.dart';
import 'package:wren/features/meetings/livekit_call.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;
import 'package:wren/widgets/controls.dart';

import 'support.dart';

const callServer = String.fromEnvironment('WREN_CALL_SERVER', defaultValue: 'localhost:8009');
const callCode = String.fromEnvironment('WREN_CALL_CODE');
const linkFile = String.fromEnvironment('WREN_GUEST_LINK');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('Guests join from a browser when the app lets them in', skip: callCode.isEmpty || linkFile.isEmpty, (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-guest-');
    final file = File(linkFile);
    if (file.existsSync()) file.deleteSync();
    // The link must not land on the real clipboard of this computer.
    String? copied;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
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

    step('guest 1. Aina makes an account and starts a meeting.');
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    await rust.coreStart(dataDir: '${root.path}/matrix', deviceName: 'Aina test device');
    await rust.registerWithToken(homeserver: 'http://$callServer', username: 'aina$stamp', password: 'A-$stamp-Tz81-pw', registrationToken: callCode);
    await rust.setDisplayName(name: 'Aina Rahman');
    await rust.shutdown();
    await tester.pumpWidget(
      WrenRoot(
        key: UniqueKey(),
        overrides: await appOverrides(dataDir: root),
      ),
    );
    await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
    await tester.tap(find.descendant(of: find.byType(Sidebar), matching: find.text('Meetings')));
    await settle(tester, 600);
    final app = ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
    await tester.tap(find.text('Start a meeting'));
    await waitFor(tester, find.text('Join now'), why: 'the sheet before joining');
    await tester.tap(find.byWidgetPredicate((w) => w is WSwitch && w.label == 'Microphone' && w.value));
    await settle(tester, 300);
    await tester.tap(find.text('Join now'));
    await wait(() => app.read(activeCallProvider)?.session.state.value.phase == CallPhase.live, 'the call to be live', seconds: 60);
    await settle(tester, 800);
    final meeting = app.read(activeCallProvider)!.meeting!;
    final session = app.read(activeCallProvider)!.session as LiveKitCallSession;
    CallParticipant? person(String name) => session.state.value.others.where((p) => p.name == name).firstOrNull;

    final roomName = session.room.name;
    expect(roomName, isNotEmpty);

    step('guest 2. Invite, Copy invitation.');
    await tester.tap(find.text('Invite'));
    await settle(tester, 500);
    await tester.tap(find.widgetWithText(WButton, 'Copy invitation'));
    await wait(() => copied != null, 'the invitation to be copied (${app.read(callGuestsProvider).problem})');
    await settle(tester, 600);
    expect(app.read(callGuestsProvider).link?.on, isTrue, reason: 'the link is kept with the meeting');
    await tester.tapAt(const Offset(500, 600)); // closes the menu
    await settle(tester, 300);
    // The invitation is a whole message. The guests' browsers get only its link.
    final link = RegExp(r'https?://\S+').firstMatch(copied!)?.group(0);
    expect(link, isNotNull, reason: 'the invitation has the guest link in it');
    file.writeAsStringSync(link!);

    step('guest 3. Sam and Ann ask. The app shows it, and lets them in.');
    for (final name in ['Sam Lee', 'Ann Berg']) {
      await waitFor(tester, find.text('$name wants to join'), seconds: 60, why: '$name to ask');
      expect(session.state.value.others.where((p) => p.name == name), isEmpty, reason: 'nobody is in before Let in');
      await tester.tap(find.text('Let in').first);
      await wait(() => person(name)?.cameraOn ?? false, '$name to be in the call with a camera');
      expect(person(name)!.guest, isTrue);
    }
    await settle(tester, 600);
    expect(find.text('Sam Lee (guest)'), findsWidgets);

    lk.RemoteVideoTrack video(String name) => session.room.remoteParticipants.values.firstWhere((p) => p.name == name).videoTrackPublications.firstWhere((t) => t.track != null).track!;
    Future<int> frames(String name) async => ((await video(name).getReceiverStats())?.framesDecoded ?? 0).toInt();

    /// The picture of [name] moves: its frames were unlocked and shown.
    Future<void> seen(String name) async {
      final had = await frames(name);
      final end = DateTime.now().add(const Duration(seconds: 20));
      while (await frames(name) < had + 10) {
        if (DateTime.now().isAfter(end)) fail('Waited 20 s for the picture of $name. Frames: $had, then ${await frames(name)}.');
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    step('guest 4. The app can open the encrypted pictures from the browsers.');
    await seen('Sam Lee');
    await seen('Ann Berg');

    step('guest 5. Encrypted pictures and a raised hand from the app. (app.mjs checks that they arrive.)');
    final sams = video('Sam Lee');
    // ignore: invalid_use_of_internal_member
    await session.room.localParticipant!.publishVideoTrack(lk.LocalVideoTrack(lk.TrackSource.camera, sams.mediaStream, sams.mediaStreamTrack, const lk.CameraCaptureOptions()));
    await session.setHandRaised(true);

    step('guest 6. Ann answers with her own hand, once she saw all that.');
    await wait(() => person('Ann Berg')?.handRaised ?? false, "Ann's raised hand", seconds: 45);

    step('guest 7. Sam is taken out. The call gets a new key and goes on with Ann.');
    final before = session.key.value;
    app.read(callNotesTabProvider.notifier).set(2);
    await settle(tester, 900);
    await tester.tap(find.byTooltip('Take Sam Lee out of the call'));
    await settle(tester, 400);
    await tester.tap(find.text('Take out'));
    await wait(() => person('Sam Lee') == null, 'Sam to be gone');
    await wait(() => session.key.value.madeAt > before.madeAt, 'the new key');
    expect(session.key.value.key, isNot(before.key));
    await settle(tester, 2500);
    await seen('Ann Berg');
    await session.setHandRaised(false); // app.mjs checks this with the new key

    step('guest 8. Aina leaves. Nobody of the team is left, so it ends for Ann too.');
    await wait(() => !(person('Ann Berg')?.handRaised ?? true), 'Ann to say that all is well with the new key', seconds: 45);
    await leaveCall(tester);
    await settle(tester, 1500);
    expect(app.read<ActiveCall?>(activeCallProvider), isNull);
    await waitFor(tester, find.text('Call again'), why: 'the meeting to be marked as over');

    step('guest 9. Back into the same meeting, as after a crash: the link still fits, and the call gets a new key.');
    // (Call again makes a new meeting, with a room and a link of its own.)
    final last = session.key.value;
    await app.read(activeCallProvider.notifier).join(meeting.target, meeting: meeting, mic: false);
    await wait(() => app.read(activeCallProvider)?.session.state.value.phase == CallPhase.live, 'the second call to be live', seconds: 60);
    final second = app.read(activeCallProvider)!.session as LiveKitCallSession;
    await wait(() => second.key.value.madeAt > last.madeAt, 'the second call to get a new key');
    expect(second.key.value.key, isNot(last.key));
    expect(second.room.name, roomName, reason: 'links are made for the name the call server gives the room');
    await waitFor(tester, find.text('Sam Lee wants to join'), why: 'Sam to ask again with the same link');
    await tester.tap(find.text('Let in').first);
    await wait(() => second.state.value.others.any((p) => p.name == 'Sam Lee' && p.cameraOn), 'Sam to be in the second call');
    await settle(tester, 1500);
    await leaveCall(tester);
    await settle(tester, 2500);
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 300);
  });
}
