import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/call_stage.dart';
import 'package:wren/features/meetings/call_view.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/meetings_home.dart';
import 'package:wren/features/meetings/meetings_screen.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/meetings/notes_panel.dart';
import 'package:wren/features/meetings/remote_control.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/avatar.dart';
import 'package:wren/widgets/controls.dart';
import 'package:wren/widgets/surfaces.dart';

/// Monday 7 December 2026. The sample "Pricing review" started at 11:00.
final boardNow = DateTime(2026, 12, 7, 11, 12, 41);

const big = Size(1440, 900);
const small = Size(1080, 680);

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A clock that moves with the test's own time, never with real time.
DateTime Function() movingClock(WidgetTester tester) {
  final zero = tester.binding.clock.now();
  return () => boardNow.add(tester.binding.clock.now().difference(zero));
}

/// Opens the Meetings screen next to the sidebar, like in the app.
/// Gives back the demo connector, so tests can look at the sessions it made.
Future<DemoCallConnector> open(
  WidgetTester tester, {
  Size size = big,
  List<Override> overrides = const [],
  CallConnector? connector,
  bool moving = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final clock = moving ? movingClock(tester) : () => boardNow;
  final demo = DemoCallConnector(now: clock, delay: const Duration(milliseconds: 300));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        clockProvider.overrideWithValue(clock),
        sectionProvider.overrideWith(() => Val(Section.meetings)),
        callConnectorProvider.overrideWithValue(connector ?? demo),
        ...overrides,
      ],
      child: const WrenApp(
        home: Scaffold(
          body: WindowGround(child: Row(children: [Sidebar(), Expanded(child: MeetingsScreen())])),
        ),
      ),
    ),
  );
  await wait(tester, 1500);
  return demo;
}

/// Takes the screen away, which also ends any call and stops its timers.
Future<void> close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

ProviderContainer scope(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(MeetingsScreen)));

/// The "Join" button of the live "Pricing review" row. The first "Join" on
/// the screen belongs to the "Join with a code" card.
Finder get liveJoin => find.widgetWithText(WButton, 'Join').at(1);

/// Goes through the pre-join sheet into the live sample call.
Future<void> joinLive(WidgetTester tester, {bool camera = false}) async {
  await tester.tap(liveJoin);
  await wait(tester, 500);
  if (camera) {
    await tester.tap(find.byType(WSwitch).at(1));
    await wait(tester, 200);
  }
  await tester.tap(find.text('Join now'));
  // 300 ms to connect, then the tiles come in. Daniel talks for the first second.
  await wait(tester, 800);
}

CallTile tileOf(WidgetTester tester, String label) => tester.widget<CallTile>(find.byWidgetPredicate((w) => w is CallTile && w.label == label));

Rect tileRect(WidgetTester tester, String label) => tester.getRect(find.byWidgetPredicate((w) => w is CallTile && w.label == label));

/// A connector that never gets through.
class BrokenConnector implements CallConnector {
  BrokenConnector(this.error);
  final Object error;
  int tries = 0;

  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async {
    tries++;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    throw error;
  }
}

/// A session the test moves by hand.
class HandSession implements CallSession {
  HandSession(DateTime start)
      : box = ValueNotifier(
          CallSnapshot(
            phase: CallPhase.live,
            startedAt: start,
            encrypted: false,
            participants: const [
              CallParticipant(id: 'me', name: 'Aina Rahman', isMe: true),
              CallParticipant(id: 'mei', name: 'Mei Tanaka'),
            ],
          ),
        );

  final ValueNotifier<CallSnapshot> box;
  bool left = false;

  @override
  ValueListenable<CallSnapshot> get state => box;
  @override
  Widget? videoFor(String participantId) => null;
  @override
  Future<void> setMic(bool on) async {}
  @override
  Future<void> setCamera(bool on) async {}
  @override
  Future<List<ScreenSource>> screenSources() async => const [];
  @override
  Future<void> shareScreens(List<ScreenSource> sources) async {}
  @override
  Future<void> stopSharing([String? screenId]) async {}
  @override
  ScreenSource? sourceOf(String screenId) => null;
  @override
  Widget? videoOfScreen(String screenId) => null;
  @override
  Stream<CallMessage> get messages => const Stream.empty();
  @override
  Future<void> send(String topic, Map<String, dynamic> data, {String? to, bool fast = false}) async {}
  @override
  FutureOr<void> Function()? hear(String participantId, void Function(Uint8List pcm) onSound) => null;
  @override
  Future<void> setHandRaised(bool up) async {}
  @override
  Future<void> leave() async => left = true;
}

class HandConnector implements CallConnector {
  HandConnector(this.session);
  final HandSession session;

  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async => session;
}

