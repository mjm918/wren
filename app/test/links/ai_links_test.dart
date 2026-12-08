import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/links/ai_links.dart';
import 'package:wren/links/contacts_ask.dart';
import 'package:wren/links/places.dart';
import 'package:wren/features/calendar/kit/day.dart';
import 'package:wren/features/calendar/kit/people.dart' show demoPeople;

void main() {
  group('cleaning what the AI writes', () {
    const raw = 'Here you go [1]:\n'
        '**1. Ship** on Thursday [2]\n'
        '- Check the price [12] today\n'
        '* 10 people came\n'
        '2) Done.\n'
        'A [draft] stays, 1.5 too, and a * b.';
    const clean = 'Here you go:\n'
        'Ship on Thursday\n'
        'Check the price today\n'
        '10 people came\n'
        'Done.\n'
        'A [draft] stays, 1.5 too, and a * b.';

    test('source marks, bold marks and list marks go, the words stay', () {
      expect(tidy(raw, lists: true), clean);
      expect(tidy('1. Keep the list [1]'), '1. Keep the list', reason: 'list marks stay unless asked');
    });

    test('no mark ever shows, however the text is cut into pieces', () async {
      for (final size in [1, 2, 3, 5, 7, 1000]) {
        final pieces = [for (var i = 0; i < raw.length; i += size) raw.substring(i, min(i + size, raw.length))];
        final out = await tidyPieces(Stream.fromIterable(pieces), lists: true).toList();
        var shown = '';
        for (final piece in out) {
          shown += piece;
          expect(clean.startsWith(shown), isTrue, reason: 'pieces of $size: "$shown"');
        }
        expect(shown, clean, reason: 'pieces of $size');
        if (size == 1) expect(out.length, greaterThan(20), reason: 'the text still comes in bit by bit');
      }
    });

    test('a problem from the AI is passed on', () {
      expect(tidyPieces(Stream<String>.error(StateError('off'))).toList(), throwsStateError);
    });
  });

  group('reading an answer about people', () {
    test('the first line, the people with why, and the rest', () {
      final a = readPeopleAnswer(
        'Two people know it.\n'
        '1. Mei Tanaka: she drew the pricing page. [Pricing page]\n'
        '2. The numbers were checked twice. [Daniel, 10:33]\n'
        '3. Nobody else comes close.\n'
        '4. Mei also wrote the notes.\n'
        'Start with Mei.',
        sampleTeam,
      );
      expect(a.intro, 'Two people know it.');
      expect(a.found.map((f) => f.person.id), ['mei', 'daniel']);
      expect(a.found.first.why, 'She drew the pricing page.');
      expect(a.found.first.source, 'Pricing page');
      expect(a.found.last.why, 'The numbers were checked twice.', reason: 'the name was only in the source');
      expect(a.closing, 'Nobody else comes close. Mei also wrote the notes. Start with Mei.', reason: 'nothing the AI said is dropped');
    });

    test('an answer with no list is all first line', () {
      final a = readPeopleAnswer('I do not know who that is.', sampleTeam);
      expect(a.intro, 'I do not know who that is.');
      expect(a.found, isEmpty);
      expect(a.closing, isNull);
    });
  });

  group('small words in notes', () {
    test('who a note names', () {
      expect(personNamed('You', demoPeople, me: 'aina'), 'aina');
      expect(personNamed('mei', demoPeople, me: 'aina'), 'mei');
      expect(personNamed('Daniel Okafor', demoPeople, me: 'aina'), 'daniel');
      expect(personNamed('Someone new', demoPeople, me: 'aina'), isNull);
      expect(personNamed('', demoPeople, me: 'aina'), isNull);
    });

    test('which day a note names', () {
      const monday = Day(2026, 12, 7);
      expect(dayNamed('today', monday), monday);
      expect(dayNamed('Tomorrow', monday), const Day(2026, 12, 8));
      expect(dayNamed('Thursday', monday), const Day(2026, 12, 10));
      expect(dayNamed('Mon', monday), monday, reason: 'today counts');
      expect(dayNamed('Sunday', const Day(2026, 12, 9)), const Day(2026, 12, 13));
      expect(dayNamed('soon', monday), isNull);
    });

    test('the notes of a call as one chat message', () {
      expect(
        notesMessage('Pricing review', '11:02 Mei shared the draft.\nThe numbers match.\nTask: Check the yearly price | Mei | today\nTask: Ship it'),
        'Notes from Pricing review\n11:02 Mei shared the draft.\nThe numbers match.\nTo do:\n- Check the yearly price (Mei, today)\n- Ship it',
      );
    });

    test('names in a line', () {
      expect(namesLine(['Mei']), 'Mei');
      expect(namesLine(['Mei', 'Ravi']), 'Mei and Ravi');
      expect(namesLine(['Mei', 'Ravi', 'Daniel']), 'Mei, Ravi and Daniel');
    });
  });
}
