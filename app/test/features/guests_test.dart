import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/guest_door.dart';
import 'package:wren/features/meetings/guest_link.dart';
import 'package:wren/features/meetings/guests_state.dart';
import 'package:wren/features/meetings/guests_ui.dart';
import 'package:wren/features/meetings/invitation.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';

import '../fakes/fake_guest_door.dart';

final now = DateTime(2026, 12, 7, 11, 12, 41);
const sam = Guest(id: 'g1', name: 'Sam Lee');
const ann = Guest(id: 'g2', name: 'Ann Berg');

Future<void> wait(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late FakeGuestDoor door;
  late KeyedSession session;
  late DemoMeetingsRepository meetings;
  final copied = <String>[];

  setUp(() {
    door = FakeGuestDoor();
    session = KeyedSession(now);
    meetings = DemoMeetingsRepository(now: () => now);
    copied.clear();
  });

  List<Override> overrides() => [
    clockProvider.overrideWithValue(() => now),
    callConnectorProvider.overrideWithValue(KeyedConnector(session)),
    meetingsRepositoryProvider.overrideWithValue(meetings),
    guestDoorProvider.overrideWithValue((roomId) => door),
  ];

  /// The whole window, in a call that just started. Shows [section].
  Future<ProviderContainer> open(WidgetTester tester, {Section section = Section.meetings, Size size = const Size(1440, 900), bool meeting = true}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...overrides(), sectionProvider.overrideWith(() => Val(section))],
        child: const WrenApp(home: AppShell()),
      ),
    );
    await wait(tester, 1000);
    final app = ProviderScope.containerOf(tester.element(find.byType(AppShell)));
    final made = await meetings.startInstant('Launch plan');
    await app.read(activeCallProvider.notifier).join(made.target, meeting: meeting ? made : null);
    await wait(tester, 1000);
    return app;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  /// The message "Copy invitation" writes for the call that is on.
  Future<String> invitation(ProviderContainer app, {GuestLink? link}) async {
    final m = (await meetings.watchMeetings().first).last;
    return invitationText(
      from: app.read(chatRepositoryProvider).me.name,
      title: m.title,
      code: m.code,
      start: m.start,
      length: m.length,
      live: true,
      link: link == null ? null : 'https://team.example.com/meet/${link.id}#${link.secret}',
    );
  }

  testWidgets('Invite copies an invitation whose link opens the call, and tells the server and the team', (tester) async {
    final app = await open(tester);
    await tester.tap(find.text('Invite'));
    await wait(tester);
    expect(find.text('Guests'), findsOneWidget);
    expect(find.byType(WSwitch), findsNothing, reason: 'nothing to turn off yet');
    expect(find.text('Copy guest link'), findsNothing, reason: 'the invitation carries the link now');
    await tester.tap(find.widgetWithText(WButton, 'Copy invitation').last);
    await wait(tester);

    final link = (await meetings.watchMeetings().first).last.guests!;
    expect(copied.single, await invitation(app, link: link));
    expect(copied.single, contains('The meeting is on now.'));
    expect(copied.single, contains('https://team.example.com/meet/${link.id}#${link.secret}\n'));
    expect(door.open[link.id], isTrue);
    expect(unlockForGuests(link, door.locked!), (key: session.key.value.key, title: 'Launch plan'));
    expect(door.said.join(), isNot(contains(link.secret)), reason: 'the server never hears the secret');
    expect(find.text('Copied'), findsOneWidget);

    // Again: the same link.
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(find.widgetWithText(WButton, 'Copy invitation').last);
    await wait(tester);
    expect(copied, hasLength(2));
    expect(copied.last, copied.first);

    // Off: nobody new. On again: the same link works again.
    await tester.tap(find.byType(WSwitch));
    await wait(tester);
    expect(door.open[link.id], isFalse);
    expect(find.text('The guest link is off'), findsOneWidget);
    expect((await meetings.watchMeetings().first).last.guests!.on, isFalse);
    await tester.tap(find.byType(WSwitch));
    await wait(tester);
    expect(door.open[link.id], isTrue);

    // Off, and then copied: a new link. The old one stays off.
    await tester.tap(find.byType(WSwitch));
    await wait(tester, 2500); // until it no longer says "Copied"
    expect(find.text('The guest link is off. The next invitation you copy has a new link.'), findsOneWidget);
    await tester.tap(find.widgetWithText(WButton, 'Copy invitation').last);
    await wait(tester);
    final next = (await meetings.watchMeetings().first).last.guests!;
    expect(next.id, isNot(link.id));
    expect(next.secret, isNot(link.secret));
    expect(copied.last, await invitation(app, link: next));
    expect(copied.last, isNot(contains(link.secret)));
    expect((door.open[link.id], door.open[next.id]), (false, true));
    expect(session.key.value.madeAt, 100, reason: 'nobody was sent away, so the key stays');
    await close(tester);
  });

  testWidgets('The code for teammates can be copied too', (tester) async {
    await open(tester);
    await tester.tap(find.text('Invite'));
    await wait(tester);
    await tester.tap(find.text('Copy code'));
    await wait(tester, 200);
    expect(copied, [(await meetings.watchMeetings().first).last.code]);
    await close(tester);
  });

  testWidgets('Someone who wants to join shows in every part of the app, and one click lets them in', (tester) async {
    final app = await open(tester, section: Section.tasks);
    await app.read(callGuestsProvider.notifier).linkToShare();
    await wait(tester);
    door.knock([sam, ann]);
    await wait(tester);
    expect(find.text('Sam Lee wants to join'), findsOneWidget);
    expect(find.text('Guest, for Launch plan'), findsNWidgets(2), reason: 'it always says this is a guest');

    await tester.tap(find.text('Let in').first);
    await wait(tester);
    expect(door.said.last, 'let in g1');
    expect(find.text('Sam Lee wants to join'), findsNothing);
    await tester.tap(find.text('Say no'));
    await wait(tester);
    expect(door.said.last, 'send away g2');
    expect(find.text('Ann Berg wants to join'), findsNothing);
    await close(tester);
  });

  testWidgets('Saying no to someone who was let in a moment before gives the call a new key', (tester) async {
    final app = await open(tester);
    await app.read(callGuestsProvider.notifier).linkToShare();
    await wait(tester);
    door.knock([sam]);
    await wait(tester);
    await tester.tap(find.text('Say no'));
    await wait(tester);
    expect(session.key.value.madeAt, 100, reason: 'they never had the key');
    door.letInByOthers = true;
    door.knock([ann]);
    await wait(tester);
    await tester.tap(find.text('Say no'));
    await wait(tester);
    expect(session.key.value.madeAt, 101);
    await close(tester);
  });

  testWidgets('A new call in the same meeting gets a new key, so earlier guests cannot listen', (tester) async {
    final app = await open(tester);
    await app.read(callGuestsProvider.notifier).linkToShare();
    await wait(tester);
    expect(session.key.value.madeAt, 100, reason: 'nobody had the key before the link was made');
    await app.read(activeCallProvider.notifier).leave();
    await wait(tester);

    Future<void> again(KeyedSession next) async {
      session = next;
      app.updateOverrides([...overrides(), sectionProvider.overrideWith(() => Val(Section.meetings))]);
      final m = (await meetings.watchMeetings().first).last;
      await app.read(activeCallProvider.notifier).join(m.target, meeting: m);
      await wait(tester, 1000);
    }

    // A guest who stayed behind does not count as somebody of the team.
    await again(KeyedSession(now)..add(const CallParticipant(id: 'guest:g1', name: 'Sam Lee', guest: true)));
    expect(session.key.value.madeAt, 101);
    expect(unlockForGuests(app.read(callGuestsProvider).link!, door.locked!).key, session.key.value.key);
    await app.read(activeCallProvider.notifier).leave();
    await wait(tester);

    // Mei started it: her app did that already.
    await again(KeyedSession(now)..add(const CallParticipant(id: 'mei', name: 'Mei Tanaka')));
    expect(session.key.value.madeAt, 100);
    await close(tester);
  });

  testWidgets('When letting in fails, the card comes back and the call says so', (tester) async {
    final app = await open(tester);
    await app.read(callGuestsProvider.notifier).linkToShare();
    await wait(tester);
    door.knock([sam]);
    await wait(tester);
    door.trouble = DoorTrouble.other;
    await tester.tap(find.text('Let in'));
    await wait(tester, 300);
    expect(find.text('Sam Lee wants to join'), findsOneWidget);
    expect(find.text('Could not let Sam Lee in.'), findsWidgets);
    door.trouble = null;
    await close(tester);
  });

  testWidgets('Many people waiting do not fill the window', (tester) async {
    final app = await open(tester);
    await app.read(callGuestsProvider.notifier).linkToShare();
    await wait(tester);
    door.knock([for (var i = 0; i < 6; i++) Guest(id: 'g$i', name: 'Guest number $i')]);
    await wait(tester);
    expect(find.text('Let in'), findsNWidgets(3));
    expect(find.text('3 more people are waiting'), findsOneWidget);
    await close(tester);
  });

  testWidgets('A guest is named as one, and taking them out gives the call a new key', (tester) async {
    final app = await open(tester);
    await app.read(callGuestsProvider.notifier).linkToShare();
    await wait(tester);
    session.add(const CallParticipant(id: 'guest:g1', name: 'Sam Lee', guest: true));
    app.read(callNotesTabProvider.notifier).set(2);
    await wait(tester, 1000);
    expect(find.text('Sam Lee (guest)'), findsNWidgets(2), reason: 'on the tile and in the list');

    final before = session.key.value;
    await tester.tap(find.byTooltip('Take Sam Lee out of the call'));
    await wait(tester, 200);
    expect(door.said, isNot(contains('send away g1')), reason: 'the first click only asks');
    await tester.tap(find.text('Take out'));
    await wait(tester);
    expect(door.said, contains('send away g1'));
    expect(session.key.value.key, isNot(before.key));
    final link = app.read(callGuestsProvider).link!;
    expect(unlockForGuests(link, door.locked!).key, session.key.value.key, reason: 'the guests who stay get the new key');
    await close(tester);
  });

  testWidgets('When the server forgot the door, the app puts it back', (tester) async {
    final app = await open(tester);
    await app.read(callGuestsProvider.notifier).linkToShare();
    await wait(tester);
    final id = app.read(callGuestsProvider).link!.id;
    door.forget();
    await wait(tester, 1500);
    expect(door.open[id], isTrue);
    expect(door.locked, isNotNull);
    door.knock([sam]);
    await wait(tester);
    expect(find.text('Sam Lee wants to join'), findsOneWidget);
    await close(tester);
  });

  testWidgets('An older team server is explained, and no dead link is copied', (tester) async {
    door.trouble = DoorTrouble.notThere;
    await open(tester);
    await tester.tap(find.text('Invite'));
    await wait(tester);
    await tester.tap(find.widgetWithText(WButton, 'Copy invitation').last);
    await wait(tester);
    // The invitation still works for people with Wren. It has no link in it.
    final m = (await meetings.watchMeetings().first).last;
    expect(copied.single, isNot(contains('http')));
    expect(copied.single, contains('Join in the Wren app'));
    expect(copied.single, endsWith(m.code));
    expect(m.guests, isNull);
    expect(find.textContaining("Your team's server does not have guest links yet."), findsWidgets);
    await close(tester);
  });

  testWidgets('The last teammate to hang up ends it for the guests; not before', (tester) async {
    final app = await open(tester);
    await app.read(callGuestsProvider.notifier).linkToShare();
    await wait(tester);
    session.add(const CallParticipant(id: 'guest:g1', name: 'Sam Lee', guest: true));
    session.add(const CallParticipant(id: 'mei', name: 'Mei Tanaka'));
    await wait(tester);
    await app.read(activeCallProvider.notifier).leave();
    await wait(tester);
    expect(door.said, isNot(contains('end')), reason: 'Mei is still in it');
    expect((await meetings.watchMeetings().first).last.ended, isFalse);

    session = KeyedSession(now)..add(const CallParticipant(id: 'guest:g1', name: 'Sam Lee', guest: true));
    final m = (await meetings.watchMeetings().first).last;
    app.updateOverrides([...overrides(), sectionProvider.overrideWith(() => Val(Section.meetings))]);
    await app.read(activeCallProvider.notifier).join(m.target, meeting: m);
    await wait(tester);
    await app.read(activeCallProvider.notifier).leave();
    await wait(tester);
    expect(door.said, contains('end'));
    expect((await meetings.watchMeetings().first).last.ended, isTrue);
    await close(tester);
  });

  testWidgets('A chat call and the sample data have no guest links', (tester) async {
    final app = await open(tester, meeting: false);
    expect(app.read(callGuestsProvider).possible, isFalse);
    expect(find.byType(InviteButton), findsNothing);
    expect(find.text('Copy invitation'), findsNothing, reason: 'a chat call has no code to invite with');
    await close(tester);
  });

  testWidgets('The button on my own tile copies the whole invitation and says so', (tester) async {
    final app = await open(tester);
    expect(find.textContaining('Copy the code'), findsNothing);
    final before = tester.getSize(find.ancestor(of: find.text('Copy invitation'), matching: find.byType(AnimatedContainer)).first);
    await tester.tap(find.text('Copy invitation'));
    await wait(tester);
    final link = (await meetings.watchMeetings().first).last.guests!;
    expect(copied.single, await invitation(app, link: link));
    expect(find.text('Copied'), findsOneWidget);
    expect(tester.getSize(find.ancestor(of: find.text('Copied'), matching: find.byType(AnimatedContainer)).first), before, reason: 'the button keeps its size');
    await wait(tester, 2500);
    expect(find.text('Copied'), findsNothing);
    await close(tester);
  });

  testWidgets('Without guest links the invitation has the code and how to join in Wren', (tester) async {
    await tester.pumpWidget(const SizedBox());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    await tester.pumpWidget(
      ProviderScope(
        // No guest door: a team whose server has no guest links.
        overrides: [...overrides().take(3), sectionProvider.overrideWith(() => Val(Section.meetings))],
        child: const WrenApp(home: AppShell()),
      ),
    );
    await wait(tester, 1000);
    final app = ProviderScope.containerOf(tester.element(find.byType(AppShell)));
    final made = await meetings.startInstant('Launch plan');
    await app.read(activeCallProvider.notifier).join(made.target, meeting: made);
    await wait(tester, 1000);
    await tester.tap(find.text('Invite'));
    await wait(tester);
    expect(find.text('Guests'), findsNothing);
    await tester.tap(find.widgetWithText(WButton, 'Copy invitation').last);
    await wait(tester);
    expect(copied.single, await invitation(app));
    expect(copied.single, isNot(contains('http')));
    await close(tester);
  });

  testWidgets('The narrow window keeps an invite button and nothing overflows', (tester) async {
    await open(tester, size: const Size(1080, 680));
    expect(find.byType(InviteButton), findsOneWidget);
    expect(find.text('Copy invitation'), findsOneWidget, reason: 'on my tile while I am alone');
    await close(tester);
  });
}
