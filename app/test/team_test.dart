import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/guest_link.dart';
import 'package:wren/src/rust/api/core.dart' as rust;

void main() {
  group('People from the team room', () {
    test('A name is made from the sign-in name when none was set', () {
      expect(nameFor('@mei.tanaka:example.org', null), 'Mei Tanaka');
      expect(nameFor('@ravi_menon:example.org', '  '), 'Ravi Menon');
      expect(nameFor('@sofia:example.org', 'Sofia Marin'), 'Sofia Marin');
      expect(nameFor('@:example.org', null), '@:example.org');
    });

    test('Only joined people are listed, by name, each with a steady colour', () {
      final people = peopleFromMembers([
        (userId: '@tomas:x.org', displayName: 'Tomas Berg', joined: true),
        (userId: '@left:x.org', displayName: 'Gone Away', joined: false),
        (userId: '@aina:x.org', displayName: null, joined: true),
      ]);
      expect(people.map((p) => p.name), ['Aina', 'Tomas Berg']);
      expect(people.first.id, '@aina:x.org');
      expect(people.first.colorValue, colorFor('@aina:x.org'));
      expect(colorFor('@aina:x.org'), colorFor('@aina:x.org'));
    });
  });

  group('Meetings as shared records', () {
    late MemoryRecordStore store;
    late List<String> opened;
    var clock = DateTime(2026, 12, 7, 10);

    RecordMeetingsRepository repo({String me = '@aina:x.org', MemoryRecordStore? on}) {
      return RecordMeetingsRepository(
        on ?? store,
        now: () => clock,
        openRoom: (address, title) async {
          opened.add(address);
          return '!room-of-$address';
        },
        names: const {'@aina:x.org': 'Aina Rahman'},
        random: Random(7),
      );
    }

    setUp(() {
      store = MemoryRecordStore(me: '@aina:x.org');
      opened = [];
      clock = DateTime(2026, 12, 7, 10);
    });

    test('The guest link is kept with the meeting, and a teammate can paste it to join', () async {
      final r = repo();
      final m = await r.startInstant('Launch plan');
      expect(m.guests, isNull);
      final link = GuestLink.fresh('call-room');
      await r.setGuests(m.id, link);
      expect((await r.watchMeetings().first).single.guests, link);
      expect((await r.findByCode('https://team.example.com/meet/${link.id}#${link.secret}'))?.id, m.id);
      expect(opened.last, RecordMeetingsRepository.roomAddress(m.code), reason: 'they join as a teammate, not as a guest');
      expect(await r.findByCode('https://team.example.com/meet/${GuestLink.fresh('call-room').id}'), isNull);
      await r.markEnded(m.id, const Duration(minutes: 3));
      expect(await r.findByCode('https://team.example.com/meet/${link.id}'), isNull);
    });

    test('A code is easy to read out and a pasted link works', () {
      final code = newMeetingCode(Random(1));
      expect(code, matches(RegExp(r'^[a-z]{3}-[a-z]{4}-[a-z]{3}$')));
      expect(code, isNot(contains(RegExp('[ilo]'))), reason: 'no letters that look like digits');
      expect(meetingCodeFrom('  https://team.example/meet/ABC-defg-hjk/ '), 'abc-defg-hjk');
      expect(meetingCodeFrom(' '), '');
    });

    test('Starting a meeting makes its own room and a live record', () async {
      final m = await repo().startInstant('  Pricing review ');
      expect(m.title, 'Pricing review');
      expect(m.live, isTrue);
      expect(m.ended, isFalse);
      expect(opened, ['wren-meet-${m.code}']);
      expect(m.roomId, '!room-of-wren-meet-${m.code}');
      expect(m.people, isEmpty, reason: 'I do not list myself');

      final listed = await repo().watchMeetings().first;
      expect(listed.single.id, m.id);
      expect(listed.single.start, clock);
    });

    test('Someone else finds it by code, joins its room, and sees who made it', () async {
      final m = await repo().startInstant('Design weekly');
      opened.clear();

      // Mei's device reads the same records.
      final mei = MemoryRecordStore(me: '@mei:x.org');
      for (final r in await store.list(meetingKind)) {
        await mei.put(meetingKind, r.id, r.data);
      }
      final hers = repo(on: mei);
      expect(await hers.findByCode('nope-nope-nop'), isNull);
      expect(opened, isEmpty, reason: 'a wrong code never makes a room');

      final found = await hers.findByCode('https://x.org/meet/${m.code.toUpperCase()}');
      expect(found?.title, 'Design weekly');
      expect(opened, ['wren-meet-${m.code}']);
      expect(found?.people, ['Aina Rahman']);
    });

    test('An ended meeting keeps its real length and cannot be joined by code', () async {
      final r = repo();
      final m = await r.startInstant('Quick one');
      await r.markEnded(m.id, const Duration(seconds: 20));
      var listed = (await r.watchMeetings().first).single;
      expect(listed.ended, isTrue);
      expect(listed.live, isFalse);
      expect(listed.length, const Duration(minutes: 1), reason: 'never shown as 0 minutes');
      expect(await r.findByCode(m.code), isNull);

      await r.markEnded('not-there', const Duration(minutes: 5));
      await r.remove(m.id);
      expect(await r.watchMeetings().first, isEmpty);
    });

    group('planned for later', () {
      final start = DateTime(2026, 12, 24, 15);

      test('it has its code and its room at once, and nobody is in it', () async {
        final r = repo();
        final m = await r.schedule(title: '  Launch plan ', start: start, length: const Duration(minutes: 45));
        expect(m.title, 'Launch plan');
        expect((m.live, m.ended, m.planned), (false, false, true));
        expect((m.start, m.length), (start, const Duration(minutes: 45)));
        expect(m.code, matches(RegExp(r'^[a-z]{3}-[a-z]{4}-[a-z]{3}$')));
        expect(m.id, m.code);
        expect(opened, ['wren-meet-${m.code}'], reason: 'the room is there before the meeting, so a guest link can be made');
        expect(m.roomId, '!room-of-wren-meet-${m.code}');
        expect(m.guests, isNull);
        expect(m.people, isEmpty, reason: 'I do not list myself');

        final kept = (await store.list(meetingKind)).single;
        expect(kept.data, {'title': 'Launch plan', 'room': m.roomId, 'code': m.code, 'start': start.millisecondsSinceEpoch, 'minutes': 45, 'by': '@aina:x.org', 'live': false, 'ended': false});
        final listed = (await r.watchMeetings().first).single;
        expect((listed.id, listed.title, listed.start, listed.length, listed.planned), (m.id, 'Launch plan', start, const Duration(minutes: 45), true));

        // Half an hour when nothing is said, and a name when none was typed.
        final plain = await r.schedule(title: ' ', start: start);
        expect((plain.title, plain.length), ('Meeting', const Duration(minutes: 30)));
        expect(plain.code, isNot(m.code));
      });

      test('a teammate finds it by its code before it starts, and joins its room', () async {
        final m = await repo().schedule(title: 'Launch plan', start: start);
        opened.clear();
        // Mei's device reads the same records.
        final mei = MemoryRecordStore(me: '@mei:x.org');
        for (final r in await store.list(meetingKind)) {
          await mei.put(meetingKind, r.id, r.data);
        }
        final hers = repo(on: mei);
        final found = await hers.findByCode(' ${m.code.toUpperCase()} ');
        expect((found?.id, found?.title, found?.start, found?.planned), (m.id, 'Launch plan', start, true));
        expect(found?.people, ['Aina Rahman'], reason: 'who planned it');
        expect(opened, ['wren-meet-${m.code}']);
        expect((await hers.watchMeetings().first).single.live, isFalse, reason: 'looking it up does not start it');
      });

      test('its name, start and length can be changed; what is left out stays', () async {
        final r = repo();
        final m = await r.schedule(title: 'Launch plan', start: start);
        await r.setGuests(m.id, GuestLink.fresh('call-room'));
        final link = (await r.watchMeetings().first).single.guests;

        final later = DateTime(2026, 12, 28, 9, 30);
        var now = await r.change(m.id, start: later);
        expect((now?.title, now?.start, now?.length), ('Launch plan', later, const Duration(minutes: 30)));
        now = await r.change(m.id, title: ' Launch review ', length: const Duration(hours: 1));
        expect((now?.title, now?.start, now?.length), ('Launch review', later, const Duration(hours: 1)));
        now = await r.change(m.id, title: '  ');
        expect(now?.title, 'Launch review', reason: 'an empty name changes nothing');

        final listed = (await r.watchMeetings().first).single;
        expect((listed.title, listed.start, listed.length), ('Launch review', later, const Duration(hours: 1)));
        expect((listed.code, listed.roomId, listed.planned), (m.code, m.roomId, true), reason: 'the same meeting, the same code');
        expect(listed.guests, link, reason: 'the guest link that was sent still works');
        expect(opened, hasLength(1), reason: 'no new room');
      });

      test('a meeting that is over, or is not there, cannot be changed', () async {
        final r = repo();
        final m = await r.schedule(title: 'Launch plan', start: start);
        clock = start.add(const Duration(minutes: 40));
        await r.markEnded(m.id, const Duration(minutes: 30));
        expect(await r.change(m.id, start: start.add(const Duration(days: 1))), isNull);
        expect((await r.watchMeetings().first).single.start, start);
        expect(await r.change('not-there', title: 'X'), isNull);
        expect(await store.list(meetingKind), hasLength(1));
      });

      test('joining makes it live for everyone, and the last one out ends it', () async {
        var writes = 0;
        final counted = MemoryRecordStore(me: '@aina:x.org', clock: () => ++writes);
        final r = repo(on: counted);
        final m = await r.schedule(title: 'Launch plan', start: start);
        clock = start.add(const Duration(minutes: 1));
        await r.markLive(m.id);
        var listed = (await r.watchMeetings().first).single;
        expect((listed.live, listed.ended, listed.planned), (true, false, false));
        expect(listed.start, start, reason: 'it keeps the time it was planned for');
        expect((await counted.list(meetingKind)).single.data['live'], isTrue, reason: 'in the shared record, so teammates see it');

        // Already live: nothing is written again.
        final before = writes;
        await r.markLive(m.id);
        await r.markLive('not-there');
        expect(writes, before);

        clock = start.add(const Duration(minutes: 26));
        await r.markEnded(m.id, const Duration(minutes: 25));
        listed = (await r.watchMeetings().first).single;
        expect((listed.live, listed.ended, listed.length), (false, true, const Duration(minutes: 25)));
        expect(await r.findByCode(m.code), isNull, reason: 'over: its code no longer joins');
      });

      test('trying it out before its time does not end it', () async {
        final r = repo();
        final m = await r.schedule(title: 'Launch plan', start: start, length: const Duration(minutes: 45));
        // The day before: join for two minutes to check the camera, then leave.
        clock = start.subtract(const Duration(days: 1));
        await r.markLive(m.id);
        expect((await r.watchMeetings().first).single.live, isTrue);
        await r.markEnded(m.id, const Duration(minutes: 2));
        final listed = (await r.watchMeetings().first).single;
        expect((listed.live, listed.ended, listed.planned), (false, false, true));
        expect(listed.length, const Duration(minutes: 45), reason: 'the planned length stays');
        expect((await r.findByCode(m.code))?.id, m.id, reason: 'the invitation still works');
      });

      test('cancelled: it is gone and its code is unknown', () async {
        final r = repo();
        final m = await r.schedule(title: 'Launch plan', start: start);
        final other = await r.schedule(title: 'Stays', start: start);
        await r.remove(m.id);
        expect((await r.watchMeetings().first).map((x) => x.title), ['Stays']);
        opened.clear();
        expect(await r.findByCode(m.code), isNull);
        expect(opened, isEmpty);
        expect((await r.findByCode(other.code))?.id, other.id);
      });
    });
  });

  test('People in a call show with their team name, never a raw id', () {
    const people = [Person(id: '@mei:team.example', name: 'Mei Tanaka', colorValue: 0)];
    expect(callName('@mei:team.example:DEVICE1', people), 'Mei Tanaka');
    expect(callName('@mei:team.example', people), 'Mei Tanaka');
    expect(callName('@meiko:team.example:DEVICE1', people), 'Meiko', reason: 'a different person whose id starts the same');
    expect(callName('@dan.okafor:localhost:8009:ABC', const []), 'Dan Okafor', reason: 'not in the list yet: a name made from the id');
    expect(callName('caller-123', people), isNull, reason: 'not a team id: the call server\'s own name is used');
  });

  group('Call keys', () {
    String key(String k, [int? madeAt]) => jsonEncode({'key': k, 'ts': ?madeAt});
    final a = 'a' * 43, b = 'b' * 43;

    test('The newest readable key wins; broken ones are skipped', () {
      expect(pickCallKey(const []), isNull);
      expect(pickCallKey([CallKeyEvent(eventId: r'$1', ts: 10, json: key(a)), CallKeyEvent(eventId: r'$2', ts: 20, json: key(b))]), b);
      expect(pickCallKey([CallKeyEvent(eventId: r'$2', ts: 20, json: key(b)), CallKeyEvent(eventId: r'$1', ts: 10, json: key(a))]), b);
      expect(pickCallKey([CallKeyEvent(eventId: r'$1', ts: 10, json: key(a)), CallKeyEvent(eventId: r'$2', ts: 10, json: key(b))]), b, reason: 'same time: the bigger key');
      expect(pickCallKey([CallKeyEvent(eventId: r'$1', ts: 10, json: key(a)), CallKeyEvent(eventId: r'$9', ts: 99, json: 'not json'), CallKeyEvent(eventId: r'$8', ts: 98, json: key('short'))]), a);
      // A key that was handed on later keeps the time it was made, so it does
      // not jump ahead of a key that is really newer.
      expect(pickCallKey([CallKeyEvent(eventId: r'$1', ts: 50, json: key(b, 50)), CallKeyEvent(eventId: r'$2', ts: 900, json: key(a, 10))]), b);
    });

    /// A room on a pretend server.
    late List<CallKeyEvent> saved;
    late StreamController<CallKeyEvent> live;
    late StreamController<int> members;
    late int memberCount;
    var n = 0;

    setUp(() {
      saved = [];
      live = StreamController<CallKeyEvent>.broadcast();
      members = StreamController<int>.broadcast();
      memberCount = 1;
      n = 0;
    });
    tearDown(() async {
      await live.close();
      await members.close();
    });

    void arrive(String json, {int ts = 1000, String sender = ''}) {
      final e = CallKeyEvent(eventId: '\$in${++n}', ts: ts, json: json, sender: sender);
      saved.add(e);
      live.add(e);
    }

    MatrixCallTickets tickets({Duration wait = const Duration(milliseconds: 300), int now = 5000}) => MatrixCallTickets(
          pass: (room) async => (url: 'wss://call.example', token: 'pass-for-$room'),
          loadKeys: (room) async => List.of(saved),
          watchKeys: (room) => live.stream,
          sendKey: (room, json) async => saved.add(CallKeyEvent(eventId: '\$out${++n}', ts: now, json: json)),
          watchMembers: (room) => Stream<int>.multi((c) {
            c.add(memberCount);
            final sub = members.stream.listen(c.add);
            c.onCancel = sub.cancel;
          }),
          clock: () => now,
          waitForKey: wait,
          random: Random(3),
        );

    test('The first person makes a key; the next one reuses it', () async {
      final first = await tickets().ticket('!r');
      expect(first.url, 'wss://call.example');
      expect(first.token, 'pass-for-!r');
      expect(base64Url.decode(first.e2eeKey).length, 32, reason: 'a full 256-bit key');
      expect(saved, hasLength(1));
      expect(jsonDecode(saved.single.json)['ts'], 5000, reason: 'the key says when it was made');

      memberCount = 2;
      final second = await tickets().ticket('!r');
      expect(second.e2eeKey, first.e2eeKey);
      expect(saved, hasLength(1), reason: 'no second key');
    });

    test('Two people starting at the same moment end up with one key', () async {
      // The other person's key lands on the server just before mine is read back.
      final mine = MatrixCallTickets(
        pass: (room) async => (url: 'u', token: 't'),
        loadKeys: (room) async => List.of(saved),
        watchKeys: (room) => live.stream,
        sendKey: (room, json) async => saved.addAll([CallKeyEvent(eventId: r'$mine', ts: 400, json: json), CallKeyEvent(eventId: r'$their', ts: 500, json: key(b, 9000))]),
        watchMembers: (room) => Stream.value(1),
        clock: () => 400,
      );
      expect((await mine.ticket('!r')).e2eeKey, b);
    });

    test('Someone who joined the room late waits a moment and gets the key handed over', () async {
      memberCount = 3; // others are in the room, but their old key cannot be read
      final asking = tickets(wait: const Duration(seconds: 5)).ticket('!r');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      arrive(key(a, 100)); // someone in the call sends it again
      final t = await asking;
      expect(t.e2eeKey, a);
      expect(saved, hasLength(1), reason: 'the late person made no key of their own');
    });

    test('When nobody hands a key over, the late person makes one after the wait', () async {
      memberCount = 3;
      final watch = Stopwatch()..start();
      final t = await tickets(wait: const Duration(milliseconds: 200)).ticket('!r');
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(180));
      expect(base64Url.decode(t.e2eeKey).length, 32);
      expect(saved, hasLength(1));
    });

    test('Alone in the room, nobody is waited for', () async {
      final watch = Stopwatch()..start();
      await tickets(wait: const Duration(seconds: 5)).ticket('!r');
      expect(watch.elapsedMilliseconds, lessThan(1000));
    });

    test('During a call the key is sent again when a person joins the room, and a newer key is taken over', () async {
      final t = await tickets().ticket('!r');
      final later = <String>[];
      final sub = t.laterKeys!.listen((k) => later.add(k.key));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(saved, hasLength(1));

      members.add(2); // someone joins the room
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(saved, hasLength(2), reason: 'the key is sent again for the new person');
      expect(jsonDecode(saved.last.json), jsonDecode(saved.first.json), reason: 'same key, same made-at time');
      members.add(1); // someone leaves: nothing to send
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(saved, hasLength(2));

      arrive(key(a, 100)); // an older key: ignored
      arrive(saved.first.json); // my own key coming back: ignored
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(later, isEmpty);

      arrive(key(b, 9000)); // a newer key: the call switches to it
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(later, [b]);

      members.add(3); // the next new person gets the key that is in use now
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(jsonDecode(saved.last.json)['key'], b);

      await sub.cancel();
      final before = saved.length;
      members.add(4); // the call is over: nothing is sent any more
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(saved, hasLength(before));
    });

    test('A call can get a new key: it is saved in the room and the call switches to it', () async {
      final t = await tickets(now: 5000).ticket('!r');
      expect(t.keyMadeAt, 5000);
      final later = <CallKey>[];
      final sub = t.laterKeys!.listen(later.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await t.changeKey!();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(later, hasLength(1));
      expect(later.single.key, isNot(t.e2eeKey));
      expect(later.single.madeAt, 5001, reason: 'newer than the old key, though the clock stands still');
      expect(pickCallKey(saved), later.single.key, reason: 'the others and whoever comes later use it too');
      arrive(saved.last.json); // it comes back from the server: nothing new
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(later, hasLength(1));
      await sub.cancel();
    });

    /// A pass in the usual form, for the device the call server calls [code].
    String passFor(String code) => 'h.${base64Url.encode(utf8.encode(jsonEncode({'sub': code}))).replaceAll('=', '')}.s';

    test('The pass says which code the call server uses for this device', () {
      expect(callIdentity(passFor('nKbHxk38')), 'nKbHxk38');
      expect(callIdentity('not-a-pass'), isNull);
      expect(callIdentity('a.b.c'), isNull);
    });

    test('Each device says who it is next to the key; names in the call come from that', () async {
      // Mei made the key earlier and said which code is hers.
      saved.add(CallKeyEvent(eventId: r'$m', ts: 100, json: jsonEncode({'key': a, 'ts': 100, 'id': 'code-mei'}), sender: '@mei:team.example'));
      memberCount = 2;
      final t = await MatrixCallTickets(
        me: '@aina:team.example',
        pass: (room) async => (url: 'u', token: passFor('code-aina')),
        loadKeys: (room) async => List.of(saved),
        watchKeys: (room) => live.stream,
        sendKey: (room, json) async => saved.add(CallKeyEvent(eventId: '\$out${++n}', ts: 5000, json: json, sender: '@aina:team.example')),
        watchMembers: (room) => Stream.value(memberCount),
        clock: () => 5000,
      ).ticket('!r');
      expect(t.e2eeKey, a, reason: 'the key stays');
      expect(t.who!.value, {'code-aina': '@aina:team.example', 'code-mei': '@mei:team.example'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(saved, hasLength(2), reason: 'Aina said which code is hers');
      expect(jsonDecode(saved.last.json), {'key': a, 'ts': 100, 'id': 'code-aina'}, reason: 'same key, same made-at time');

      // During the call a third person says who they are.
      final sub = t.laterKeys!.listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      arrive(jsonEncode({'key': a, 'ts': 100, 'id': 'code-dan'}), sender: '@dan:team.example');
      // A claim the chat server does not vouch for is not believed.
      arrive(jsonEncode({'key': a, 'ts': 100, 'id': 'code-x'}));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(t.who!.value['code-dan'], '@dan:team.example');
      expect(t.who!.value.containsKey('code-x'), isFalse);
      await sub.cancel();
    });

    test('A meeting picked from the team list: the person is put in its room first, then gets the pass', () async {
      var tries = 0;
      final entered = <String>[];
      MatrixCallTickets make({required bool isMeeting}) => MatrixCallTickets(
            pass: (room) async {
              if (tries++ == 0) throw const rust.Failure(kind: 'Forbidden', message: 'raw');
              return (url: 'u', token: 't');
            },
            loadKeys: (room) async => List.of(saved),
            watchKeys: (room) => live.stream,
            sendKey: (room, json) async => saved.add(CallKeyEvent(eventId: '\$out${++n}', ts: 1, json: json)),
            watchMembers: (room) => Stream.value(1),
            enterRoom: (room) async {
              entered.add(room);
              return isMeeting;
            },
          );
      expect((await make(isMeeting: true).ticket('!r')).url, 'u');
      expect(entered, ['!r']);

      tries = 0;
      await expectLater(
        make(isMeeting: false).ticket('!chat'),
        throwsA(isA<CallProblem>().having((e) => e.message, 'message', contains('not in this chat'))),
        reason: 'a room that is no meeting: the plain "not in this chat"',
      );
    });

    test('Entering a meeting room goes by the meeting that uses the room', () async {
      final store = MemoryRecordStore(me: '@mei:x.org');
      await store.put(meetingKind, 'abc-defg-hij', {'title': 'Standup', 'room': '!meet', 'code': 'abc-defg-hij'});
      final opened = <String>[];
      Future<String> open(String address, String title) async {
        opened.add('$address | $title');
        return '!meet';
      }

      expect(await enterMeetingRoom(store, '!meet', openRoom: open), isTrue);
      expect(opened, ['wren-meet-abc-defg-hij | Standup']);
      expect(await enterMeetingRoom(store, '!other', openRoom: open), isFalse);
      expect(opened, hasLength(1));
      store.dispose();
    });

    test('A slow read of the saved keys does not hold up the call', () async {
      // Reading the room never comes back. A key that arrives live is still used.
      final stuck = Completer<List<CallKeyEvent>>();
      MatrixCallTickets make() => MatrixCallTickets(
            pass: (room) async => (url: 'u', token: 't'),
            loadKeys: (room) => stuck.future,
            watchKeys: (room) => live.stream,
            sendKey: (room, json) async => saved.add(CallKeyEvent(eventId: '\$out${++n}', ts: 1, json: json)),
            watchMembers: (room) => Stream.value(memberCount),
            historyWait: const Duration(milliseconds: 150),
            waitForKey: const Duration(seconds: 2),
          );
      final watch = Stopwatch()..start();
      final alone = await make().ticket('!r');
      expect(base64Url.decode(alone.e2eeKey).length, 32, reason: 'alone: a new key is made');
      expect(watch.elapsedMilliseconds, lessThan(2000));

      saved.clear();
      memberCount = 2;
      final asking = make().ticket('!r');
      await Future<void>.delayed(const Duration(milliseconds: 250));
      arrive(key(a, 100));
      expect((await asking).e2eeKey, a, reason: 'the key handed over live is taken');
    });

    test('Problems are said in plain words', () async {
      Future<String> why(String kind) async {
        final t = MatrixCallTickets(
          pass: (room) async => throw rust.Failure(kind: kind, message: 'raw'),
          loadKeys: (room) async => const [],
          watchKeys: (room) => const Stream.empty(),
          sendKey: (room, json) async {},
          watchMembers: (room) => Stream.value(1),
        );
        try {
          await t.ticket('!r');
          return 'no problem';
        } on CallProblem catch (e) {
          return e.message;
        }
      }

      expect(await why('CallsNotSetUp'), contains('no calls set up'));
      expect(await why('Forbidden'), contains('not in this chat'));
      expect(await why('Network'), contains('Check your connection'));
    });
  });
}
