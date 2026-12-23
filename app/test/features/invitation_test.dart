import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/meetings/invitation.dart';

const link = 'https://team.example.com/meet/k3x9-a1b2#s3cr3t';

String text({
  String from = 'Mei Tan',
  String title = 'Launch plan',
  DateTime? start,
  Duration length = const Duration(minutes: 30),
  String? link = link,
  bool live = false,
  Duration offset = const Duration(hours: 8),
  String zoneName = '+08',
}) => invitationText(from: from, title: title, code: 'abc-defg-hjk', start: start ?? DateTime(2026, 12, 24, 15), length: length, link: link, live: live, offset: offset, zoneName: zoneName);

void main() {
  test('The whole message: who, what, when, the time zone, and how to get in', () {
    expect(
      text(),
      'Mei Tan invites you to a meeting.\n'
      '\n'
      'Launch plan\n'
      'Thursday, 24 December 2026\n'
      '15:00 to 15:30, GMT+8\n'
      '\n'
      'Join in a browser, no app needed:\n'
      'https://team.example.com/meet/k3x9-a1b2#s3cr3t\n'
      'Open the link at the time of the meeting, type your name and press "Ask to join". Someone in the meeting lets you in.\n'
      '\n'
      'Have the Wren app? Open Meetings, then paste the link or type this code under "Join with a code":\n'
      'abc-defg-hjk',
    );
  });

  test('The link stands alone on its line, so a chat or mail app makes all of it clickable', () {
    final lines = text().split('\n');
    expect(lines, contains(link));
    expect(lines.last, 'abc-defg-hjk');
  });

  group('The time zone is how far the clock is from GMT', () {
    test('ahead of GMT', () {
      expect(zoneWords(const Duration(hours: 8)), 'GMT+8');
      expect(text(), contains('15:00 to 15:30, GMT+8\n'));
    });

    test('behind GMT', () {
      expect(zoneWords(const Duration(hours: -3)), 'GMT-3');
      expect(text(offset: const Duration(hours: -3), zoneName: '-03'), contains('15:00 to 15:30, GMT-3\n'));
    });

    test('with half and quarter hours', () {
      expect(zoneWords(const Duration(hours: 5, minutes: 30)), 'GMT+5:30');
      expect(zoneWords(const Duration(hours: 5, minutes: 45)), 'GMT+5:45');
      expect(zoneWords(const Duration(hours: -9, minutes: -30)), 'GMT-9:30');
      expect(zoneWords(const Duration(minutes: -30)), 'GMT-0:30');
      expect(text(offset: const Duration(hours: 5, minutes: 30), zoneName: 'IST'), contains('15:00 to 15:30, GMT+5:30 (IST)\n'));
    });

    test('on GMT itself', () {
      expect(zoneWords(Duration.zero), 'GMT');
      expect(text(offset: Duration.zero, zoneName: 'GMT'), contains('15:00 to 15:30, GMT\n'));
      expect(text(offset: Duration.zero, zoneName: 'UTC'), contains('15:00 to 15:30, GMT\n'));
    });

    test('the zone\'s name follows only when it is a real name', () {
      expect(zoneWords(const Duration(hours: 1), 'CET'), 'GMT+1 (CET)');
      expect(zoneWords(const Duration(hours: -5), 'Eastern Standard Time'), 'GMT-5 (Eastern Standard Time)');
      // What macOS gives for many zones: numbers only.
      expect(zoneWords(const Duration(hours: 8), '+08'), 'GMT+8');
      expect(zoneWords(const Duration(hours: 5, minutes: 30), '+0530'), 'GMT+5:30');
      expect(zoneWords(const Duration(hours: 8), ''), 'GMT+8');
      // A name that only says the same again.
      expect(zoneWords(const Duration(hours: 8), 'GMT+8'), 'GMT+8');
      expect(zoneWords(const Duration(hours: 8), 'UTC+08:00'), 'GMT+8');
      expect(zoneWords(Duration.zero, 'Z'), 'GMT');
    });

    test('it comes from the start time itself when nothing else is said', () {
      final start = DateTime(2026, 12, 24, 15);
      final made = invitationText(from: 'Mei Tan', title: 'Launch plan', code: 'abc-defg-hjk', start: start);
      expect(made, contains('15:00 to 15:30, ${zoneWords(start.timeZoneOffset, start.timeZoneName)}\n'));
      // A time given in GMT says GMT, whatever the computer is set to.
      expect(invitationText(from: '', title: 'Launch plan', code: 'abc-defg-hjk', start: DateTime.utc(2026, 12, 24, 15)), contains('15:00 to 15:30, GMT\n'));
    });
  });

  group('When', () {
    test('a meeting that ends on another day names both days', () {
      final made = text(start: DateTime(2026, 12, 24, 23, 30), length: const Duration(hours: 1));
      expect(made, contains('Launch plan\nThursday, 24 December 2026, 23:30\nto Friday, 25 December 2026, 00:30, GMT+8\n'));
    });

    test('one that ends at midnight sharp too, and so does one over New Year', () {
      expect(text(start: DateTime(2026, 12, 24, 23), length: const Duration(hours: 1)), contains('Thursday, 24 December 2026, 23:00\nto Friday, 25 December 2026, 00:00, GMT+8\n'));
      expect(text(start: DateTime(2026, 12, 31, 23, 45)), contains('Thursday, 31 December 2026, 23:45\nto Friday, 1 January 2027, 00:15, GMT+8\n'));
    });

    test('hours and minutes always have two digits', () {
      expect(text(start: DateTime(2026, 12, 7, 9, 5), length: const Duration(minutes: 45)), contains('Monday, 7 December 2026\n09:05 to 09:50, GMT+8\n'));
    });

    test('a meeting with no length names only its start', () {
      expect(text(length: Duration.zero), contains('Thursday, 24 December 2026\n15:00, GMT+8\n'));
    });

    test('the clock of the person who invites is written as it is, in any zone', () {
      // The same wall clock time in GMT: only the zone changes.
      final made = text(start: DateTime.utc(2026, 12, 24, 15), offset: Duration.zero, zoneName: 'UTC');
      expect(made, contains('Thursday, 24 December 2026\n15:00 to 15:30, GMT\n'));
    });

    test('a meeting that is on now says so, and names no day or time', () {
      expect(
        text(live: true),
        'Mei Tan invites you to a meeting.\n'
        '\n'
        'Launch plan\n'
        'The meeting is on now.\n'
        '\n'
        'Join in a browser, no app needed:\n'
        'https://team.example.com/meet/k3x9-a1b2#s3cr3t\n'
        'Open the link, type your name and press "Ask to join". Someone in the meeting lets you in.\n'
        '\n'
        'Have the Wren app? Open Meetings, then paste the link or type this code under "Join with a code":\n'
        'abc-defg-hjk',
      );
      expect(text(live: true), isNot(contains('GMT')));
      expect(text(live: true), isNot(contains('December')));
    });
  });

  group('Without a guest link', () {
    test('the browser part is left out; the code and how to use it stay', () {
      expect(
        text(link: null),
        'Mei Tan invites you to a meeting.\n'
        '\n'
        'Launch plan\n'
        'Thursday, 24 December 2026\n'
        '15:00 to 15:30, GMT+8\n'
        '\n'
        'Join in the Wren app: open Meetings, then type this code under "Join with a code":\n'
        'abc-defg-hjk',
      );
      expect(text(link: ''), text(link: null));
    });

    test('and for a meeting that is on now', () {
      expect(
        text(link: null, live: true),
        'Mei Tan invites you to a meeting.\n'
        '\n'
        'Launch plan\n'
        'The meeting is on now.\n'
        '\n'
        'Join in the Wren app: open Meetings, then type this code under "Join with a code":\n'
        'abc-defg-hjk',
      );
    });
  });

  test('Names are tidied, and a missing one is no hole in the text', () {
    expect(text(from: '  Mei Tan '), startsWith('Mei Tan invites you to a meeting.\n\nLaunch plan\n'));
    expect(text(from: ''), startsWith('You are invited to a meeting.\n\nLaunch plan\n'));
    expect(text(title: '  '), startsWith('Mei Tan invites you to a meeting.\n\nMeeting\n'));
  });

  test('The buttons it names are the ones on the guest page and in the app', () {
    expect(text(), contains('press "Ask to join"'));
    expect(text(), contains('under "Join with a code"'));
    // The real screens, so the words cannot drift apart unseen.
    expect(File('lib/features/meetings/meetings_home.dart').readAsStringSync(), contains("title: 'Join with a code'"));
    final guestPage = File('../server/guests/web/src/App.tsx');
    if (guestPage.existsSync()) expect(guestPage.readAsStringSync(), contains("'Ask to join'"));
  });
}
