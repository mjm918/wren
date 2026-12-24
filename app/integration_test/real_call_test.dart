// The real app in a real call: Aina starts a meeting, Mei joins with the
// code from a second device, both are in the same end-to-end encrypted call
// on the team's own call server.
//
// Needs the whole local team server (chat, sign-in and calls):
//
//   ../server/local-up.sh
//   flutter test integration_test/real_call_test.dart -d macos \
//     --dart-define=WREN_CALL_CODE="$(grep '^registration_token' ../server/.local/tuwunel.toml | cut -d'"' -f2)"
//
// Without the sign-up code the test is skipped. Microphone and camera stay
// off, so macOS does not ask for them; sound and picture are not tested here.
// A whole screen is shown once, where the system allows recording it.
import 'package:wren/backend/core_streams.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:livekit_client/livekit_client.dart' show RoomDebugMethods, TrackSource;
import 'package:wren/app_overrides.dart';
import 'package:wren/backend/matrix_records.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/features/board/board_state.dart';
import 'package:wren/features/board/board_view.dart';
import 'package:wren/features/meetings/call_chat.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/call_together.dart';
import 'package:wren/features/meetings/livekit_call.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/meetings/together_view.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;
import 'package:wren/widgets/controls.dart';

import 'support.dart';

const callServer = String.fromEnvironment('WREN_CALL_SERVER', defaultValue: 'localhost:8009');
const callCode = String.fromEnvironment('WREN_CALL_CODE');

/// Hands out one ticket that was fetched before.
class _OneTicket implements CallTicketSource {
  _OneTicket(this._ticket);
  final CallTicket _ticket;
  @override
  Future<CallTicket> ticket(String roomId) async => _ticket;
}

