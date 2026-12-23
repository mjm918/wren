import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/meetings/call_wire.dart';

/// Messages made once by the real code on each side and then kept. The guest
/// page's own test (wire.test.ts next to them) opens the app's.
final _samples =
    jsonDecode(
          File('../server/guests/web/src/wire.samples.json').readAsStringSync(),
        )
        as Map<String, dynamic>;

typedef _Sample = ({
  String from,
  String topic,
  Map<String, dynamic> data,
  List<Uint8List> pieces,
});

List<_Sample> _of(String side) => [
  for (final s in (_samples[side] as List).cast<Map<String, dynamic>>())
    (
      from: s['from'] as String,
      topic: s['topic'] as String,
      data: s['data'] as Map<String, dynamic>,
      pieces: [for (final p in s['pieces'] as List) base64Decode(p as String)],
    ),
];

void main() {
  final secret = _samples['secret'] as String;
  const me = '@mei:wren.test:PHONE';

  List<(String, Map<String, dynamic>)> take(
    CallWire wire,
    String from,
    Iterable<List<int>> pieces,
  ) => [for (final p in pieces) ?wire.open(from, p)];

  test('opens what the guest page locked, in one piece and in more', () {
    final all = _of('fromPage');
    expect([for (final s in all) s.pieces.length], [1, 2]);
    for (final s in all) {
      final got = take(CallWire(secret), s.from, s.pieces).single;
      expect(got.$1, s.topic);
      expect(got.$2, s.data);
    }
  });

  test('opens its own, with the pieces in any order', () {
    for (final s in _of('fromApp')) {
      expect(
        take(CallWire(secret), s.from, s.pieces.reversed).single.$2,
        s.data,
      );
    }
    final pieces = CallWire(
      secret,
    ).lock(me, 'chat', {'text': 'x' * (3 * CallWire.maxPiece)});
    expect(pieces, hasLength(4));
    expect(take(CallWire(secret), me, pieces), hasLength(1));
  });

  test(
    'drops what is not from the call or not from them, and takes each once',
    () {
      final s = _of('fromPage').first;
      final piece = s.pieces.single;
      final wire = CallWire(secret);
      expect(CallWire('another secret').open(s.from, piece), isNull);
      expect(wire.open('guest:Ann-2', piece), isNull);
      expect(wire.open(s.from, Uint8List.fromList(piece)..[40] ^= 1), isNull);
      for (final bad in [
        <int>[],
        piece.sublist(0, 13),
        piece.sublist(0, 30),
        [2, ...piece.skip(1)],
      ]) {
        expect(wire.open(s.from, bad), isNull);
      }
      // None of that spoils the real one.
      expect(take(wire, s.from, [piece, piece]), hasLength(1));
    },
  );

  test('drops a message that is too large, or says it has too many pieces', () {
    final wire = CallWire(secret);
    for (final (i, count) in [(0, 0), (2, 2), (0, 351), (0, 65535)]) {
      expect(
        wire.open(me, [
          1,
          1,
          2,
          3,
          4,
          5,
          6,
          7,
          8,
          i >> 8,
          i & 255,
          count >> 8,
          count & 255,
          9,
        ]),
        isNull,
      );
    }
    expect(
      () => wire.lock(me, 'board', {'text': 'x' * CallWire.maxMessage}),
      throwsFormatException,
    );
  });

  test('a message can cross a key change, but not two', () {
    final wire = CallWire(secret);
    final old = [
      for (final n in [1, 2]) CallWire(secret).lock(me, 'chat', {'n': n}),
    ];
    wire
      ..newSecret('second')
      ..newSecret('second');
    expect(take(wire, me, old[0]).single.$2, {'n': 1});
    expect(
      take(CallWire('second'), me, wire.lock(me, 'chat', {'n': 3})),
      hasLength(1),
    );
    wire.newSecret('third');
    expect(take(wire, me, old[1]), isEmpty);
  });
}
