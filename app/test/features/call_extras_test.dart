// What people do together in a call, besides talking: chat, a doc for
// everyone, remote control, the small floating window, leaving.
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/docs/doc_editor.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/meetings/call_chat.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/call_stage.dart';
import 'package:wren/features/meetings/call_together.dart';
import 'package:wren/features/meetings/call_view.dart';
import 'package:wren/features/meetings/call_wire.dart';
import 'package:wren/features/meetings/floating_call.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/meetings/recording/recording_jobs.dart';
import 'package:wren/features/meetings/recording/recording_state.dart';
import 'package:wren/features/meetings/recording/recordings.dart';
import 'package:wren/features/meetings/remote_control.dart';
import 'package:wren/features/meetings/together_view.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';

import '../fakes/fake_call.dart';
import 'recording_fakes.dart';

final now = DateTime(2026, 12, 7, 11, 12, 41);

Future<void> wait(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

ProviderContainer scope(WidgetTester t) => ProviderScope.containerOf(t.element(find.byType(AppShell)));

/// The whole app, with me in a call on [me].
Future<ProviderContainer> openApp(WidgetTester t, FakeDevice me, {Size size = const Size(1440, 900), List<Override> overrides = const []}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        clockProvider.overrideWithValue(() => now),
        sectionProvider.overrideWith(() => Val(Section.meetings)),
        callConnectorProvider.overrideWithValue(FakeCallConnector(me)),
        showAppProvider.overrideWithValue(() async {}),
        ...overrides,
      ],
      child: const WrenApp(home: AppShell()),
    ),
  );
  await wait(t, 500);
  final c = scope(t);
  await c.read(activeCallProvider.notifier).join(const CallTarget(roomId: 'r', title: 'Pricing review'));
  await wait(t, 900);
  return c;
}

Future<void> close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

/// A device with the app's own logic but without a screen.
Future<ProviderContainer> headless(FakeDevice d, {List<Override> overrides = const []}) async {
  final c = ProviderContainer(
    overrides: [clockProvider.overrideWithValue(() => now), callConnectorProvider.overrideWithValue(FakeCallConnector(d)), showAppProvider.overrideWithValue(() async {}), ...overrides],
  );
  await c.read(activeCallProvider.notifier).join(const CallTarget(roomId: 'r', title: 'Pricing review'));
  return c;
}

class FakeHands implements ScreenHands {
  final did = <String>[];
  @override
  void moveTo(double x, double y) => did.add('move ${x.toStringAsFixed(2)} ${y.toStringAsFixed(2)}');
  @override
  void button(int button, bool down) => did.add('button $button ${down ? 'down' : 'up'}');
  @override
  void scroll(double dx, double dy) => did.add('scroll $dx $dy');
  @override
  void key(int usage, bool down) => did.add('key ${usage.toRadixString(16)} ${down ? 'down' : 'up'}');
  @override
  void release() => did.add('release');
  @override
  void close() => did.add('close');
}

class FakeDriver implements HandsDriver {
  FakeDriver({this.ok = true});
  bool ok;
  int asked = 0;
  final opened = <String>[];
  final hands = FakeHands();
  @override
  bool get supported => true;
  @override
  bool allowed({bool ask = false}) {
    if (ask) asked++;
    return ok;
  }

  @override
  ScreenHands open(String screenId) {
    opened.add(screenId);
    return hands;
  }
}

const wholeScreen = ScreenSource(id: '1', name: 'Built-in display', whole: true);
const oneWindow = ScreenSource(id: '7', name: 'Price sheet', whole: false);

