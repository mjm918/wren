import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wren/features/meetings/guest_door.dart';
import 'package:wren/features/meetings/guest_link.dart';

void main() {
  // The same sample is in server/guests/web/src/lock.test.ts. If one side
  // changes how it locks, that side's test fails.
  const link = GuestLink(id: 'Zm9vYmFyLXdyZW4tbGluaw', secret: 'AAECAwQFBgcICQoLDA0ODw');
  const locked = 'K-RnTsmEUg2UczSFJ6Dth59wHcjKvJGSdya01cItgB7s0UW1Sd5wMqYICPIPlAAFpm7ENUIhhWAXN2lwFx39wGvmraCghC1L94XHFgyvu_bcHu56-BE6ezBhAcpeF_1fhskBwNYBw_bo';
  const key = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFG=';

  group('The guest link', () {
    test('The app and the browser lock the same way', () {
      expect(unlockForGuests(link, locked), (key: key, title: 'Launch plan, süß'));
      final mine = lockForGuests(link, key: key, title: 'Launch plan, süß');
      expect(mine, isNot(locked), reason: 'random every time');
      expect(mine.length, locked.length);
      expect(unlockForGuests(link, mine), (key: key, title: 'Launch plan, süß'));
    });

    test('A lock does not open for another link or secret', () {
      expect(() => unlockForGuests(GuestLink(id: 'another-link-aaaaaaaaa', secret: link.secret), locked), throwsA(anything));
      expect(() => unlockForGuests(GuestLink(id: link.id, secret: GuestLink.fresh('room-1').secret), locked), throwsA(anything));
    });

    test('A new link is long and random, and is kept with the meeting', () {
      final a = GuestLink.fresh('room-1'), b = GuestLink.fresh('room-1');
      expect(a, isNot(b));
      expect(a.id, matches(RegExp(r'^[A-Za-z0-9_-]{32}$')));
      expect(a.secret, matches(RegExp(r'^[A-Za-z0-9_-]{22}$')));
      expect(GuestLink.fromData(jsonDecode(jsonEncode(a.turned(on: false).toData()))), a.turned(on: false));
      expect(GuestLink.fromData(null), isNull);
      expect(GuestLink.fromData({'id': 'x'}), isNull);
      expect('$a', isNot(contains(a.secret)), reason: 'the secret stays out of logs');
    });

    test('The id says which call it is for, the same way the server checks it', () {
      final random = [for (var i = 0; i < 16; i++) i];
      // The same sample is in server/guests/src/doors.rs.
      expect(GuestLink.idFor(random, 'room-1'), 'AAECAwQFBgcICQoLDA0OD8NhL8qwTn2L');
      expect(GuestLink.idFor(random, 'room-2'), isNot(GuestLink.idFor(random, 'room-1')));
    });

    test('A pasted guest link is recognised', () {
      expect(GuestLink.idIn(' https://team.example.com/meet/${link.id}#${link.secret}\n'), link.id);
      expect(GuestLink.idIn('https://team.example.com/meet/${link.id}'), link.id);
      expect(GuestLink.idIn('abc-defg-hij'), isNull);
    });
  });

  group("The team server's guest service", () {
    String pass(int seconds) => 'h.${base64Url.encode(utf8.encode(jsonEncode({'exp': seconds}))).replaceAll('=', '')}.s';
    final now = DateTime.fromMillisecondsSinceEpoch(1000000 * 1000);
    http.Response json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

    HttpGuestDoor door(Future<http.Response> Function(http.Request) answer, {Future<String> Function()? getPass}) =>
        HttpGuestDoor(base: 'https://team.example.com/meet/', pass: getPass ?? () async => pass(1003600), client: MockClient(answer), now: () => now);

    test('The app shows its own call pass and reads who waits', () async {
      final asked = <http.Request>[];
      final d = door((r) async {
        asked.add(r);
        return json({
          'rev': 3,
          'open': true,
          'has_key': true,
          'waiting': [
            {'id': 'g1', 'name': 'Zoë'},
          ],
          'guests': <Object>[],
        });
      });
      final view = await d.watch('link', 2);
      expect('${asked.single.url}', 'https://team.example.com/meet/api/host/link?rev=2');
      expect(asked.single.headers['Authorization'], 'Bearer ${pass(1003600)}');
      expect(asked.single.followRedirects, isFalse, reason: 'the pass never goes to another server');
      expect((view.rev, view.hasKey), (3, true));
      expect(view.waiting, const [Guest(id: 'g1', name: 'Zoë')]);
      expect(d.address('link'), 'https://team.example.com/meet/link');
    });

    test('A pass is used until shortly before it ends', () async {
      var taken = 0;
      final ends = [1000000 + 200, 1000000 + 3600];
      final d = door((r) async => json({'rev': 1, 'has_key': true}), getPass: () async => pass(ends[taken++]));
      await d.watch('link', 0);
      await d.watch('link', 0);
      await d.watch('link', 0);
      expect(taken, 2, reason: 'the first ends in under five minutes, the second is kept');
    });

    test('The room of the call is read from the pass', () async {
      final token =
          'h.${base64Url.encode(utf8.encode(jsonEncode({
            'exp': 1003600,
            'video': {'room': 'hashed-room'},
          }))).replaceAll('=', '')}.s';
      expect(await door((_) async => fail('nothing to ask'), getPass: () async => token).room(), 'hashed-room');
      await expectLater(door((_) async => fail('nothing to ask'), getPass: () async => 'nonsense').room(), throwsA(isA<DoorProblem>()));
    });

    test('The server says whether someone sent away knew the key', () async {
      expect(await door((_) async => json({'was_in': false})).sendAway('link', 'g1'), isFalse);
      expect(await door((_) async => json({'was_in': true})).sendAway('link', 'g1'), isTrue);
    });

    test('Troubles are told apart', () async {
      Future<DoorTrouble?> trouble(http.Response? reply) async {
        try {
          await door((_) async => reply ?? (throw http.ClientException('offline'))).put('link', open: true);
          return null;
        } on DoorProblem catch (e) {
          return e.trouble;
        }
      }

      // A server without guest links answers every address with this text.
      expect(await trouble(http.Response('This is a Wren team server.', 200, headers: {'content-type': 'text/plain'})), DoorTrouble.notThere);
      expect(await trouble(http.Response('', 404)), DoorTrouble.notThere);
      expect(await trouble(json({'error': 'NotFound'}, 404)), DoorTrouble.unknown);
      expect(await trouble(json({'error': 'Full'}, 429)), DoorTrouble.other);
      expect(await trouble(http.Response('Bad gateway', 502)), DoorTrouble.other, reason: 'the service is being restarted');
      expect(await trouble(null), DoorTrouble.other);
    });

    test('A refused pass is not used again', () async {
      var taken = 0;
      final d = door((r) async => taken == 1 ? json({'error': 'NoPass'}, 401) : json({'rev': 1, 'has_key': true}), getPass: () async => pass(1003600 + taken++));
      await expectLater(d.watch('link', 0), throwsA(isA<DoorProblem>()));
      expect((await d.watch('link', 0)).rev, 1);
      expect(taken, 2);
    });
  });
}