/// Gives a call that is on already.
class _Same implements CallConnector {
  _Same(this.session);
  final CallSession session;
  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async => session;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('Two people are in one encrypted call on the team\'s call server', skip: callCode.isEmpty, (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-call-');
    CallSession? meiCall;
    addTearDown(() async {
      await meiCall?.leave().timeout(const Duration(seconds: 10), onTimeout: () {});
      await rust.shutdown();
      await removeFolder(root);
    });
    final dirA = Directory('${root.path}/aina')..createSync();
    final dirB = Directory('${root.path}/mei')..createSync();
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final nameA = 'aina$stamp', nameB = 'mei$stamp';
    final passA = 'A-$stamp-Tz81-pw', passB = 'B-$stamp-Qr47-pw';
    final home = 'http://$callServer';
    final meiName = 'Mei $stamp';

    Future<ProviderContainer> openApp() async {
      await tester.pumpWidget(WrenRoot(key: UniqueKey(), overrides: await appOverrides(dataDir: dirA)));
      await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
      await tester.tap(find.descendant(of: find.byType(Sidebar), matching: find.text('Meetings')));
      await settle(tester, 600);
      return ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
    }

    Future<void> closeApp() async {
      await tester.pumpWidget(const SizedBox());
      await settle(tester, 300);
      await rust.shutdown().timeout(const Duration(seconds: 30), onTimeout: () => fail('Stopping the core took over 30 s'));
    }

    /// Joins from the sheet that asks about microphone and camera, with the
    /// microphone off.
    Future<ActiveCall> joinMuted(ProviderContainer app) async {
      await waitFor(tester, find.text('Join now'), why: 'the sheet before joining');
      await tester.tap(find.byWidgetPredicate((w) => w is WSwitch && w.label == 'Microphone' && w.value));
      await settle(tester, 300);
      await tester.tap(find.text('Join now'));
      final end = DateTime.now().add(const Duration(seconds: 60));
      ActiveCall? call;
      while (call?.session.state.value.phase != CallPhase.live) {
        if (DateTime.now().isAfter(end)) {
          await waitFor(tester, find.text('this never shows'), seconds: 1, why: 'the call to be live');
        }
        await tester.pump(const Duration(milliseconds: 100));
        try {
          call = app.read<ActiveCall?>(activeCallProvider);
        } on Object catch (e) {
          final live = ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
          fail('Could not read the call: ${e.toString().split('\n').first}. Same app state as at start: ${identical(live, app)}.');
        }
      }
      await settle(tester, 800);
      return call!;
    }

    step('call 1. Mei and Aina make accounts. Aina opens a chat with Mei.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    final mei = await rust.registerWithToken(homeserver: home, username: nameB, password: passB, registrationToken: callCode);
    await rust.setDisplayName(name: meiName);
    final teamRoom = await openTeamRoom();
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirA.path}/matrix', deviceName: 'Aina test device');
    final aina = await rust.registerWithToken(homeserver: home, username: nameA, password: passA, registrationToken: callCode);
    await openTeamRoom();
    final chat = await rust.createDm(userId: mei.userId);
    await rust.shutdown();

    step('call 2. Mei joins the chat and gets her pass for its call. She is first, so she makes the call key.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    expect((await rust.restore())?.userId, mei.userId);
    await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == chat && x.isInvite), why: 'Mei to see the invite');
    await rust.acceptInvite(roomId: chat);
    await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == chat && !x.isInvite), why: 'Mei to be in the chat');
    final meiTicket = await MatrixCallTickets(me: mei.userId, waitForKey: const Duration(seconds: 3)).ticket(chat);
    expect(meiTicket.url, startsWith('ws'));
    expect(callIdentity(meiTicket.token), isNotNull, reason: 'the pass names the device in the usual way');
    // Give her "this code is me" note a moment to reach the server.
    await Future<void>.delayed(const Duration(seconds: 2));
    await rust.shutdown();

    step('call 3. Aina opens the app and starts a meeting. She is alone in an encrypted call.');
    final app = await openApp();
    await tester.tap(find.text('Start a meeting'));
    var call = await joinMuted(app);
    final meeting = call.meeting!;
    expect(call.session.state.value.encrypted, isTrue, reason: 'the call runs with media encryption');
    expect(call.session.state.value.participants, hasLength(1));
    expect(find.textContaining('encrypted'), findsWidgets, reason: 'the call screen says it is encrypted');
    expect(find.textContaining('not encrypted'), findsNothing);
    final me = call.session.state.value.me!;
    debugPrint('CALL me: name=${me.name.replaceAll(stamp, '…')}');
    expect(me.name, contains(nameA), reason: 'my own tile shows my team name, not the call server\'s code');

    step('call 4. She leaves; the meeting is marked as over.');
    await leaveCall(tester);
    await settle(tester, 1500);
    expect(app.read<ActiveCall?>(activeCallProvider), isNull);
    await waitFor(tester, find.text('Call again'), why: 'the meeting to be marked as over once the last person left');

    step('call 5. Next call, same app: the call of her chat with Mei.');
    // The phone button of the chat does this with the microphone on; here it
    // stays off, so macOS does not ask for it during the test.
    await app.read(activeCallProvider.notifier).join(CallTarget(roomId: chat, title: meiName), mic: false);
    final liveEnd = DateTime.now().add(const Duration(seconds: 20));
    while (app.read<ActiveCall?>(activeCallProvider)?.session.state.value.phase != CallPhase.live) {
      if (DateTime.now().isAfter(liveEnd)) fail('Waited 20 s for the chat call to be live.');
      await tester.pump(const Duration(milliseconds: 100));
    }
    await settle(tester, 800);
    call = app.read<ActiveCall?>(activeCallProvider)!;
    expect(call.session.state.value.encrypted, isTrue);

    step('call 6. Mei joins from her device. Both see each other.');
    // (Her ticket is used without its live parts: those would talk to the
    // core, and this process runs Aina's core now.)
    final plain = CallTicket(url: meiTicket.url, token: meiTicket.token, e2eeKey: meiTicket.e2eeKey);
    meiCall = await LiveKitCallConnector(_OneTicket(plain), now: DateTime.now).join(CallTarget(roomId: chat, title: 'Aina'), mic: false);
    final end = DateTime.now().add(const Duration(seconds: 40));
    while (call.session.state.value.participants.length < 2 || meiCall.state.value.participants.length < 2) {
      if (DateTime.now().isAfter(end)) fail('Waited 40 s for both to see each other. Aina sees ${call.session.state.value.participants.length}, Mei sees ${meiCall.state.value.participants.length}.');
      await tester.pump(const Duration(milliseconds: 100));
    }
    await settle(tester, 1500);
    final other = call.session.state.value.others.single;
    debugPrint('CALL other: name=${other.name.replaceAll(stamp, '…')}');
    expect(other.name, meiName, reason: 'Mei shows with her team name, not a code');
    expect(find.textContaining(meiName), findsWidgets, reason: 'Mei is on the call screen');
    expect(call.session.state.value.encrypted, isTrue);
    expect(meiCall.state.value.encrypted, isTrue);

    step('call 7. Both use the same call key.');
    // Aina's device reads the room's key again: it is the one Mei made.
    final ainaKey = (await MatrixCallTickets(me: aina.userId).ticket(chat)).e2eeKey;
    expect(ainaKey, meiTicket.e2eeKey, reason: 'one key for everyone in the call');

    step('call 8. A raised hand reaches the other side.');
    await call.session.setHandRaised(true);
    final handEnd = DateTime.now().add(const Duration(seconds: 15));
    while (!(meiCall.state.value.others.firstOrNull?.handRaised ?? false)) {
      if (DateTime.now().isAfter(handEnd)) fail('Waited 15 s for Mei to see Aina\'s raised hand. Aina\'s own view: ${call.session.state.value.me?.handRaised}, problem: ${call.session.state.value.problem}');
      await tester.pump(const Duration(milliseconds: 100));
    }

    step('call 8b. They chat, open a mind map and draw on it at the same time.');
    final meiSide = ProviderContainer(overrides: [callConnectorProvider.overrideWithValue(_Same(meiCall))]);
    addTearDown(meiSide.dispose);
    await meiSide.read(activeCallProvider.notifier).join(CallTarget(roomId: chat, title: 'Aina'), mic: false);
    meiSide
      ..listen(callChatProvider, (_, _) {})
      ..listen(callTogetherProvider, (_, _) {});
    Future<void> soon(bool Function() ok, String why) async {
      final end = DateTime.now().add(const Duration(seconds: 15));
      while (!ok()) {
        if (DateTime.now().isAfter(end)) fail('Waited 15 s for $why.');
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    final ownId = call.session.state.value.me!.id, meiId = meiCall.state.value.me!.id;
    await tester.tap(find.byTooltip('Chat'));
    await settle(tester, 600);
    await meiSide.read(callChatProvider.notifier).send('Hello from Mei');
    await waitFor(tester, find.text('Hello from Mei'), why: 'Mei\'s line in the chat');
    await app.read(callChatProvider.notifier).send('Hello back ${'long ' * 700}'.trim());
    await soon(() => meiSide.read(callChatProvider).lines.length == 2, 'Aina\'s long line at Mei\'s');
    expect(meiSide.read(callChatProvider).lines.last.text, app.read(callChatProvider).lines.last.text);

    // A message for one device: only that one takes it.
    final forMei = <CallMessage>[], big = 'x' * 200000;
    final listen = meiCall.messages.where((m) => m.topic == 'probe').listen(forMei.add);
    await call.session.send('probe', {'n': 1}, to: 'somebody-else');
    await call.session.send('probe', {'n': 2, 'big': big}, to: meiId);
    await soon(() => forMei.isNotEmpty, 'the large message for Mei');
    await settle(tester, 500);
    expect(forMei.map((m) => m.data['n']), [2]);
    expect(forMei.single.from, ownId);
    expect(forMei.single.data['big'], big, reason: 'cut into pieces and put together again');
    await listen.cancel();

    final board = await app.read(boardRepositoryProvider).createBoard(title: 'Plan $stamp');
    final keep = app.listen(boardsProvider, (_, _) {});
    await soon(() => app.read(boardProvider(board.id)) != null, 'the new mind map');
    await app.read(callTogetherProvider.notifier).open(TogetherKind.board, board.id);
    await soon(() => meiSide.read(callTogetherProvider)?.id == board.id, 'the mind map to open at Mei\'s');
    await waitFor(tester, find.byType(BoardView), why: 'the mind map on the call screen');
    final meiLink = CallBoardLink(meiCall, board.id, secret: () => board.secret);
    final ainaLink = CallBoardLink(call.session, board.id, secret: () => board.secret);
    final drawn = <Map<String, dynamic>>[];
    final watch = ainaLink.messages.listen((m) => drawn.add(m.data));
    await settle(tester, 300);
    final clock = Stopwatch()..start();
    for (var i = 0; i < 20; i++) {
      await meiLink.send({'t': 'probe', 'i': i}, fast: true);
    }
    await soon(() => drawn.where((d) => d['t'] == 'probe').length >= 15, 'Mei\'s quick moves');
    debugPrint('CALL 20 quick moves: ${drawn.where((d) => d['t'] == 'probe').length} came, in ${clock.elapsedMilliseconds} ms');
    await watch.cancel();
    keep.close();
    await app.read(callTogetherProvider.notifier).close();
    await soon(() => meiSide.read(callTogetherProvider) == null, 'the mind map to close at Mei\'s');
    expect(tester.takeException(), isNull);

    step('call 8c. Aina\'s network drops for a moment, twice. The call goes on each time.');
    // The library says "disconnected" for a moment then. The first time only
    // the line to the server is new, the second time everything is.
    await app.read(callTogetherProvider.notifier).open(TogetherKind.board, board.id);
    await soon(() => meiSide.read(callTogetherProvider)?.id == board.id, 'the mind map to open at Mei\'s again');
    final session = call.session as LiveKitCallSession;
    for (final all in [false, true]) {
      final phases = <CallPhase>[];
      void look() => phases.add(session.state.value.phase);
      session.state.addListener(look);
      await session.room.sendSimulateScenario(signalReconnect: !all, fullReconnect: all);
      await soon(() => phases.contains(CallPhase.reconnecting) && phases.last == CallPhase.live, 'the call to be back (it went ${phases.toSet().map((p) => p.name)})');
      session.state.removeListener(look);
      expect(phases, isNot(contains(CallPhase.ended)));
      expect(app.read<ActiveCall?>(activeCallProvider)?.session, same(session), reason: 'still the same call');
      await soon(() => session.state.value.others.any((p) => p.id == meiId && p.ready), 'Mei to be there again');
      await soon(() => meiCall!.state.value.others.any((p) => p.id == ownId && p.ready), 'Aina to be there again for Mei');
      await soon(() => meiSide.read(callTogetherProvider)?.id == board.id, 'the mind map to be open at Mei\'s after that');
      final word = 'After the drop ${all ? 2 : 1}';
      await meiSide.read(callChatProvider.notifier).send(word);
      await soon(() => app.read(callChatProvider).lines.any((l) => l.text == word), 'Mei\'s line after the drop');
      await app.read(callChatProvider.notifier).send('$word, too');
      await soon(() => meiSide.read(callChatProvider).lines.any((l) => l.text == '$word, too'), 'Aina\'s line after the drop');
    }
    expect(app.read(callChatProvider).lines.map((l) => l.id).toSet().length, app.read(callChatProvider).lines.length, reason: 'no line twice');
    expect(meiSide.read(callChatProvider).lines.length, 6, reason: 'no line twice at Mei\'s');
    await app.read(callTogetherProvider.notifier).close();
    await soon(() => meiSide.read(callTogetherProvider) == null, 'the mind map to close at Mei\'s again');
    expect(tester.takeException(), isNull);

    step('call 8d. Aina shows her whole screen. Mei gets it; a Mac sends it through its video chip.');
    // Only where the system lets this test record the screen. How many
    // pictures a second arrive is not looked at: that depends on what moves.
    final wholeScreens = (await session.screenSources()).where((s) => s.whole).toList();
    if (wholeScreens.isNotEmpty) await session.shareScreens([wholeScreens.first]);
    if (wholeScreens.isNotEmpty && session.state.value.problem == null) {
      await soon(() => meiCall!.state.value.screens.any((s) => s.ownerId == ownId && s.whole), 'Aina\'s screen at Mei\'s');
      final shown = session.room.localParticipant!.videoTrackPublications.where((p) => p.source == TrackSource.screenShareVideo).single;
      debugPrint('CALL the screen goes out as ${shown.track?.codec}');
      if (Platform.isMacOS) expect(shown.track?.codec, 'h264');
      await session.stopSharing();
      await soon(() => meiCall!.state.value.screens.isEmpty, 'the screen to be gone at Mei\'s');
    } else {
      debugPrint('CALL the screen could not be recorded here, so showing it was not tried');
    }
    expect(tester.takeException(), isNull);

    step('call 9. Mei leaves; Aina is alone again, then leaves too.');
    await meiCall.leave();
    meiCall = null;
    final aloneEnd = DateTime.now().add(const Duration(seconds: 30));
    while (call.session.state.value.participants.length != 1) {
      if (DateTime.now().isAfter(aloneEnd)) fail('Waited 30 s for Mei to be gone from Aina\'s call.');
      await tester.pump(const Duration(milliseconds: 100));
    }
    await leaveCall(tester);
    await settle(tester, 1500);
    expect(app.read<ActiveCall?>(activeCallProvider), isNull);
    await closeApp();

    step('call 10. Mei picks Aina\'s meeting from the team list: she is put in its room and gets a pass.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    expect((await rust.restore())?.userId, mei.userId);
    await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == teamRoom), why: 'the team room on Mei\'s device');
    final store = MatrixRecordStore(me: mei.userId, openRoom: () async => RustRecordRoom(teamRoom));
    await store.ready().timeout(const Duration(seconds: 60), onTimeout: () => fail('Loading the team data on Mei\'s device took over 60 s'));
    await until(store.watch(meetingKind), (rs) => rs.any((r) => r.data['code'] == meeting.code), seconds: 60, why: 'Mei to get the meeting');
    final pass = await MatrixCallTickets(
      me: mei.userId,
      enterRoom: (roomId) => enterMeetingRoom(store, roomId),
      waitForKey: const Duration(seconds: 2),
    ).ticket(meeting.roomId);
    expect(pass.url, startsWith('ws'));
    await store.dispose().timeout(const Duration(seconds: 10), onTimeout: () {});
    await rust.shutdown();
  });
}
