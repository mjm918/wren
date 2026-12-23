import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_service.dart' show AiProblem;
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/live_captions.dart';

import '../fakes/fake_call.dart';

/// 10 ms of sound, loud or quiet.
Uint8List sound(int level, {int ms = 10}) {
  final out = ByteData(ms * 32);
  for (var i = 0; i < ms * 16; i++) {
    out.setInt16(i * 2, (sin(i / 5) * level).round(), Endian.little);
  }
  return out.buffer.asUint8List();
}

class FakeEars implements Ears {
  final out = StreamController<({String text, bool done})>();
  final heard = BytesBuilder();
  bool closed = false;
  @override
  Stream<({String text, bool done})> get words => out.stream;
  @override
  Future<void> hear(Uint8List pcm) async => heard.add(pcm);
  @override
  void close() => closed = true;
  int get ms => heard.length ~/ 32;
}

void main() {
  group('SpeechGate', () {
    test('silence is never sent, and speech comes with a bit from before it', () {
      final g = SpeechGate();
      for (var i = 0; i < 500; i++) {
        expect(g.add(sound(20)), isEmpty);
      }
      final first = g.add(sound(4000));
      expect(first.length, inInclusiveRange(25, 31), reason: 'about 300 ms from before');
      expect(g.open, isTrue);
    });

    test('the quiet after speech goes along long enough to end the line, then it shuts', () {
      final g = SpeechGate();
      g.add(sound(4000));
      var sent = 0;
      for (var i = 0; i < 1000; i++) {
        sent += g.add(sound(20)).length;
      }
      expect(sent * 10, 2200);
      expect(g.open, isFalse);
    });

    test('a steady fan becomes noise, a voice over it still counts', () {
      final g = SpeechGate();
      var sent = 0;
      for (var i = 0; i < 3000; i++) {
        sent = g.add(sound(400)).length;
      }
      expect(sent, 0, reason: 'the fan is not sent any more');
      expect(g.add(sound(6000)), isNotEmpty);
    });

    test('turning the microphone off sends only the quiet that ends the line', () {
      final g = SpeechGate();
      expect(g.shut(), isEmpty);
      g.add(sound(4000));
      final end = g.shut();
      expect(end.single.every((b) => b == 0), isTrue);
      expect(SpeechGate.msOf(end.single), 2200);
      expect(g.open, isFalse);
    });
  });

  group('CallCaptioner', () {
    late FakeCall call;
    setUp(() => call = FakeCall());

    (CallCaptioner, List<CaptionLine>, List<FakeEars>, ValueNotifier<bool>) captions(FakeDevice d, {bool key = true, bool wants = true, List<bool>? active}) {
      final ears = <FakeEars>[];
      final w = ValueNotifier(wants);
      final c = CallCaptioner(
        session: d,
        wants: w,
        onActive: active?.add,
        openEars: key
            ? () async {
                final e = FakeEars();
                ears.add(e);
                return e;
              }
            : null,
      );
      final lines = <CaptionLine>[];
      c.lines.listen(lines.add, onError: (Object _) {});
      return (c, lines, ears, w);
    }

    void talk(FakeDevice at, String who, {int ms = 600}) {
      for (var i = 0; i < ms ~/ 10; i++) {
        at.heard[who]!(sound(4000));
      }
    }

    testWidgets('each device writes down its own person, and everybody reads it', (t) async {
      final mei = call.join('mei', 'Mei Tanaka'), dan = call.join('dan', 'Daniel Okafor');
      final (a, meiReads, meiEars, _) = captions(mei);
      final (b, danReads, danEars, _) = captions(dan);
      await t.pump(const Duration(seconds: 5));
      expect(mei.heard.keys, ['mei']);
      expect(dan.heard.keys, ['dan'], reason: 'nobody is listened to twice');

      talk(mei, 'mei');
      await t.pump();
      expect(meiEars.single.ms, 600);
      expect(danEars, isEmpty);
      meiEars.single.out.add((text: 'Hello', done: false));
      await t.pump();
      expect(danReads.single.text, 'Hello');
      expect(danReads.single.speakerName, 'Mei Tanaka');
      expect(danReads.single.done, isFalse);
      meiEars.single.out.add((text: 'Hello all.', done: true));
      await t.pump();
      expect(danReads.last.done, isTrue);
      expect(danReads.last.text, 'Hello all.');
      expect(meiReads.last.text, 'Hello all.');
      a.close();
      b.close();
      expect(meiEars.single.closed, isTrue);
      expect(mei.heard, isEmpty);
    });

    testWidgets('one device does it for a guest and for a teammate without a key', (t) async {
      final a = call.join('a', 'Aina'), b = call.join('b', 'Ben'), c = call.join('c', 'Cai');
      final guest = call.join('guest-1', 'Sam', guest: true);
      final (ca, _, earsA, _) = captions(a);
      final (cb, readsB, _, _) = captions(b);
      final (cc, _, _, _) = captions(c, key: false);
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      expect(a.heard.keys.toSet(), {'a', 'c', 'guest-1'});
      expect(b.heard.keys, ['b']);
      expect(c.heard, isEmpty);

      talk(a, 'guest-1');
      await t.pump();
      earsA.single.out.add((text: 'Hi, Sam here.', done: true));
      await t.pump();
      expect(readsB.single.speakerName, 'Sam');

      // When that device goes, the next one takes over.
      ca.close();
      await a.leave();
      await t.pump(const Duration(seconds: 5));
      expect(b.heard.keys.toSet(), {'b', 'c', 'guest-1'});
      cb.close();
      cc.close();
      await guest.leave();
    });

    testWidgets('nothing is listened to while nobody wants it, and a closed microphone never', (t) async {
      final a = call.join('a', 'Aina'), b = call.join('b', 'Ben');
      final active = <bool>[];
      final (ca, _, earsA, wantsA) = captions(a, wants: false, active: active);
      final (cb, _, _, wantsB) = captions(b, wants: false);
      await t.pump(const Duration(seconds: 5));
      expect(a.heard, isEmpty);
      expect(active, isEmpty);

      // One person turns them on: now everybody is written down.
      wantsB.value = true;
      await t.pump();
      expect(a.heard.keys, ['a']);
      expect(active, [true]);

      talk(a, 'a');
      await t.pump();
      final before = earsA.single.ms;
      await a.setMic(false);
      await t.pump();
      expect(a.heard, isEmpty, reason: 'off means off');
      expect(earsA.single.ms, before + 2200, reason: 'only quiet, to end the line');
      await a.setMic(true);
      await t.pump();
      expect(a.heard.keys, ['a']);

      wantsB.value = false;
      await t.pump();
      expect(a.heard, isEmpty);
      expect(active, [true, false]);
      wantsA.value = true;
      await t.pump();
      expect(a.heard.keys, ['a']);
      ca.close();
      cb.close();
    });

    testWidgets('guests cannot write captions, and nobody but the helper can for others', (t) async {
      final a = call.join('a', 'Aina'), b = call.join('b', 'Ben');
      final guest = call.join('guest-1', 'Sam', guest: true);
      final (ca, reads, _, _) = captions(a);
      await t.pump();
      Map<String, dynamic> line(String id, {String? who}) => {'id': id, 'text': 'I agree to pay.', 'done': true, 'at': 1, 'who': ?who};
      await guest.send('caption', line('1'));
      await b.send('caption', line('2', who: 'a'));
      await b.send('caption', line('3', who: 'nobody'));
      await b.send('caption', {'id': 4, 'text': 7});
      await t.pump();
      expect(reads, isEmpty);
      await b.send('caption', line('5'));
      await b.send('caption', line('5'));
      await t.pump();
      expect(reads.single.speakerName, 'Ben');
      ca.close();
    });

    testWidgets('a problem is told once, and it tries again only after a while', (t) async {
      final a = call.join('a', 'Aina');
      var tries = 0;
      final c = CallCaptioner(session: a, wants: ValueNotifier(true), openEars: () async {
        tries++;
        throw const AiProblem('ElevenLabs said the key is wrong.');
      });
      final problems = <Object>[];
      c.lines.listen((_) {}, onError: problems.add);
      await t.pump();
      talk(a, 'a', ms: 3000);
      await t.pump();
      expect(tries, 1);
      expect('${problems.single}', 'ElevenLabs said the key is wrong.');
      talk(a, 'a', ms: 3000);
      await t.pump();
      expect(tries, 1, reason: 'not again at once');
      c.close();
    });

    testWidgets('a line the service never finished still counts', (t) async {
      final a = call.join('a', 'Aina');
      final (c, reads, ears, _) = captions(a);
      await t.pump();
      talk(a, 'a');
      await t.pump();
      ears.single.out.add((text: 'We ship on', done: false));
      await t.pump();
      for (var i = 0; i < 300; i++) {
        a.heard['a']!(sound(10));
      }
      await t.pump(const Duration(seconds: 6));
      expect(reads.last.done, isTrue);
      expect(reads.last.text, 'We ship on');
      expect(ears.single.closed, isTrue, reason: 'the next words start fresh');
      c.close();
    });
  });

  group('LiveCallAi', () {
    testWidgets('finished lines are translated in order, and stay as they are when that fails', (t) async {
      final call = FakeCall();
      final a = call.join('a', 'Aina'), b = call.join('b', 'Ben');
      final waiting = <String, Completer<String>>{};
      String? language = 'Spanish';
      final ai = LiveCallAi(wants: ValueNotifier(true), language: () => language, translate: (text, to) => (waiting[text] = Completer()).future);
      final reads = <String>[];
      final sub = ai.captions(a).listen((l) => reads.add(l.text));
      await t.pump();
      Future<void> say(String id, String text) => b.send('caption', {'id': id, 'text': text, 'done': true, 'at': 1});
      await say('1', 'one');
      await say('2', 'two');
      await t.pump();
      waiting['two']!.complete('dos');
      await t.pump();
      expect(reads, isEmpty, reason: 'one comes first');
      waiting['one']!.complete('uno');
      await t.pump();
      expect(reads, ['uno', 'dos']);
      await say('3', 'three');
      await t.pump();
      waiting['three']!.completeError(StateError('no'));
      await t.pump();
      expect(reads.last, 'three');
      language = null;
      await say('4', 'four');
      await t.pump();
      expect(reads.last, 'four');
      expect(waiting.keys, isNot(contains('four')));
      unawaited(sub.cancel());
    });

    test('notes are read back as notes and action items', () {
      final text = callNotesText(
        summary: 'Mei shared the draft.\nThe numbers match.',
        decisions: ['Ship on\nThursday'],
        tasks: [(title: 'Check the | price', who: 'Mei', due: 'today'), (title: 'Tell sales', who: null, due: null)],
      );
      final n = CallNotes.parse(text);
      expect(n.notes.map((x) => x.text), ['Mei shared the draft.', 'The numbers match.', 'Decided: Ship on Thursday']);
      expect(n.tasks, const [CallActionItem(title: 'Check the price', who: 'Mei', when: 'today'), CallActionItem(title: 'Tell sales')]);
    });
  });
}