void main() {
  group('DemoCallSession', () {
    testWidgets('starts live and encrypted, 12:41 in, with me and three others', (tester) async {
      final s = DemoCallSession.pricingReview(now: () => boardNow, camera: true);
      final snap = s.state.value;
      expect(snap.phase, CallPhase.live);
      expect(snap.encrypted, isTrue);
      expect(snap.startedAt, DateTime(2026, 12, 7, 11));
      expect(snap.participants.map((p) => p.id), ['me', 'mei', 'daniel', 'ravi']);
      expect(snap.me!.isMe, isTrue);
      expect(snap.me!.micOn, isTrue);
      expect(snap.me!.cameraOn, isTrue);
      expect(snap.others.map((p) => p.name), ['Mei Tanaka', 'Daniel Okafor', 'Ravi Menon']);
      expect(snap.participants.last.micOn, isFalse, reason: 'Ravi is muted on the board');
      expect(s.videoFor('mei'), isNull);
      await s.leave();
    });

    testWidgets('my toggles change the snapshot and tell listeners', (tester) async {
      final s = DemoCallSession.pricingReview(now: () => boardNow);
      var told = 0;
      s.state.addListener(() => told++);

      await s.setMic(false);
      expect(s.state.value.me!.micOn, isFalse);
      await s.setCamera(true);
      expect(s.state.value.me!.cameraOn, isTrue);
      await s.shareScreens([DemoCallSession.sources.first]);
      expect(s.state.value.me!.screenSharing, isTrue);
      await s.setHandRaised(true);
      expect(s.state.value.me!.handRaised, isTrue);
      expect(told, 4);

      // Nobody else is touched.
      expect(s.state.value.others.every((p) => !p.handRaised && !p.screenSharing), isTrue);
      await s.leave();
    });

    testWidgets('who is speaking moves, and the caption grows with them', (tester) async {
      final s = DemoCallSession.pricingReview(now: () => boardNow);
      String? speaker() => s.state.value.participants.where((p) => p.speaking).map((p) => p.id).firstOrNull;

      expect(speaker(), 'daniel');
      expect(s.caption.value!.speakerName, 'Daniel Okafor');
      expect(s.caption.value!.done, isFalse);
      final before = s.caption.value!.text;

      await tester.pump(const Duration(milliseconds: 400));
      expect(s.caption.value!.text.length, greaterThan(before.length));
      expect(s.caption.value!.text, startsWith(before));

      // Daniel's line is over: nobody talks, the line is marked as finished.
      await tester.pump(const Duration(milliseconds: 1000));
      expect(speaker(), isNull);
      expect(s.caption.value!.done, isTrue);
      expect(s.caption.value!.text, 'The numbers match the sheet. Only the yearly price needs a second look.');

      // Then Mei talks.
      await tester.pump(const Duration(milliseconds: 2000));
      expect(speaker(), 'mei');
      expect(s.caption.value!.speakerId, 'mei');
      expect(s.caption.value!.text, startsWith('I can'));
      await s.leave();
    });

    testWidgets('a line is finished only once, even when the talk loops', (tester) async {
      final s = DemoCallSession(
        now: () => boardNow,
        people: const [CallParticipant(id: 'me', name: 'Aina Rahman', isMe: true), CallParticipant(id: 'mei', name: 'Mei Tanaka')],
        script: const [DemoLine('mei', 'One two three')],
        holdTicks: 2,
      );
      final done = <String>[];
      s.caption.addListener(() {
        if (s.caption.value!.done) done.add(s.caption.value!.text);
      });
      // Five ticks a round; this is four rounds.
      await tester.pump(const Duration(seconds: 4));
      expect(done, ['One two three']);
      await s.leave();
    });

    testWidgets('a muted person is never shown as speaking', (tester) async {
      final s = DemoCallSession(
        now: () => boardNow,
        people: const [CallParticipant(id: 'me', name: 'Aina Rahman', isMe: true), CallParticipant(id: 'ravi', name: 'Ravi Menon', micOn: false)],
        script: const [DemoLine('ravi', 'Can anyone hear me at all')],
      );
      await tester.pump(const Duration(seconds: 1));
      expect(s.state.value.participants.any((p) => p.speaking), isFalse);
      expect(s.caption.value, isNull);
      await s.leave();
    });

    testWidgets('a new meeting starts with only me, then Mei comes in', (tester) async {
      final s = DemoCallSession.instant(now: () => boardNow, mic: false);
      expect(s.state.value.participants.map((p) => p.id), ['me']);
      expect(s.state.value.me!.micOn, isFalse);
      expect(s.state.value.startedAt, boardNow);

      await tester.pump(const Duration(milliseconds: 2800));
      expect(s.state.value.others, isEmpty);
      await tester.pump(const Duration(milliseconds: 400));
      expect(s.state.value.others.single.name, 'Mei Tanaka');

      // A little later she says hello.
      await tester.pump(const Duration(milliseconds: 1200));
      expect(s.state.value.others.single.speaking, isTrue);
      await s.leave();
    });

    testWidgets('leaving ends it for good', (tester) async {
      final s = DemoCallSession.pricingReview(now: () => boardNow);
      await tester.pump(const Duration(milliseconds: 400));
      await s.leave();
      expect(s.state.value.phase, CallPhase.ended);
      expect(s.state.value.participants.any((p) => p.speaking), isFalse);

      // Nothing moves any more, and my toggles do nothing.
      final after = s.state.value;
      await s.setMic(false);
      await tester.pump(const Duration(seconds: 5));
      expect(identical(s.state.value, after), isTrue);
      await s.leave();
    });
  });

  group('Demo connector, meetings and AI', () {
    testWidgets('the connector opens the sample call for the live room and a new one otherwise', (tester) async {
      final c = DemoCallConnector(now: () => boardNow, me: 'Sam Lee', delay: const Duration(milliseconds: 100));
      final live = c.join(const CallTarget(roomId: DemoMeetingsRepository.liveRoomId, title: 'Pricing review'), mic: false, camera: true);
      await tester.pump(const Duration(milliseconds: 100));
      final a = await live;
      expect(a.state.value.participants.length, 4);
      expect(a.state.value.me!.name, 'Sam Lee');
      expect(a.state.value.me!.micOn, isFalse);
      expect(a.state.value.me!.cameraOn, isTrue);

      final fresh = c.join(const CallTarget(roomId: 'instant-1', title: 'New'));
      await tester.pump(const Duration(milliseconds: 100));
      final b = await fresh;
      expect(b.state.value.participants.length, 1);
      expect(c.opened, [a, b]);
      await a.leave();
      await b.leave();
    });

    test('meetings: start one, find by code or link, end, remove', () async {
      final repo = DemoMeetingsRepository(now: () => boardNow);
      addTearDown(repo.dispose);
      final seen = <List<Meeting>>[];
      final sub = repo.watchMeetings().listen(seen.add);
      await Future<void>.delayed(Duration.zero);
      expect(seen.single.map((m) => m.title), contains('Pricing review'));
      expect(seen.single.where((m) => m.live).single.id, 'pricing-review');

      final made = await repo.startInstant('Aina\'s meeting');
      await Future<void>.delayed(Duration.zero);
      expect(made.live, isTrue);
      expect(made.code, startsWith('wren-'));
      expect(made.target.roomId, made.roomId);
      expect(seen.last.any((m) => m.id == made.id), isTrue);

      expect((await repo.findByCode(made.code))!.id, made.id);
      expect((await repo.findByCode('  https://wren.example/join/PRICING-REVIEW/ '))!.id, 'pricing-review');
      expect(await repo.findByCode('nope'), isNull);
      expect(await repo.findByCode('   '), isNull);
      expect(await repo.findByCode('weekly-sync'), isNull, reason: 'a meeting that is over cannot be joined');

      await repo.markEnded(made.id, const Duration(minutes: 7));
      await Future<void>.delayed(Duration.zero);
      final ended = seen.last.firstWhere((m) => m.id == made.id);
      expect(ended.ended, isTrue);
      expect(ended.live, isFalse);
      expect(ended.length, const Duration(minutes: 7));
      expect(await repo.findByCode(made.code), isNull);

      await repo.remove(made.id);
      await Future<void>.delayed(Duration.zero);
      expect(seen.last.any((m) => m.id == made.id), isFalse);
      await sub.cancel();
    });

    test('notes text is read into notes and action items', () {
      final n = CallNotes.parse(
        '11:02 Mei shared the draft.\n'
        '- A note with no time\n'
        '\n'
        'Task: Check the yearly price | Mei | today\n'
        'task: Ship it | You\n'
        'Task: Just this\n'
        'Task:   | nobody\n',
      );
      expect(n.notes.map((x) => '${x.time}/${x.text}'), ['11:02/Mei shared the draft.', '/A note with no time']);
      expect(n.tasks, const [
        CallActionItem(title: 'Check the yearly price', who: 'Mei', when: 'today'),
        CallActionItem(title: 'Ship it', who: 'You'),
        CallActionItem(title: 'Just this'),
      ]);
      expect(CallNotes.parse('  \n').isEmpty, isTrue);
    });

    testWidgets('the demo AI gives captions in step with the call, and notes for them', (tester) async {
      final s = DemoCallSession.pricingReview(now: () => boardNow);
      const ai = DemoCallAi(wordEvery: Duration(milliseconds: 10));
      final heard = <CaptionLine>[];
      final sub = ai.captions(s).listen(heard.add);
      await tester.pump(const Duration(milliseconds: 1400));

      // First what was said before I joined, then the live line as it grows.
      expect(heard.take(3).every((l) => l.done), isTrue);
      expect(heard[0].text, 'Here is the pricing page draft.');
      expect(heard[0].at, DateTime(2026, 12, 7, 11, 2));
      final finished = [for (final l in heard) if (l.done) l];
      expect(finished.length, 4);
      expect(finished.last.speakerName, 'Daniel Okafor');

      final text = StringBuffer();
      final notes = ai.notes(finished).listen(text.write);
      await tester.pump(const Duration(seconds: 2));
      expect(text.toString(), DemoCallAi.textFor(finished));
      final read = CallNotes.parse(text.toString());
      expect(read.notes.map((n) => n.time), ['11:02', '11:05', '11:08', '11:12']);
      expect(read.notes.last.text, 'Only the yearly price needs a second look.');
      expect(read.tasks.map((t) => t.title), ['Check the yearly price', 'Fix the two comments in the doc', 'Ship the pricing page']);

      // Not awaited: a cancel that is already done answers outside the
      // test's own clock, and waiting for it here would never come back.
      unawaited(notes.cancel());
      unawaited(sub.cancel());
      await s.leave();
    });

    test('tiles: an even grid, a centred last row, and one large tile in speaker view', () {
      const size = Size(800, 600);
      final four = layoutCallTiles(size, ['a', 'b', 'c', 'd']);
      expect(four['a'], const Rect.fromLTWH(0, 0, 395, 295));
      expect(four['d'], const Rect.fromLTWH(405, 305, 395, 295));

      final three = layoutCallTiles(size, ['a', 'b', 'c']);
      expect(three['c']!.center.dx, 400, reason: 'the last one sits in the middle');
      expect(three['c']!.width, three['a']!.width);

      expect(layoutCallTiles(size, ['a'])['a'], Offset.zero & size);
      expect(layoutCallTiles(size, []), isEmpty);
      expect(layoutCallTiles(size, List.generate(9, (i) => '$i')).values.every((r) => r.width < 270 && r.bottom <= 600.01), isTrue);

      final spk = layoutCallTiles(size, ['a', 'b', 'c', 'd'], main: 'b');
      expect(spk['b']!.height, 600);
      expect(spk['b']!.width, closeTo(800 * .75, 10));
      for (final id in ['a', 'c', 'd']) {
        expect(spk[id]!.left, greaterThan(spk['b']!.right));
        expect(spk[id]!.right, closeTo(800, .01));
      }
      // No two tiles ever sit on top of each other.
      for (final rects in [four, three, spk]) {
        final all = rects.values.toList();
        for (var i = 0; i < all.length; i++) {
          for (var j = i + 1; j < all.length; j++) {
            expect(all[i].deflate(.5).overlaps(all[j].deflate(.5)), isFalse);
          }
        }
      }
    });

    test('tiles: two, three and four shown screens share the large place at the same size', () {
      // The large place of a stage of 1000 x 600 is three quarters of it.
      const place = Size(742.5, 600);

      // Two are stacked: that shows a 16:10 picture larger than side by side.
      expect(layoutShownTiles(place, 2), const [Rect.fromLTWH(0, 0, 742.5, 295), Rect.fromLTWH(0, 305, 742.5, 295)]);
      // In a wide, low place it is the other way round.
      expect(layoutShownTiles(const Size(1000, 300), 2), const [
        Rect.fromLTWH(0, 0, 495, 300),
        Rect.fromLTWH(505, 0, 495, 300),
      ]);

      // Three and four make a grid of two by two. The third alone in its row sits in the middle.
      final three = layoutShownTiles(place, 3);
      expect(three[0], const Rect.fromLTWH(0, 0, 366.25, 295));
      expect(three[1], const Rect.fromLTWH(376.25, 0, 366.25, 295));
      expect(three[2].size, three[0].size);
      expect(three[2].top, 305);
      expect(three[2].center.dx, closeTo(place.width / 2, .01));
      final four = layoutShownTiles(place, 4);
      expect(four[0], const Rect.fromLTWH(0, 0, 366.25, 295));
      expect(four[3], const Rect.fromLTWH(376.25, 305, 366.25, 295));
      expect(layoutShownTiles(place, 1), [Offset.zero & place]);
      expect(layoutShownTiles(place, 0), isEmpty);

      // On the stage they take the large place, and the people stand in the column as before.
      const size = Size(1000, 600);
      final withPeople = layoutCallTiles(size, ['s1', 's2', 'mei', 'dan', 'me'], sameSize: ['s1', 's2']);
      expect(withPeople['s1'], const Rect.fromLTWH(0, 0, 742.5, 295));
      expect(withPeople['s2'], const Rect.fromLTWH(0, 305, 742.5, 295));
      final oneLarge = layoutCallTiles(size, ['s1', 'mei', 'dan', 'me'], main: 's1');
      for (final id in ['mei', 'dan', 'me']) {
        expect(withPeople[id], oneLarge[id], reason: 'the column is the same as next to one large tile');
        expect(withPeople[id]!.left, 752.5);
        expect(withPeople[id]!.right, closeTo(1000, .01));
      }
      // With nobody for the column they take the whole stage.
      expect(layoutCallTiles(size, ['s1', 's2'], sameSize: ['s1', 's2']), const {
        's1': Rect.fromLTWH(0, 0, 495, 600),
        's2': Rect.fromLTWH(505, 0, 495, 600),
      });
      // One shown thing alone is not laid out this way, and one large tile wins over it.
      expect(layoutCallTiles(size, ['s1', 'mei'], sameSize: ['s1']), layoutCallTiles(size, ['s1', 'mei']));
      expect(
        layoutCallTiles(size, ['s1', 's2', 'mei'], main: 's2', sameSize: ['s1', 's2']),
        layoutCallTiles(size, ['s1', 's2', 'mei'], main: 's2'),
      );

      // In stages of every shape: the same size for all, the picture as large as it can be, nothing on top of
      // something else and nothing outside the stage.
      for (final stage in const [Size(1000, 600), Size(520, 400), Size(1500, 420), Size(420, 900), Size(1200, 1200)]) {
        for (final people in [0, 1, 5]) {
          for (var n = 2; n <= 4; n++) {
            final screens = [for (var i = 0; i < n; i++) 's$i'];
            final ids = [...screens, for (var i = 0; i < people; i++) 'p$i'];
            final rects = layoutCallTiles(stage, ids, sameSize: screens);
            final why = '$n screens, $people people, $stage';
            expect(rects.length, n + people, reason: why);
            final first = rects['s0']!;
            double picture(Size tile) => tile.width < tile.height * 1.6 ? tile.width : tile.height * 1.6;
            for (final id in screens) {
              expect(rects[id]!.width, closeTo(first.width, .01), reason: why);
              expect(rects[id]!.height, closeTo(first.height, .01), reason: why);
            }
            final area = people == 0 ? stage : Size(stage.width - 10 - (stage.width - 10) / 4, stage.height);
            for (var cols = 1; cols <= n; cols++) {
              final rows = (n / cols).ceil();
              final other = Size((area.width - 10 * (cols - 1)) / cols, (area.height - 10 * (rows - 1)) / rows);
              final least = greaterThanOrEqualTo(picture(other) - .01);
              expect(picture(first.size), least, reason: '$why, against $cols columns');
            }
            final all = rects.values.toList();
            for (var i = 0; i < all.length; i++) {
              final r = all[i];
              final inside = (Offset.zero & stage).inflate(.01).intersect(r) == r;
              expect(inside, isTrue, reason: '$why: $r');
              for (var j = i + 1; j < all.length; j++) {
                final apart = !all[i].deflate(.5).overlaps(all[j].deflate(.5));
                expect(apart, isTrue, reason: '$why: ${all[i]} and ${all[j]}');
              }
            }
          }
        }
      }
    });
  });

  group('Meetings home', () {
    for (final size in [big, small]) {
      testWidgets('shows what is on, what is coming and what is over (${size.width.toInt()} wide)', (tester) async {
        await open(tester, size: size);
        expect(find.byType(MeetingsHome), findsOneWidget);
        expect(find.text('Start a meeting'), findsOneWidget);
        expect(find.text('Join with a code'), findsOneWidget);
        for (final title in ['Today', 'Coming up', 'Recent', 'Pricing review', 'Launch day check-in', 'Design weekly', 'Weekly sync', 'New icons']) {
          expect(find.text(title), findsOneWidget, reason: title);
        }
        expect(find.text('Live'), findsOneWidget);
        expect(find.text('Mei, Daniel and Ravi'), findsOneWidget);
        expect(find.text('11:00'), findsOneWidget);
        expect(find.text('Tomorrow'), findsOneWidget);
        expect(find.text('Yesterday'), findsOneWidget);
        expect(find.text('Call again'), findsNWidgets(2));
        expect(tester.takeException(), isNull);
        await close(tester);
      });
    }

    testWidgets('a code or a pasted link opens the pre-join sheet; a wrong one says so', (tester) async {
      await open(tester);
      final join = find.widgetWithText(WButton, 'Join').first;

      await tester.tap(join);
      await wait(tester, 300);
      expect(find.text('Type the code first.'), findsOneWidget);

      await tester.enterText(find.byType(EditableText), 'no-such-code');
      await tester.tap(join);
      await wait(tester, 300);
      expect(find.text('No meeting has this code. Check it and try again.'), findsOneWidget);
      expect(find.text('Join now'), findsNothing);

      await tester.enterText(find.byType(EditableText), 'https://wren.example/join/pricing-review');
      await wait(tester, 100);
      expect(find.text('No meeting has this code. Check it and try again.'), findsNothing, reason: 'typing clears the message');
      await tester.tap(join);
      await wait(tester, 500);
      expect(find.text('Join now'), findsOneWidget);
      expect(find.text('Mei, Daniel and Ravi are in the call.'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await wait(tester, 300);
      expect(find.text('Join now'), findsNothing);
      await close(tester);
    });
  });

  group('Starting and joining', () {
    testWidgets('start an instant meeting: alone at first, then someone comes in', (tester) async {
      final connector = await open(tester);
      await tester.tap(find.text('Start a meeting'));
      await wait(tester, 500);
      expect(find.text('Aina\'s meeting'), findsOneWidget);
      expect(find.text('A new meeting. You will be the first one in.'), findsOneWidget);
      expect(find.text('You, camera off'), findsOneWidget);

      await tester.tap(find.text('Join now'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Joining…'), findsOneWidget);
      await wait(tester, 700);

      expect(find.byType(CallView), findsOneWidget);
      expect(find.byType(MeetingsHome), findsNothing);
      expect(find.textContaining('Only you, encrypted'), findsOneWidget);
      expect(find.text('No one else is here yet.'), findsOneWidget);
      expect(find.text('Copy invitation'), findsOneWidget);
      expect(find.byType(SelfView), findsNothing, reason: 'alone, I am the big tile');
      final session = connector.opened.single;
      expect(session.state.value.participants.single.isMe, isTrue);
      expect(scope(tester).read(activeCallProvider)!.meeting!.live, isTrue);

      // Mei comes in three seconds after the start.
      await wait(tester, 3000);
      expect(session.state.value.participants.length, 2);
      expect(find.textContaining('2 people, encrypted'), findsOneWidget);
      expect(find.text('No one else is here yet.'), findsNothing);
      expect(tileOf(tester, 'Mei Tanaka').speaking, isFalse);
      expect(find.byType(SelfView), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('join the live one through the pre-join sheet, with my own mic and camera choice', (tester) async {
      final connector = await open(tester);
      await tester.tap(liveJoin);
      await wait(tester, 500);
      expect(find.text('Microphone'), findsOneWidget);
      expect(find.text('Camera'), findsOneWidget);
      expect(find.text('End-to-end encrypted. Only people in the call can see and hear it.'), findsOneWidget);
      expect(tester.widget<WSwitch>(find.byType(WSwitch).at(0)).value, isTrue, reason: 'mic starts on');
      expect(tester.widget<WSwitch>(find.byType(WSwitch).at(1)).value, isFalse, reason: 'camera starts off');

      // Mic off, camera on.
      await tester.tap(find.byType(WSwitch).at(0));
      await tester.tap(find.byType(WSwitch).at(1));
      await wait(tester, 300);
      expect(find.text('You, muted'), findsOneWidget);

      await tester.tap(find.text('Join now'));
      await wait(tester, 800);
      expect(find.byType(CallView), findsOneWidget);
      expect(find.textContaining('4 people, encrypted · 12:41'), findsOneWidget);
      final me = connector.opened.single.state.value.me!;
      expect(me.micOn, isFalse);
      expect(me.cameraOn, isTrue);
      expect(find.byTooltip('Unmute'), findsOneWidget);
      expect(find.byTooltip('Turn camera off'), findsOneWidget);
      for (final name in ['Mei Tanaka', 'Daniel Okafor', 'Ravi Menon']) {
        expect(tileOf(tester, name).name, name);
      }
      expect(tileOf(tester, 'Ravi Menon').muted, isTrue);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('Escape closes the pre-join sheet', (tester) async {
      await open(tester);
      await tester.tap(liveJoin);
      await wait(tester, 500);
      expect(find.text('Join now'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(tester, 300);
      expect(find.text('Join now'), findsNothing);
      expect(find.byType(MeetingsHome), findsOneWidget);
      await close(tester);
    });

    testWidgets('a connector that fails shows a plain message and lets me try again', (tester) async {
      final broken = BrokenConnector(const CallProblem('The call server did not answer. Try again in a moment.'));
      await open(tester, connector: broken);
      await tester.tap(liveJoin);
      await wait(tester, 500);
      await tester.tap(find.text('Join now'));
      await wait(tester, 600);

      expect(find.text('The call server did not answer. Try again in a moment.'), findsOneWidget);
      expect(find.byType(CallView), findsNothing);
      expect(scope(tester).read(activeCallProvider), isNull);
      expect(find.text('Join now'), findsOneWidget, reason: 'the button is back');

      await tester.tap(find.text('Join now'));
      await wait(tester, 600);
      expect(broken.tries, 2);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('any other error becomes a readable line, with no inner words in it', (tester) async {
      final broken = BrokenConnector(StateError('SFU token rejected: 401'));
      await open(tester, connector: broken);
      await tester.tap(find.text('Start a meeting'));
      await wait(tester, 500);
      await tester.tap(find.text('Join now'));
      await wait(tester, 600);

      expect(find.text('Could not join the call. Check your connection.'), findsOneWidget);
      expect(find.textContaining('SFU'), findsNothing);
      expect(find.textContaining('token'), findsNothing);
      expect(find.textContaining('401'), findsNothing);

      // Giving up drops the meeting that never started.
      await tester.tap(find.text('Cancel'));
      await wait(tester, 400);
      expect(find.text('Join now'), findsNothing);
      expect(find.text('Aina\'s meeting'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });

  group('In a call', () {
    testWidgets('mic, camera, screen share, hand and captions change the snapshot and the screen', (tester) async {
      final connector = await open(tester);
      await joinLive(tester);
      final session = connector.opened.single;
      CallParticipant me() => session.state.value.me!;

      // Camera off from the pre-join sheet.
      expect(find.text('You, camera off'), findsOneWidget);
      await tester.tap(find.byTooltip('Turn camera on'));
      await wait(tester, 200);
      expect(me().cameraOn, isTrue);
      expect(find.text('You'), findsOneWidget);
      expect(find.byTooltip('Turn camera off'), findsOneWidget);

      await tester.tap(find.byTooltip('Mute'));
      await wait(tester, 200);
      expect(me().micOn, isFalse);
      expect(find.text('You, muted'), findsOneWidget);
      expect(find.byTooltip('Unmute'), findsOneWidget);
      await tester.tap(find.byTooltip('Unmute'));
      await wait(tester, 200);
      expect(me().micOn, isTrue);
      expect(find.byTooltip('Mute'), findsOneWidget);

      await tester.tap(find.byTooltip('Raise your hand'));
      await wait(tester, 200);
      expect(me().handRaised, isTrue);
      expect(tester.widget<SelfView>(find.byType(SelfView)).me.handRaised, isTrue);
      expect(find.byTooltip('Lower your hand'), findsOneWidget);
      await tester.tap(find.byTooltip('Lower your hand'));
      await wait(tester, 200);
      expect(me().handRaised, isFalse);

      // Sharing puts my screen in the large tile.
      await tester.tap(find.byTooltip('Share your screen'));
      await wait(tester, 600);
      expect(me().screenSharing, isFalse, reason: 'first I pick what to share');
      await tester.tap(find.text('Built-in display'));
      await wait(tester, 200);
      await tester.tap(find.text('Share').last);
      await wait(tester, 600);
      expect(me().screenSharing, isTrue);
      expect(find.text('You are sharing your screen.'), findsOneWidget);
      expect(tileRect(tester, 'Your screen').width, greaterThan(tileRect(tester, 'Mei Tanaka').width * 2));
      await tester.tap(find.byTooltip('You are sharing'));
      await wait(tester, 400);
      await tester.tap(find.text('Stop sharing'));
      await wait(tester, 600);
      expect(me().screenSharing, isFalse);
      expect(find.text('Your screen'), findsNothing);

      // Captions bar on and off. Without AI it says what is missing.
      expect(find.text('Needs a voice key'), findsOneWidget);
      await tester.tap(find.byTooltip('Turn live captions off'));
      await wait(tester, 400);
      expect(find.text('Needs a voice key'), findsNothing);
      expect(scope(tester).read(callCaptionsOnProvider), isFalse);
      await tester.tap(find.byTooltip('Turn live captions on'));
      await wait(tester, 400);
      expect(find.text('Needs a voice key'), findsOneWidget);

      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('who is speaking moves from tile to tile over time', (tester) async {
      await open(tester);
      await joinLive(tester);
      expect(tileOf(tester, 'Daniel Okafor').speaking, isTrue);
      expect(tileOf(tester, 'Mei Tanaka').speaking, isFalse);

      await wait(tester, 1000);
      expect(tileOf(tester, 'Daniel Okafor').speaking, isFalse, reason: 'a short quiet gap');
      expect(tileOf(tester, 'Mei Tanaka').speaking, isFalse);

      await wait(tester, 2000);
      expect(tileOf(tester, 'Mei Tanaka').speaking, isTrue);
      expect(tileOf(tester, 'Daniel Okafor').speaking, isFalse);
      expect(tileOf(tester, 'Ravi Menon').speaking, isFalse);
      await close(tester);
    });

    testWidgets('speaker view makes whoever talks the large tile, and grid brings the even tiles back', (tester) async {
      await open(tester);
      await joinLive(tester);
      await wait(tester, 300); // the tiles have finished coming in
      final even = tileRect(tester, 'Daniel Okafor');
      expect(tileRect(tester, 'Mei Tanaka').width, closeTo(even.width, .01));
      expect(tileRect(tester, 'Mei Tanaka').height, closeTo(even.height, .01));

      await tester.tap(find.text('Speaker'));
      await wait(tester, 700);
      expect(scope(tester).read(callLayoutProvider), 1);
      expect(tileRect(tester, 'Daniel Okafor').width, greaterThan(tileRect(tester, 'Mei Tanaka').width * 2));

      // Mei starts to talk and takes the large tile.
      await wait(tester, 3000);
      expect(tileOf(tester, 'Mei Tanaka').speaking, isTrue);
      expect(tileRect(tester, 'Mei Tanaka').width, greaterThan(tileRect(tester, 'Daniel Okafor').width * 2));

      await tester.tap(find.text('Grid'));
      await wait(tester, 700);
      final mei = tileRect(tester, 'Mei Tanaka');
      final daniel = tileRect(tester, 'Daniel Okafor');
      expect(mei.width, closeTo(daniel.width, .01));
      expect(mei.height, closeTo(daniel.height, .01));
      expect(mei.width, closeTo(even.width, .01), reason: 'back to the size from before');
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('the time in the header counts up, and so does who talked', (tester) async {
      await open(tester, moving: true);
      await joinLive(tester);
      // The clock moved about two seconds while the screen opened.
      final first = tester.widget<Text>(find.textContaining('4 people, encrypted')).data!;
      await wait(tester, 4000);
      final later = tester.widget<Text>(find.textContaining('4 people, encrypted')).data!;
      expect(first, matches(RegExp(r'· 12:4\d$')));
      expect(later, isNot(first));

      await tester.tap(find.text('People'));
      await wait(tester, 400);
      expect(find.text('Who talked since you joined'), findsOneWidget);
      expect(find.textContaining(' sec'), findsWidgets, reason: 'Daniel and Mei have talked by now');
      expect(find.text('Not yet'), findsNWidgets(2), reason: 'Ravi is muted and I said nothing');
      expect(scope(tester).read(activeCallProvider)!.talk.value['mei']!, greaterThan(const Duration(seconds: 1)));
      await close(tester);
    });

    testWidgets('leaving goes back to the list and ends the session', (tester) async {
      final connector = await open(tester);
      await joinLive(tester);
      final session = connector.opened.single;
      expect(session.state.value.phase, CallPhase.live);

      await tester.tap(find.text('Leave'));
      await wait(tester, 400);
      expect(find.text('Leave this meeting?'), findsOneWidget, reason: 'it asks first');
      await tester.tap(find.text('Cancel'));
      await wait(tester, 400);
      expect(session.state.value.phase, CallPhase.live, reason: 'I stay');
      await tester.tap(find.text('Leave'));
      await wait(tester, 400);
      await tester.tap(find.text('Leave meeting'));
      await wait(tester, 800);
      expect(find.byType(MeetingsHome), findsOneWidget);
      expect(find.byType(CallView), findsNothing);
      expect(find.text('Start a meeting'), findsOneWidget);
      expect(session.state.value.phase, CallPhase.ended);
      expect(scope(tester).read(activeCallProvider), isNull);
      // Others are still in there, so the meeting stays live in the list.
      expect(find.text('Live'), findsOneWidget);

      // The red button leaves too.
      await joinLive(tester);
      expect(connector.opened.length, 2);
      await tester.tap(find.byTooltip('Leave the meeting'));
      await wait(tester, 400);
      await tester.tap(find.text('Leave meeting'));
      await wait(tester, 800);
      expect(find.byType(MeetingsHome), findsOneWidget);
      expect(connector.opened.last.state.value.phase, CallPhase.ended);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('leaving a meeting where I was alone moves it to Recent', (tester) async {
      await open(tester);
      await tester.tap(find.text('Start a meeting'));
      await wait(tester, 500);
      await tester.tap(find.text('Join now'));
      await wait(tester, 800);
      await tester.tap(find.text('Leave'));
      await wait(tester, 400);
      expect(find.text('End this meeting?'), findsOneWidget, reason: 'nobody else is here');
      await tester.tap(find.text('End meeting'));
      await wait(tester, 800);

      expect(find.byType(MeetingsHome), findsOneWidget);
      expect(find.text('Aina\'s meeting'), findsOneWidget);
      expect(find.text('Call again'), findsNWidgets(3));
      expect(find.text('Live'), findsOneWidget, reason: 'only the sample meeting is still live');
      await close(tester);
    });

    testWidgets('taking the screen away ends the call and leaves no timer behind', (tester) async {
      final connector = await open(tester);
      await joinLive(tester);
      await close(tester);
      expect(connector.opened.single.state.value.phase, CallPhase.ended);
    });

    testWidgets('a call that drops says why on the list, and a weak line shows while it lasts', (tester) async {
      final session = HandSession(boardNow.subtract(const Duration(minutes: 3)));
      await open(tester, connector: HandConnector(session));
      await joinLive(tester);
      expect(find.textContaining('2 people, not encrypted'), findsOneWidget);

      session.box.value = session.box.value.copyWith(problem: () => 'Wren cannot use the microphone. Allow it in System Settings.');
      await wait(tester, 300);
      expect(find.text('Wren cannot use the microphone. Allow it in System Settings.'), findsOneWidget);

      session.box.value = session.box.value.copyWith(phase: CallPhase.reconnecting, problem: () => null);
      await wait(tester, 300);
      expect(find.text('Reconnecting…'), findsOneWidget);

      // For a moment nobody is there to see. The others are still in the call,
      // so leaving now does not end it for them.
      final there = session.box.value;
      session.box.value = there.copyWith(participants: [there.me!]);
      await wait(tester, 300);
      await tester.tap(find.text('Leave'));
      await wait(tester, 500);
      expect(find.text('Leave this meeting?'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(tester, 500);
      expect(session.left, isFalse);
      session.box.value = there;

      session.box.value = session.box.value.copyWith(phase: CallPhase.ended, problem: () => 'The call was lost. Check your connection.');
      await wait(tester, 800);
      expect(find.byType(MeetingsHome), findsOneWidget);
      expect(find.text('The call was lost. Check your connection.'), findsOneWidget);
      expect(session.left, isTrue);

      await tester.tap(find.byTooltip('Hide this'));
      await wait(tester, 300);
      expect(find.text('The call was lost. Check your connection.'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });

  group('AI in a call', () {
    testWidgets('with no AI the call still works, and says calmly what is missing', (tester) async {
      await open(tester);
      await joinLive(tester);
      await wait(tester, 1500);

      expect(find.text('Live captions'), findsOneWidget);
      expect(find.text('Needs a voice key'), findsOneWidget);
      expect(find.text('Add a voice key in Settings and what people say shows up here as text.'), findsOneWidget);
      expect(find.byType(NotesPanel), findsOneWidget);
      expect(find.text('Needs AI set up'), findsOneWidget);
      expect(find.text('Set up AI in Settings and Wren writes notes and action items while you talk.'), findsOneWidget);
      expect(find.text('Wren AI, taking notes'), findsNothing, reason: 'no note taker tile without AI');
      expect(find.text('Summary so far'), findsNothing);
      expect(find.text('Add to Tasks'), findsNothing);
      expect(find.textContaining('Share notes'), findsNothing);

      // The People tab needs no AI.
      await tester.tap(find.text('People'));
      await wait(tester, 400);
      expect(find.text('Who talked since you joined'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('with AI: live captions, notes and action items', (tester) async {
      await open(tester, overrides: [callAiProvider.overrideWithValue(const DemoCallAi())]);
      await joinLive(tester);
      expect(find.text('Wren AI, taking notes'), findsOneWidget);
      expect(find.text('Live captions by ElevenLabs Scribe'), findsOneWidget);
      expect(find.textContaining('The numbers match the sheet.'), findsOneWidget, reason: 'Daniel is talking');

      await wait(tester, 2600);
      // Mei talks now, and the caption is hers.
      expect(find.textContaining('I can'), findsOneWidget);
      final ai = scope(tester).read(callLiveAiProvider);
      expect(ai.caption!.speakerName, 'Mei Tanaka');
      expect(ai.lines.length, 4);

      expect(find.text('Summary so far'), findsOneWidget);
      for (final note in [
        'Mei shared the pricing page draft.',
        'Daniel checked the numbers against the sheet. They match.',
        'Ravi left two small fixes as comments in the doc.',
        'Only the yearly price needs a second look.',
      ]) {
        expect(find.text(note), findsOneWidget, reason: note);
      }
      expect(find.text('11:02'), findsOneWidget);
      expect(find.text('Action items'), findsOneWidget);
      for (final task in ['Check the yearly price', 'Fix the two comments in the doc', 'Ship the pricing page']) {
        expect(find.text(task), findsOneWidget, reason: task);
      }
      expect(find.text('Mei, today'), findsOneWidget);

      // Tasks and the chat are not wired here, so their buttons stay away.
      expect(find.text('Add to Tasks'), findsNothing);
      expect(find.textContaining('Share notes'), findsNothing);

      // When Mei's line is over a fifth note comes in.
      await wait(tester, 4500);
      expect(find.text('Mei will check the yearly price after the call.'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('action items go to Tasks and notes to the chat, through the hooks', (tester) async {
      final added = <CallActionItem>[];
      final shared = <String>[];
      await open(
        tester,
        overrides: [
          callAiProvider.overrideWithValue(const DemoCallAi()),
          callAddTaskProvider.overrideWithValue((item) async => added.add(item)),
          callShareNotesProvider.overrideWithValue(CallShareNotes(chatName: 'launch', send: (text) async => shared.add(text))),
        ],
      );
      await joinLive(tester);
      await wait(tester, 2600);

      expect(find.text('Add to Tasks'), findsNWidgets(3));
      await tester.tap(find.text('Add to Tasks').first);
      await wait(tester, 600);
      expect(added, const [CallActionItem(title: 'Check the yearly price', who: 'Mei', when: 'today')]);
      expect(find.text('In Tasks'), findsOneWidget);
      expect(find.text('Add to Tasks'), findsNWidgets(2));

      // The Tasks tab has the same items and one button for the rest.
      // ("Tasks" is also a word in the sidebar; the tab comes after it.)
      await tester.tap(find.text('Tasks').last);
      await wait(tester, 500);
      expect(find.text('Summary so far'), findsNothing);
      expect(find.text('In Tasks'), findsOneWidget);
      await tester.tap(find.text('Add all to Tasks'));
      await wait(tester, 600);
      expect(added.map((a) => a.title), ['Check the yearly price', 'Fix the two comments in the doc', 'Ship the pricing page']);
      expect(find.text('In Tasks'), findsNWidgets(3));
      expect(find.text('Add all to Tasks'), findsNothing);

      await tester.tap(find.text('Share notes in launch'));
      await wait(tester, 600);
      expect(shared.single, contains('Mei shared the pricing page draft.'));
      expect(shared.single, contains('Check the yearly price'));
      expect(find.text('Shared in launch'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('the name next to the captions comes from the AI that is set up', (tester) async {
      await open(tester, overrides: [callAiProvider.overrideWithValue(const DemoCallAi(captionsBy: 'Whisper on this Mac'))]);
      await joinLive(tester);
      expect(find.text('Live captions by Whisper on this Mac'), findsOneWidget);
      expect(find.textContaining('ElevenLabs'), findsNothing);
      await close(tester);

      // No name given: no "by" at all.
      await open(tester, overrides: [callAiProvider.overrideWithValue(const DemoCallAi(captionsBy: ''))]);
      await joinLive(tester);
      expect(find.text('Live captions'), findsOneWidget);
      expect(find.textContaining('Live captions by'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('the caption language can be picked', (tester) async {
      await open(tester, overrides: [callAiProvider.overrideWithValue(const DemoCallAi())]);
      await joinLive(tester);
      await tester.tap(find.text('As spoken'));
      await wait(tester, 400);
      for (final language in callCaptionLanguages) {
        expect(find.text(language), findsWidgets, reason: language);
      }
      await tester.tap(find.text('Spanish'));
      await wait(tester, 400);
      expect(scope(tester).read(callCaptionLanguageProvider), 'Spanish');
      expect(find.text('Spanish'), findsOneWidget);
      expect(find.text('French'), findsNothing, reason: 'the menu closed');
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('the notes panel opens and closes', (tester) async {
      await open(tester, overrides: [callAiProvider.overrideWithValue(const DemoCallAi())]);
      await joinLive(tester);
      expect(find.byType(NotesPanel), findsOneWidget, reason: 'open by itself in a wide window');
      final wide = tileRect(tester, 'Mei Tanaka').width;

      await tester.tap(find.byTooltip('Close AI notes'));
      await wait(tester, 600);
      expect(find.byType(NotesPanel), findsNothing);
      expect(tileRect(tester, 'Mei Tanaka').width, greaterThan(wide), reason: 'the stage takes the room');

      await tester.tap(find.widgetWithText(WButton, 'AI notes'));
      await wait(tester, 600);
      expect(find.byType(NotesPanel), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });

  group('Several screens at once', () {
    const mei = SharedScreen(id: 's-mei', ownerId: 'mei', ownerName: 'Mei Tanaka', aspect: 1.6);
    const dan = SharedScreen(id: 's-dan', ownerId: 'dan', ownerName: 'Daniel Okafor', aspect: 1.6);
    const ravi = SharedScreen(id: 's-ravi', ownerId: 'ravi', ownerName: 'Ravi Menon', whole: false);
    const mine = SharedScreen(id: 's-me', ownerId: 'me', ownerName: 'Aina Rahman', mine: true);

    /// A call with four people in it. The test says who shows what.
    Future<HandSession> start(WidgetTester tester, {Size size = big}) async {
      final session = HandSession(boardNow.subtract(const Duration(minutes: 3)));
      session.box.value = session.box.value.copyWith(
        participants: [
          ...session.box.value.participants,
          const CallParticipant(id: 'dan', name: 'Daniel Okafor'),
          const CallParticipant(id: 'ravi', name: 'Ravi Menon'),
        ],
      );
      await open(tester, size: size, connector: HandConnector(session));
      await joinLive(tester);
      return session;
    }

    Future<void> show(WidgetTester tester, HandSession session, List<SharedScreen> screens) async {
      session.box.value = session.box.value.copyWith(screens: screens);
      await wait(tester, 500);
    }

    Rect rectOf(Element e) {
      final box = e.renderObject! as RenderBox;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    /// The stage's own button on the tile with this label.
    Finder sizeButton(WidgetTester tester, String label) {
      final tile = tileRect(tester, label);
      return find.byElementPredicate((e) => e.widget is ResizeButton && tile.contains(rectOf(e).center));
    }

    Future<void> doubleClick(WidgetTester tester, Offset at) async {
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(at);
      await wait(tester, 500);
    }

    void same(Rect a, Rect b, {String? reason}) {
      for (final (x, y) in [(a.left, b.left), (a.top, b.top), (a.width, b.width), (a.height, b.height)]) {
        expect(x, closeTo(y, .01), reason: '${reason ?? ''} $a, $b');
      }
    }

    /// The button never lies on what the screen has over it, and both stay inside their tile.
    void buttonsAreClear(WidgetTester tester) {
      final bars = [for (final e in find.byType(CallBar).evaluate()) rectOf(e)];
      for (final e in find.byType(ResizeButton).evaluate()) {
        final button = rectOf(e);
        expect(bars.any((bar) => bar.inflate(4).overlaps(button)), isFalse, reason: 'button $button, bars $bars');
        final tiles = [for (final t in find.byType(CallTile).evaluate()) rectOf(t)];
        final tile = tiles.where((t) => t.contains(button.center)).single;
        expect(button.topLeft - tile.topLeft, const Offset(10, 10));
      }
    }

    testWidgets('two screens share the large place at the same size; Enlarge and Back change that', (tester) async {
      final session = await start(tester);
      final handle = tester.ensureSemantics();

      // One screen alone is large, as it always was, and has nothing to change its size.
      await show(tester, session, [mei]);
      final place = tileRect(tester, 'Mei\'s screen');
      expect(place.width, greaterThan(tileRect(tester, 'Daniel Okafor').width * 2));
      expect(find.byType(ResizeButton), findsNothing);
      expect(find.text('Ask to control'), findsOneWidget);

      await show(tester, session, [mei, dan]);
      final a = tileRect(tester, 'Mei\'s screen'), b = tileRect(tester, 'Daniel\'s screen');
      expect(a.size, b.size);
      same(a.expandToInclude(b), place, reason: 'together they fill the large place');
      expect(a.overlaps(b), isFalse);
      expect(a.height, greaterThan(tileRect(tester, 'Daniel Okafor').height), reason: 'neither is a small tile');
      for (final person in ['Mei Tanaka', 'Daniel Okafor', 'Ravi Menon', 'You']) {
        expect(tileRect(tester, person).left, greaterThan(place.right), reason: '$person stays in the column');
      }
      expect(find.byTooltip('Enlarge'), findsNWidgets(2));
      expect(find.bySemanticsLabel('Enlarge'), findsWidgets);
      expect(find.byTooltip('Back to normal size'), findsNothing);
      expect(find.text('Ask to control'), findsNWidgets(2), reason: 'what lies over a screen is still there');
      buttonsAreClear(tester);

      await tester.tap(sizeButton(tester, 'Daniel\'s screen'));
      await wait(tester, 500);
      same(tileRect(tester, 'Daniel\'s screen'), place, reason: 'the whole large place');
      final small = tileRect(tester, 'Mei\'s screen');
      expect(small.left, greaterThan(place.right), reason: 'the other one is a small tile in the column');
      expect(small.width, lessThan(place.width / 2));
      expect(find.byTooltip('Back to normal size'), findsOneWidget);
      expect(find.bySemanticsLabel('Back to normal size'), findsWidgets);
      expect(find.byTooltip('Enlarge'), findsNothing);
      expect(find.text('Ask to control'), findsOneWidget);
      buttonsAreClear(tester);

      await tester.tap(find.byTooltip('Back to normal size'));
      await wait(tester, 500);
      same(tileRect(tester, 'Mei\'s screen'), a);
      same(tileRect(tester, 'Daniel\'s screen'), b);
      expect(find.byTooltip('Enlarge'), findsNWidgets(2));
      expect(find.text('Ask to control'), findsNWidgets(2));
      handle.dispose();
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('a double-click enlarges and puts back; one click does nothing; two fast clicks count once', (
      tester,
    ) async {
      final session = await start(tester);
      await show(tester, session, [mei, dan]);
      final a = tileRect(tester, 'Mei\'s screen'), b = tileRect(tester, 'Daniel\'s screen');
      final place = a.expandToInclude(b);

      await tester.tapAt(b.center);
      await wait(tester, 600);
      same(tileRect(tester, 'Daniel\'s screen'), b, reason: 'one click is not enough');

      await doubleClick(tester, b.center);
      same(tileRect(tester, 'Daniel\'s screen'), place);
      await doubleClick(tester, place.center);
      same(tileRect(tester, 'Mei\'s screen'), a);
      same(tileRect(tester, 'Daniel\'s screen'), b);

      // The button of the first tile stays under the mouse when the tile grows.
      final button = tester.getCenter(sizeButton(tester, 'Mei\'s screen'));
      await doubleClick(tester, button);
      same(tileRect(tester, 'Mei\'s screen'), place, reason: 'the second click did not put it back');
      expect(tester.getCenter(find.byTooltip('Back to normal size')), button, reason: 'the button did not move');
      expect(tester.getSize(find.byType(ResizeButton)), const Size(28, 28));
      await tester.tapAt(button);
      await wait(tester, 500);
      same(tileRect(tester, 'Mei\'s screen'), a);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('a new screen does not take the place of the enlarged one; when that one ends all are at normal size', (
      tester,
    ) async {
      final session = await start(tester);
      await show(tester, session, [mei, dan]);
      final place = tileRect(tester, 'Mei\'s screen').expandToInclude(tileRect(tester, 'Daniel\'s screen'));
      await tester.tap(sizeButton(tester, 'Mei\'s screen'));
      await wait(tester, 500);
      same(tileRect(tester, 'Mei\'s screen'), place);

      await show(tester, session, [mei, dan, ravi]);
      same(tileRect(tester, 'Mei\'s screen'), place, reason: 'what I enlarged stays');
      final fresh = tileRect(tester, 'Ravi\'s window');
      expect(fresh.left, greaterThan(place.right), reason: 'the new one is a small tile');
      expect(fresh.width, closeTo(tileRect(tester, 'Daniel\'s screen').width, .01));

      // A click on a small screen enlarges that one instead.
      await tester.tapAt(fresh.center);
      await wait(tester, 500);
      same(tileRect(tester, 'Ravi\'s window'), place);
      expect(tileRect(tester, 'Mei\'s screen').left, greaterThan(place.right));
      expect(find.byTooltip('Back to normal size'), findsOneWidget);

      // The enlarged one is not shown any more.
      await show(tester, session, [mei, dan]);
      final a = tileRect(tester, 'Mei\'s screen'), b = tileRect(tester, 'Daniel\'s screen');
      expect(a.size, b.size);
      same(a.expandToInclude(b), place);
      expect(find.byTooltip('Enlarge'), findsNWidgets(2));
      expect(find.byTooltip('Back to normal size'), findsNothing);

      // With nothing enlarged a new one joins the others: three of the same size in the large place.
      await show(tester, session, [mei, dan, ravi]);
      final three = [
        for (final label in ['Mei\'s screen', 'Daniel\'s screen', 'Ravi\'s window']) tileRect(tester, label),
      ];
      final places = layoutShownTiles(place.size, 3);
      for (var i = 0; i < 3; i++) {
        same(three[i], places[i].shift(place.topLeft));
        expect(three[i].size, three[0].size);
        expect(three[i].width, greaterThan(tileRect(tester, 'Mei Tanaka').width * 1.2), reason: 'not a small tile');
      }
      same(three[0].expandToInclude(three[1]).expandToInclude(three[2]), place);
      expect(find.byTooltip('Enlarge'), findsNWidgets(3));
      expect(find.text('Ask to control'), findsNWidgets(2), reason: 'a window cannot be controlled');
      buttonsAreClear(tester);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('my own screen counts as a shown thing, and five screens still fit', (tester) async {
      final session = await start(tester, size: small);
      await show(tester, session, [mine, mei]);
      expect(find.text('You are sharing your screen.'), findsOneWidget, reason: 'mine is a note, not a picture');
      final theirs = tileRect(tester, 'Mei\'s screen'), own = tileRect(tester, 'Your screen');
      expect(own.size, theirs.size);
      final place = theirs.expandToInclude(own);
      expect(find.byTooltip('Enlarge'), findsNWidgets(2));
      expect(find.text('Ask to control'), findsOneWidget);

      await tester.tap(sizeButton(tester, 'Your screen'));
      await wait(tester, 500);
      same(tileRect(tester, 'Your screen'), place);
      expect(find.text('You are sharing your screen.'), findsOneWidget);
      await doubleClick(tester, place.center);
      same(tileRect(tester, 'Your screen'), own);

      // Four share the large place. The fifth waits in the column, where a click enlarges it.
      const more = [
        SharedScreen(id: 's-mei-2', ownerId: 'mei', ownerName: 'Mei Tanaka', whole: false, number: 1),
        SharedScreen(id: 's-mei-3', ownerId: 'mei', ownerName: 'Mei Tanaka', whole: false, number: 2),
      ];
      await show(tester, session, [mei, dan, ...more, mine]);
      final four = [
        for (final label in ['Mei\'s screen', 'Daniel\'s screen', 'Mei\'s window 1', 'Mei\'s window 2'])
          tileRect(tester, label),
      ];
      for (final r in four) {
        expect(r.size, four.first.size);
        final inside = place.inflate(.01).contains(r.topLeft) && place.inflate(.01).contains(r.bottomRight);
        expect(inside, isTrue, reason: '$r in $place');
      }
      expect(find.byTooltip('Enlarge'), findsNWidgets(4));
      final fifth = tileRect(tester, 'Your screen');
      expect(fifth.left, greaterThan(place.right));
      final tiles = [for (final e in find.byType(CallTile).evaluate()) rectOf(e)];
      expect(tiles.length, lessThanOrEqualTo(9));
      final inColumn = tiles.where((t) => t.left > place.right).length;
      expect(inColumn, lessThanOrEqualTo(5), reason: 'four in the column, and me');
      final window = Offset.zero & small;
      for (var i = 0; i < tiles.length; i++) {
        expect(window.inflate(.01).intersect(tiles[i]), tiles[i], reason: 'a tile is outside the window');
        for (var j = i + 1; j < tiles.length; j++) {
          expect(tiles[i].deflate(.5).overlaps(tiles[j].deflate(.5)), isFalse);
        }
      }
      buttonsAreClear(tester);
      await tester.tapAt(fifth.center);
      await wait(tester, 500);
      same(tileRect(tester, 'Your screen'), place);
      expect(find.byTooltip('Back to normal size'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('alone with two screens of my own: they take the whole stage, with my picture over it', (tester) async {
      final session = HandSession(boardNow.subtract(const Duration(minutes: 3)));
      session.box.value = session.box.value.copyWith(participants: [session.box.value.me!]);
      await open(tester, connector: HandConnector(session));
      await joinLive(tester);
      await show(tester, session, const [
        SharedScreen(id: 's-me-1', ownerId: 'me', ownerName: 'Aina Rahman', mine: true, number: 1),
        SharedScreen(id: 's-me-2', ownerId: 'me', ownerName: 'Aina Rahman', mine: true, number: 2),
      ]);
      final a = tileRect(tester, 'Your screen 1'), b = tileRect(tester, 'Your screen 2');
      expect(a.size, b.size);
      expect(a.overlaps(b), isFalse);
      expect(find.byType(CallTile), findsNWidgets(2), reason: 'there is nobody for a column');
      final self = tester.getRect(find.byType(SelfView));
      expect(self.right, closeTo(a.expandToInclude(b).right - 12, .01), reason: 'no empty column at the right');
      expect(find.byTooltip('Enlarge'), findsNWidgets(2));
      for (final e in find.byType(ResizeButton).evaluate()) {
        expect(rectOf(e).overlaps(self), isFalse);
      }

      await tester.tap(sizeButton(tester, 'Your screen 2'));
      await wait(tester, 500);
      expect(tileRect(tester, 'Your screen 2').width, greaterThan(tileRect(tester, 'Your screen 1').width * 2));
      await tester.tap(find.byTooltip('Back to normal size'));
      await wait(tester, 500);
      same(tileRect(tester, 'Your screen 1'), a);
      same(tileRect(tester, 'Your screen 2'), b);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });

  group('Fits the window', () {
    for (final size in [big, small]) {
      testWidgets('every state of the call, nothing spills over (${size.width.toInt()} x ${size.height.toInt()})', (tester) async {
        final connector = await open(
          tester,
          size: size,
          moving: true,
          overrides: [
            callAiProvider.overrideWithValue(const DemoCallAi()),
            callAddTaskProvider.overrideWithValue((_) async {}),
            callShareNotesProvider.overrideWithValue(CallShareNotes(chatName: 'launch', send: (_) async {})),
          ],
        );
        await tester.tap(liveJoin);
        await wait(tester, 500);
        expect(tester.takeException(), isNull, reason: 'pre-join sheet');
        await tester.tap(find.text('Join now'));
        await wait(tester, 800);
        expect(tester.takeException(), isNull, reason: 'the call');

        // In the small window the notes start closed.
        expect(find.byType(NotesPanel), size == big ? findsOneWidget : findsNothing);
        if (size == small) {
          await tester.tap(find.widgetWithText(WButton, 'AI notes'));
          await wait(tester, 600);
        }
        await wait(tester, 2500);
        expect(find.byType(NotesPanel), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'notes open');

        await tester.tap(find.text('Tasks').last);
        await wait(tester, 400);
        await tester.tap(find.text('Add to Tasks').first);
        await wait(tester, 500);
        expect(tester.takeException(), isNull, reason: 'tasks tab');
        await tester.tap(find.text('People'));
        await wait(tester, 400);
        expect(tester.takeException(), isNull, reason: 'people tab');
        await tester.tap(find.text('Notes'));
        await wait(tester, 400);

        await tester.tap(find.text('Speaker'));
        await wait(tester, 700);
        expect(tester.takeException(), isNull, reason: 'speaker view');

        await tester.tap(find.byTooltip('Mute'));
        await tester.tap(find.byTooltip('Raise your hand'));
        await tester.tap(find.byTooltip('Share your screen'));
        await wait(tester, 500);
        expect(tester.takeException(), isNull, reason: 'picking a screen');
        await tester.tap(find.text('Built-in display'));
        await wait(tester, 200);
        await tester.tap(find.text('Share').last);
        await wait(tester, 700);
        expect(connector.opened.single.state.value.me!.screenSharing, isTrue);
        expect(tester.takeException(), isNull, reason: 'sharing, muted, hand up');

        // Every tile and my own picture stay inside the window.
        final window = Offset.zero & size;
        for (final e in find.byType(CallTile).evaluate()) {
          final box = e.renderObject! as RenderBox;
          final r = box.localToGlobal(Offset.zero) & box.size;
          expect(window.contains(r.topLeft) && window.contains(r.bottomRight - const Offset(.01, .01)), isTrue, reason: '$r');
        }
        // Next to a shown screen I stand in the column, not on top of it.
        expect(find.byType(SelfView), findsNothing);
        expect(find.byWidgetPredicate((w) => w is CallTile && w.label == 'You'), findsOneWidget);

        await tester.tap(find.byTooltip('You are sharing'));
        await wait(tester, 400);
        await tester.tap(find.text('Stop sharing'));
        await wait(tester, 400);
        await tester.tap(find.text('Grid'));
        await wait(tester, 700);
        await tester.tap(find.byTooltip('Turn live captions off'));
        await wait(tester, 500);
        expect(tester.takeException(), isNull, reason: 'captions off');

        await tester.tap(find.byTooltip('Leave the meeting'));
        await wait(tester, 400);
        await tester.tap(find.text('Leave meeting'));
        await wait(tester, 800);
        expect(find.byType(MeetingsHome), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'back on the list');
        await close(tester);
      });
    }

    for (final size in [big, small]) {
      testWidgets('my own picture does not sit on the face of the tile under it (${size.width.toInt()} x ${size.height.toInt()})', (tester) async {
        await open(tester, size: size, overrides: [callAiProvider.overrideWithValue(const DemoCallAi())]);
        await joinLive(tester, camera: true);
        await wait(tester, 800);
        final self = tester.getRect(find.byType(SelfView));
        for (final e in find.descendant(of: find.byType(CallTile), matching: find.byType(Avatar)).evaluate()) {
          final box = e.renderObject! as RenderBox;
          final face = box.localToGlobal(Offset.zero) & box.size;
          expect(self.overlaps(face), isFalse, reason: 'self $self, face $face');
        }
        expect(self.width, greaterThanOrEqualTo(96));

        // Same in speaker view, where it floats over the large tile.
        await tester.tap(find.text('Speaker'));
        await wait(tester, 800);
        final self2 = tester.getRect(find.byType(SelfView));
        for (final e in find.descendant(of: find.byType(CallTile), matching: find.byType(Avatar)).evaluate()) {
          final box = e.renderObject! as RenderBox;
          final face = box.localToGlobal(Offset.zero) & box.size;
          expect(self2.overlaps(face), isFalse, reason: 'self $self2, face $face');
        }

        // With the notes open the tiles are at their smallest. The round
        // face still stays clear of my picture.
        await tester.tap(find.text('Grid'));
        if (find.byType(NotesPanel).evaluate().isEmpty) await tester.tap(find.text('AI notes').first);
        await wait(tester, 800);
        expect(find.byType(NotesPanel), findsOneWidget);
        final self3 = tester.getRect(find.byType(SelfView));
        final face3 = tester.getRect(
          find.descendant(of: find.byWidgetPredicate((w) => w is CallTile && w.ai), matching: find.byType(Avatar)),
        );
        final c = face3.center;
        final nearest = Offset(c.dx.clamp(self3.left, self3.right), c.dy.clamp(self3.top, self3.bottom));
        expect((nearest - c).distance, greaterThanOrEqualTo(face3.width / 2 + 4), reason: 'self $self3, face $face3');
        expect(tester.takeException(), isNull);
        await close(tester);
      });
    }

    testWidgets('a new meeting, alone and then with one more, in the small window', (tester) async {
      await open(tester, size: small, overrides: [callAiProvider.overrideWithValue(const DemoCallAi())]);
      await tester.tap(find.text('Start a meeting'));
      await wait(tester, 500);
      await tester.tap(find.text('Join now'));
      await wait(tester, 800);
      expect(find.text('No one else is here yet.'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await wait(tester, 6000);
      expect(find.textContaining('2 people'), findsOneWidget);
      expect(find.textContaining('Hi, I am here.'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });
}