void main() {
  group('Chat', () {
    testWidgets('what I write reaches everybody, and what they write counts until I look', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka');
      final c = await openApp(t, me);
      final other = await headless(mei);
      other.listen(callChatProvider, (_, _) {});

      await other.read(callChatProvider.notifier).send('Here is the link: https://example.com/a_(b).');
      await wait(t, 200);
      expect(c.read(callChatProvider).unread, 1);
      expect(find.descendant(of: find.byType(CountMark), matching: find.text('1')), findsOneWidget);

      await t.tap(find.byTooltip('Chat'));
      await wait(t, 600);
      expect(c.read(callChatProvider).unread, 0);
      expect(find.byType(CountMark), findsNothing);
      expect(find.textContaining('Here is the link'), findsOneWidget);

      await t.enterText(find.descendant(of: find.byType(CallChatPanel), matching: find.byType(TextField)), 'Thanks!');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await wait(t, 300);
      expect(other.read(callChatProvider).lines.last.text, 'Thanks!');
      expect(other.read(callChatProvider).lines.last.name, 'Aina Rahman');
      expect(find.text('Thanks!'), findsOneWidget);
      expect(t.takeException(), isNull);
      other.dispose();
      await close(t);
    });

    test('somebody who comes in later gets the lines from before, once and in order', () async {
      final call = FakeCall();
      final a = await headless(call.join('a', 'Aina')), b = await headless(call.join('b', 'Ben'));
      for (final c in [a, b]) {
        c.listen(callChatProvider, (_, _) {});
      }
      await a.read(callChatProvider.notifier).send('one');
      await b.read(callChatProvider.notifier).send('two');
      await a.read(callChatProvider.notifier).send('three');
      final c = await headless(call.join('c', 'Cai'));
      c.listen(callChatProvider, (_, _) {});
      // The late one is heard only after the others have seen it come in.
      call.changed();
      await Future<void>.delayed(Duration.zero);
      call.join('guest-1', 'Sam', guest: true);
      await Future<void>.delayed(Duration.zero);
      expect(a.read(callChatProvider).lines.map((l) => l.text), ['one', 'two', 'three']);
      expect(call.find('a')!.sent.where((s) => s.to == 'c' && s.topic == 'chat').map((s) => s.data['text']), ['one', 'three']);
      expect(call.find('b')!.sent.where((s) => s.to == 'guest-1' && s.topic == 'chat').map((s) => s.data['text']), ['two']);
      for (final x in [a, b, c]) {
        x.dispose();
      }
    });

    test('broken, empty, too long and repeated lines are dropped', () async {
      final call = FakeCall();
      final a = await headless(call.join('a', 'Aina'));
      final b = call.join('b', 'Ben');
      a.listen(callChatProvider, (_, _) {});
      for (final data in <Map<String, dynamic>>[
        {'id': '1', 'text': 'ok', 'at': 1},
        {'id': '1', 'text': 'again', 'at': 1},
        {'id': '2', 'text': '   ', 'at': 1},
        {'id': '3', 'text': 'x' * 4001, 'at': 1},
        {'id': 4, 'text': 'x', 'at': 1},
        {'id': '5', 'text': 'x'},
      ]) {
        await b.send('chat', data);
      }
      await Future<void>.delayed(Duration.zero);
      expect(a.read(callChatProvider).lines.map((l) => l.text), ['ok']);
      a.dispose();
    });
  });

  group('A doc for everyone', () {
    testWidgets('opens for the others too, is shared with the team in the call, and closes for all', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka');
      call.join('guest-1', 'Sam', guest: true);
      final shared = <Set<String>>[];
      final c = await openApp(t, me, overrides: [callTogetherShareProvider.overrideWithValue((kind, id, people) async => shared.add(people))]);
      final other = await headless(mei);
      other.listen(callTogetherProvider, (_, _) {});

      await t.tap(find.byTooltip('More'));
      await wait(t, 400);
      await t.tap(find.text('Write a doc'));
      await wait(t, 600);
      expect(find.text('Write a doc together'), findsOneWidget);
      expect(find.textContaining('Guests cannot see it.'), findsOneWidget);
      await t.tap(find.text('New doc'));
      await wait(t, 1500);
      expect(find.byType(TogetherView), findsOneWidget);
      expect(find.byType(DocEditor), findsOneWidget);
      expect(shared.single, {'@mei:x'}, reason: 'the guest has no account');
      final open = other.read(callTogetherProvider)!;
      expect(open.mine, isFalse);
      expect(me.sent.where((s) => s.topic == 'together').every((s) => !'${s.data}'.contains('Pricing')), isTrue, reason: 'guests get this too');

      // A teammate who comes in later gets it too.
      call.join('dan', 'Daniel Okafor');
      await wait(t, 300);
      expect(shared.last, {'@dan:x'});
      expect(me.sent.where((s) => s.topic == 'together' && s.to == 'dan').length, 1);

      await t.tap(find.text('Close for everyone'));
      await wait(t, 600);
      expect(find.byType(TogetherView), findsNothing);
      expect(other.read(callTogetherProvider), isNull);
      expect(c.read(callTogetherProvider), isNull);
      expect(t.takeException(), isNull);
      other.dispose();
      await close(t);
    });

    testWidgets('one that somebody else opened can be put away and brought back; a guest cannot open one', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka');
      final guest = call.join('guest-1', 'Sam', guest: true);
      final c = await openApp(t, me);
      c.listen(docsProvider, (_, _) {});
      await wait(t, 300);
      final docId = c.read(togetherItemsProvider(TogetherKind.doc)).first.id;
      await guest.send('together', {'kind': 'doc', 'id': docId, 'open': true});
      await wait(t, 300);
      expect(c.read(callTogetherProvider), isNull);

      await mei.send('together', {'kind': 'doc', 'id': docId, 'open': true});
      await wait(t, 1200);
      expect(find.byType(DocEditor), findsOneWidget);
      await t.tap(find.text('Hide'));
      await wait(t, 500);
      expect(find.byType(DocEditor), findsNothing);
      await t.tap(find.byTooltip('More'));
      await wait(t, 400);
      await t.tap(find.text('Show the doc again'));
      await wait(t, 1200);
      expect(find.byType(DocEditor), findsOneWidget);

      // Mei goes: the call shows the people again.
      await mei.leave();
      await wait(t, 600);
      expect(find.byType(DocEditor), findsNothing);
      expect(t.takeException(), isNull);
      await close(t);
    });
  });

  group('Remote control', () {
    test('only after a yes, only with its secret, and only until it ends', () async {
      final call = FakeCall();
      final dan = call.join('dan', 'Daniel Okafor'), mei = call.join('mei', 'Mei Tanaka'), eve = call.join('eve', 'Eve');
      final driver = FakeDriver();
      final sharer = await headless(dan, overrides: [handsDriverProvider.overrideWithValue(driver)]);
      final viewer = await headless(mei);
      sharer.listen(remoteControlProvider, (_, _) {});
      viewer.listen(remoteControlProvider, (_, _) {});
      Future<void> settle() => Future<void>.delayed(Duration.zero);
      await dan.shareScreens([wholeScreen, oneWindow]);
      final screen = mei.state.value.screens.firstWhere((s) => s.whole);
      final window = mei.state.value.screens.firstWhere((s) => !s.whole);
      final hands = driver.hands;
      final v = viewer.read(remoteControlProvider.notifier), s = sharer.read(remoteControlProvider.notifier);

      expect(v.canAsk(window), isFalse, reason: 'a single window cannot be controlled');
      // Without asking, nothing happens.
      await mei.send('control', {'type': 'do', 'x': 'AAAA'}, to: 'dan');
      await settle();
      expect(hands.did, isEmpty);

      v.ask(screen);
      await settle();
      expect(sharer.read(remoteControlProvider).request!.name, 'Mei Tanaka');
      v.moveTo(const Offset(.5, .5));
      await settle();
      expect(hands.did, isEmpty, reason: 'not answered yet');
      s.allow();
      await settle();
      expect(driver.opened, ['1']);
      expect(viewer.read(remoteControlProvider).holding!.name, 'Daniel Okafor');
      expect(viewer.read(remoteControlProvider).holding!.screen, screen.id);

      v
        ..moveTo(const Offset(.25, .75))
        ..button(const Offset(.25, .75), 0, true)
        ..button(const Offset(.25, .75), 0, false)
        ..scroll(const Offset(0, 12))
        ..key(0x04, true)
        ..key(0x04, false);
      await settle();
      expect(hands.did, ['move 0.25 0.75', 'move 0.25 0.75', 'button 0 down', 'move 0.25 0.75', 'button 0 up', 'scroll 0.0 12.0', 'key 4 down', 'key 4 up']);

      // What was typed cannot be read by the others in the call.
      final did = mei.sent.where((m) => m.topic == 'control' && m.data['type'] == 'do').skip(1).toList();
      expect(did.length, 6);
      expect(did.every((m) => m.data.keys.toSet().difference({'type', 'x'}).isEmpty && !'${m.data}'.contains('down')), isTrue);

      // The same again, from Mei or from someone else, and made-up ones.
      hands.did.clear();
      for (final m in did) {
        await mei.send('control', m.data, to: 'dan');
        await eve.send('control', m.data, to: 'dan');
      }
      await eve.send('control', {'type': 'do', 'x': SealedBox(List.filled(32, 7), 'control').lock('eve', {'type': 'key', 'n': 99, 'k': 4, 'down': true})}, to: 'dan');
      await mei.send('control', {'type': 'do', 'x': 'bm90IGxvY2tlZCBhdCBhbGwsIGJ1dCBsb25nIGVub3VnaA=='}, to: 'dan');
      await settle();
      expect(hands.did, isEmpty);
      // Nobody else can start while Mei has it.
      await eve.send('control', {'type': 'ask', 'screen': screen.id, 'key': PairKey().public}, to: 'dan');
      await settle();
      expect(dan.sent.last.data['type'], 'no');
      expect(sharer.read(remoteControlProvider).controller!.name, 'Mei Tanaka');

      s.takeBack();
      await settle();
      expect(hands.did, ['release', 'close']);
      expect(viewer.read(remoteControlProvider).note, 'Daniel took the control back.');
      hands.did.clear();
      await mei.send('control', did.last.data, to: 'dan');
      await settle();
      expect(hands.did, isEmpty, reason: 'the old secret is worth nothing');
      sharer.dispose();
      viewer.dispose();
    });

    test('ends when the screen is not shown any more, and a guest can never ask', () async {
      final call = FakeCall();
      final dan = call.join('dan', 'Daniel Okafor'), mei = call.join('mei', 'Mei Tanaka');
      final guest = call.join('guest-1', 'Sam', guest: true);
      final driver = FakeDriver();
      final sharer = await headless(dan, overrides: [handsDriverProvider.overrideWithValue(driver)]);
      final viewer = await headless(mei);
      sharer.listen(remoteControlProvider, (_, _) {});
      viewer.listen(remoteControlProvider, (_, _) {});
      Future<void> settle() => Future<void>.delayed(Duration.zero);
      await dan.shareScreens([wholeScreen]);
      final screen = mei.state.value.screens.single;
      await guest.send('control', {'type': 'ask', 'screen': screen.id, 'key': PairKey().public}, to: 'dan');
      await settle();
      expect(sharer.read(remoteControlProvider).request, isNull);

      viewer.read(remoteControlProvider.notifier).ask(screen);
      await settle();
      sharer.read(remoteControlProvider.notifier).allow();
      await settle();
      expect(sharer.read(remoteControlProvider).controller, isNotNull);
      await dan.stopSharing();
      await settle();
      expect(sharer.read(remoteControlProvider).controller, isNull);
      expect(driver.hands.did, ['release', 'close']);
      expect(viewer.read(remoteControlProvider).holding, isNull);
      expect(viewer.read(remoteControlProvider).note, 'Daniel stopped sharing.');
      sharer.dispose();
      viewer.dispose();
    });

    testWidgets('the person who shares is asked in any part of the app, and can stop it there', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka');
      final driver = FakeDriver(ok: false);
      final c = await openApp(t, me, overrides: [handsDriverProvider.overrideWithValue(driver)]);
      await me.shareScreens([wholeScreen]);
      c.read(sectionProvider.notifier).set(Section.calendar);
      await wait(t, 600);
      await mei.send('control', {'type': 'ask', 'screen': me.shown.keys.single, 'key': PairKey().public}, to: 'me');
      await wait(t, 400);
      expect(find.text('Let Mei control your screen?'), findsOneWidget);
      await t.tap(find.text('Allow'));
      await wait(t, 300);
      expect(driver.asked, 1);
      expect(find.textContaining('Accessibility'), findsOneWidget, reason: 'the system said no');
      expect(driver.opened, isEmpty);
      driver.ok = true;
      await t.tap(find.text('Allow'));
      await wait(t, 300);
      expect(find.text('Mei Tanaka controls your screen'), findsOneWidget);
      await t.tap(find.text('Stop'));
      await wait(t, 300);
      expect(find.text('Mei Tanaka controls your screen'), findsNothing);
      expect(driver.hands.did, ['release', 'close']);
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('my mouse and keys go to the picture of the screen, and nowhere else', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), dan = call.join('dan', 'Daniel Okafor');
      await openApp(t, me);
      await dan.shareScreens([wholeScreen]);
      await wait(t, 700);
      await t.tap(find.text('Ask to control'));
      await wait(t, 300);
      expect(find.text('Asking Daniel…'), findsOneWidget);
      final his = PairKey();
      final box = his.agree(me.sent.lastWhere((m) => m.data['type'] == 'ask').data['key'], 'control')!;
      List<Map<String, dynamic>> did() => [
        for (final m in me.sent)
          if (m.data['type'] == 'do') ?box.open('me', m.data['x']),
      ];
      await dan.send('control', {'type': 'yes', 'screen': dan.shown.keys.single, 'key': his.public, 'mac': true}, to: 'me');
      await wait(t, 400);
      expect(find.text('You control Daniel\'s screen'), findsOneWidget);
      me.sent.clear();

      // The picture is 16:10 in the middle of the tile, with bars beside it.
      final tile = t.getRect(find.byWidgetPredicate((w) => w is CallTile && w.screenIcon));
      final wide = tile.width / tile.height > 1.6;
      final w = wide ? tile.height * 1.6 : tile.width, h = wide ? tile.height : tile.width / 1.6;
      final picture = Rect.fromCenter(center: tile.center, width: w, height: h);
      await t.tapAt(picture.topLeft + Offset(w * .25, h * .5));
      await t.sendKeyEvent(LogicalKeyboardKey.keyA);
      await wait(t, 200);
      final down = did().firstWhere((m) => m['type'] == 'btn');
      expect(down['x'] as double, closeTo(.25, .01));
      expect(down['y'] as double, closeTo(.5, .01));
      expect(did().where((m) => m['type'] == 'key').map((m) => m['k']), [4, 4]);

      // Beside the picture is not on the screen.
      me.sent.clear();
      await t.tapAt(wide ? tile.centerLeft + const Offset(4, 0) : tile.topLeft + const Offset(40, 4));
      await wait(t, 200);
      expect(did().where((m) => m['type'] == 'btn'), isEmpty);
      final scroll = TestPointer(1, PointerDeviceKind.mouse)..hover(picture.center);
      await t.sendEventToBinding(scroll.scroll(const Offset(0, 40)));
      await wait(t, 200);
      expect(did().firstWhere((m) => m['type'] == 'wheel')['dy'], 40);

      await t.tap(find.text('Stop'));
      await wait(t, 300);
      expect(me.sent.last.data['type'], 'end');
      expect(find.text('Ask to control'), findsOneWidget);
      expect(t.takeException(), isNull);
      await close(t);
    });
  });

  group('Several screens', () {
    testWidgets('two people show theirs at the same size; one is made large, and Esc puts it back', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka'), dan = call.join('dan', 'Daniel Okafor');
      final c = await openApp(t, me);
      await mei.shareScreens([wholeScreen]);
      await wait(t, 600);
      await dan.shareScreens([wholeScreen, oneWindow]);
      await wait(t, 700);
      Rect tile(String label) => t.getRect(find.byWidgetPredicate((w) => w is CallTile && w.label == label));
      expect(find.byWidgetPredicate((w) => w is CallTile && w.screenIcon), findsNWidgets(3));
      // A new one joins the others. It does not push them away.
      expect(tile('Daniel\'s window').size, tile('Mei\'s screen').size);
      expect(tile('Daniel\'s screen').size, tile('Mei\'s screen').size);
      expect(find.byTooltip('Enlarge'), findsNWidgets(3));

      // The button at the top left of a screen makes it large. The others are small tiles then.
      await t.tapAt(tile('Mei\'s screen').topLeft + const Offset(24, 24));
      await wait(t, 700);
      expect(tile('Mei\'s screen').width, greaterThan(tile('Daniel\'s window').width * 2));
      expect(find.byTooltip('Back to normal size'), findsOneWidget);
      // A click on a small one makes that one large instead.
      await t.tapAt(tile('Daniel\'s window').center);
      await wait(t, 700);
      expect(tile('Daniel\'s window').width, greaterThan(tile('Mei\'s screen').width * 2));

      // Esc first closes what lies over the meeting. Only then it puts the screen back.
      c.read(paletteOpenProvider.notifier).set(true);
      await wait(t, 400);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(t, 400);
      expect(c.read(paletteOpenProvider), isFalse);
      // That Esc was for the search box.
      expect(tile('Daniel\'s window').width, greaterThan(tile('Mei\'s screen').width * 2));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(t, 700);
      expect(tile('Daniel\'s window').size, tile('Mei\'s screen').size);
      expect(find.byTooltip('Back to normal size'), findsNothing);
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('remote control goes on while its screen is made large and put back; its clicks and Esc stay its own', (
      t,
    ) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman');
      final mei = call.join('mei', 'Mei Tanaka'), dan = call.join('dan', 'Daniel Okafor');
      await openApp(t, me);
      await mei.shareScreens([wholeScreen]);
      await dan.shareScreens([wholeScreen]);
      await wait(t, 700);
      Rect tile(String label) => t.getRect(find.byWidgetPredicate((w) => w is CallTile && w.label == label));
      expect(find.text('Ask to control'), findsNWidgets(2), reason: 'on each screen at normal size');
      await t.tap(find.text('Ask to control').last);
      await wait(t, 300);
      final his = PairKey();
      final box = his.agree(me.sent.lastWhere((m) => m.data['type'] == 'ask').data['key'], 'control')!;
      List<Map<String, dynamic>> did(String type) => [
        for (final m in me.sent)
          if (m.data['type'] == 'do') ?box.open('me', m.data['x']),
      ].where((m) => m['type'] == type).toList();
      final yes = {'type': 'yes', 'screen': dan.shown.keys.single, 'key': his.public, 'mac': true};
      await dan.send('control', yes, to: 'me');
      await wait(t, 400);
      expect(find.text('You control Daniel\'s screen'), findsOneWidget);
      final normal = tile('Daniel\'s screen');
      expect(normal.size, tile('Mei\'s screen').size);

      // The stage's button is not part of his screen.
      await t.tapAt(normal.topLeft + const Offset(24, 24));
      await wait(t, 700);
      final large = tile('Daniel\'s screen');
      expect(large.width, greaterThan(tile('Mei\'s screen').width * 2));
      expect(did('btn'), isEmpty, reason: 'the click on the button was not for his computer');
      expect(find.text('You control Daniel\'s screen'), findsOneWidget);

      // A double-click on the picture and Esc are for his computer. The size stays.
      await t.tapAt(large.center);
      await t.pump(const Duration(milliseconds: 100));
      await t.tapAt(large.center);
      await wait(t, 500);
      expect(did('btn').length, 4, reason: 'two clicks, down and up');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(t, 500);
      expect(did('key').map((m) => m['k']), [0x29, 0x29]);
      expect(tile('Daniel\'s screen'), large);

      await t.tap(find.byTooltip('Back to normal size'));
      await wait(t, 700);
      expect(tile('Daniel\'s screen'), normal);
      expect(find.text('You control Daniel\'s screen'), findsOneWidget);
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('a doc next to a shown screen has the button in its own bar', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka');
      final c = await openApp(t, me);
      c.listen(docsProvider, (_, _) {});
      await wait(t, 300);
      final doc = c.read(togetherItemsProvider(TogetherKind.doc)).first.id;
      await mei.send('together', {'kind': 'doc', 'id': doc, 'open': true});
      await wait(t, 1200);
      final alone = t.getRect(find.byType(TogetherView));
      expect(find.byType(ResizeButton), findsNothing, reason: 'the only thing shown is large already');

      await mei.shareScreens([wholeScreen]);
      await wait(t, 700);
      Rect screen() => t.getRect(find.byWidgetPredicate((w) => w is CallTile && w.label == 'Mei\'s screen'));
      final half = t.getRect(find.byType(TogetherView));
      expect(half.size, screen().size, reason: 'the doc and the screen share the large place');
      expect(find.byType(DocEditor), findsOneWidget);
      expect(find.byTooltip('Enlarge'), findsNWidgets(2));
      final inBar = find.descendant(of: find.byType(TogetherView), matching: find.byType(ResizeButton));
      expect(t.getRect(inBar).overlaps(t.getRect(find.widgetWithText(WButton, 'Hide'))), isFalse);

      await t.tap(inBar);
      await wait(t, 700);
      expect(t.getRect(find.byType(TogetherView)), alone);
      expect(screen().width, lessThan(alone.width / 2), reason: 'the screen is a small tile now');
      expect(find.byType(DocEditor), findsOneWidget);
      await t.tap(find.descendant(of: find.byType(TogetherView), matching: find.byTooltip('Back to normal size')));
      await wait(t, 700);
      expect(t.getRect(find.byType(TogetherView)), half);
      expect(screen().size, half.size);
      expect(t.takeException(), isNull);
      await close(t);
    });
  });

  group('Recording', () {
    testWidgets('it starts under More, everybody sees it, and leaving says it is saved', (t) async {
      final dir = Directory.systemTemp.createTempSync('wren-rec-ui-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final recorder = FakeRecorder(), store = MemoryRecordStore(me: '@me:x');
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka');
      final other = await headless(mei);
      other.listen(callRecordingProvider, (_, _) {});
      final c = await openApp(
        t,
        me,
        overrides: [
          callRecorderProvider.overrideWithValue(recorder),
          recordingShelfProvider.overrideWithValue(RecordingShelf(dir)),
          recordingNotesProvider.overrideWithValue(RecordingNotes(store)),
          recordingRoomProvider.overrideWithValue(FakeRecordingRoom(dir)),
        ],
      );
      expect(find.text('Recording'), findsNothing);
      await t.tap(find.byTooltip('More'));
      await wait(t, 400);
      await t.tap(find.text('Record meeting'));
      await wait(t, 600);
      expect(c.read(callRecordingProvider).mine, isTrue);
      expect(find.text('Recording'), findsOneWidget);
      expect(find.byTooltip('You record this meeting'), findsOneWidget);
      expect(find.textContaining('is recording this meeting'), findsNothing, reason: 'I know, I pressed it');
      expect(other.read(callRecordingProvider).on, isTrue);
      expect(other.read(callRecordingProvider).by, 'Aina Rahman');

      await t.tap(find.text('Leave').first);
      await wait(t, 500);
      expect(find.textContaining('Your recording stops and is saved.'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await wait(t, 500);

      await t.tap(find.byTooltip('More'));
      await wait(t, 400);
      expect(find.text('Record meeting'), findsNothing);
      await t.tap(find.text('Stop recording'));
      await wait(t, 600);
      expect(recorder.on, isFalse);
      expect(find.text('Recording'), findsNothing);
      expect(other.read(callRecordingProvider).on, isFalse);
      expect(t.takeException(), isNull);
      other.dispose();
      await close(t);
    });

    testWidgets('when somebody else records, I am told in any part of the app', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman'), mei = call.join('mei', 'Mei Tanaka');
      final c = await openApp(t, me);
      await t.tap(find.text('Messenger'));
      await wait(t, 600);
      await mei.send('rec', {'on': true, 'sec': 0});
      await wait(t, 600);
      expect(find.text('Mei Tanaka is recording this meeting for the team'), findsOneWidget);
      expect(find.byTooltip('Mei Tanaka records this meeting'), findsOneWidget, reason: 'the dot in the small window');
      await t.tap(find.text('OK'));
      await wait(t, 400);
      expect(find.textContaining('is recording this meeting'), findsNothing);

      c.read(sectionProvider.notifier).set(Section.meetings);
      await wait(t, 700);
      expect(find.text('Recording'), findsOneWidget);
      await t.tap(find.byTooltip('More'));
      await wait(t, 400);
      expect(find.text('Record meeting'), findsNothing);
      expect(find.text('Stop recording'), findsNothing, reason: 'only Mei can stop it');
      await t.tapAt(const Offset(700, 300));
      await wait(t, 400);
      await mei.send('rec', {'on': false});
      await wait(t, 400);
      expect(find.text('Recording'), findsNothing);
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('a computer that cannot record says so', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman');
      call.join('mei', 'Mei Tanaka');
      final c = await openApp(t, me);
      await t.tap(find.byTooltip('More'));
      await wait(t, 400);
      await t.tap(find.text('Record meeting'));
      await wait(t, 600);
      expect(find.text(c.read(callRecordingProvider).problem!), findsOneWidget);
      await t.tap(find.text('OK'));
      await wait(t, 400);
      expect(c.read(callRecordingProvider).problem, isNull);
      expect(t.takeException(), isNull);
      await close(t);
    });
  });

  group('The small window', () {
    testWidgets('shows in the other parts of the app, moves, changes size, hides and comes back', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman');
      call.join('mei', 'Mei Tanaka');
      final c = await openApp(t, me);
      final pic = find.descendant(of: find.byType(FloatingCall), matching: find.byType(CallTile));
      expect(pic, findsNothing, reason: 'the meeting itself is on the screen');
      await t.tap(find.text('Messenger'));
      await wait(t, 700);
      expect(find.byType(CallView), findsNothing);
      expect(pic, findsOneWidget);
      expect(find.descendant(of: pic, matching: find.text('Mei Tanaka')), findsOneWidget);
      final start = t.getRect(pic);
      expect(start.bottomRight, const Offset(1440 - 16, 900 - 76), reason: 'above the box to write in');

      await t.dragFrom(start.center, const Offset(-300, -200), kind: PointerDeviceKind.mouse);
      await wait(t, 200);
      final moved = t.getRect(pic);
      expect(moved.size, start.size);
      expect(moved.center.dx, lessThan(start.center.dx - 250));
      expect(c.read(sectionProvider), Section.messenger, reason: 'a drag is not a click');

      await t.dragFrom(moved.topLeft + const Offset(3, 3), const Offset(-120, -90), kind: PointerDeviceKind.mouse);
      await wait(t, 200);
      final grown = t.getRect(pic);
      expect(grown.width, greaterThan(moved.width + 90));
      expect(grown.height, greaterThan(moved.height + 60));
      expect(grown.right, closeTo(moved.right, 1));

      // It never leaves the window, and never gets too small.
      await t.dragFrom(grown.center, const Offset(5000, 5000), kind: PointerDeviceKind.mouse);
      await wait(t, 200);
      expect(t.getRect(pic).bottomRight, const Offset(1440 - 8, 900 - 8));
      final r = t.getRect(pic);
      await t.dragFrom(r.topLeft + const Offset(3, 3), const Offset(900, 900), kind: PointerDeviceKind.mouse);
      await wait(t, 200);
      expect(t.getRect(pic).size, const Size(FloatPlace.minWidth, FloatPlace.minHeight));

      await t.tap(find.byTooltip('Mute'));
      await wait(t, 200);
      expect(me.micOn, isFalse);
      await t.tap(find.byTooltip('Hide'));
      await wait(t, 300);
      expect(pic, findsNothing);
      await t.tap(find.descendant(of: find.byType(FloatingCall), matching: find.text('Pricing review')));
      await wait(t, 300);
      expect(pic, findsOneWidget);

      await t.tapAt(t.getRect(pic).center);
      await wait(t, 700);
      expect(find.byType(CallView), findsOneWidget);
      expect(pic, findsNothing);
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('leaving from it asks first, and says when it ends for guests too', (t) async {
      final call = FakeCall();
      final me = call.join('me', 'Aina Rahman');
      call.join('guest-1', 'Sam', guest: true);
      final c = await openApp(t, me, size: const Size(1080, 680));
      c.read(sectionProvider.notifier).set(Section.docs);
      await wait(t, 700);
      await t.tap(find.byTooltip('Leave the meeting'));
      await wait(t, 400);
      expect(find.text('End this meeting?'), findsOneWidget);
      expect(find.textContaining('for the guest too'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(t, 400);
      expect(me.left, isFalse);
      await t.tap(find.byTooltip('Leave the meeting'));
      await wait(t, 400);
      await t.tap(find.text('End meeting'));
      await wait(t, 600);
      expect(me.left, isTrue);
      expect(c.read(activeCallProvider), isNull);
      expect(t.takeException(), isNull);
      await close(t);
    });
  });
}
