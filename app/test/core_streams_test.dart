import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/core_streams.dart';

/// A stream like the ones from the Rust core: its cancel only finishes when
/// the next event comes in. Here that is never.
Stream<int> slowToStop(StreamController<int> events, {void Function()? onStopAsked}) {
  final never = Completer<void>();
  late final StreamController<int> out;
  StreamSubscription<int>? sub;
  out = StreamController<int>(
    onListen: () => sub = events.stream.listen(out.add, onDone: out.close),
    onCancel: () {
      onStopAsked?.call();
      unawaited(sub?.cancel());
      return never.future;
    },
  );
  return out.stream;
}

void main() {
  test('the plain stream shows the problem: "first" never comes back', () async {
    final events = StreamController<int>();
    final first = slowToStop(events).first;
    events.add(7);
    await expectLater(first.timeout(const Duration(milliseconds: 200)), throwsA(isA<TimeoutException>()));
  });

  test('quick: "first" comes back at once, and the core stream is still told to stop', () async {
    final events = StreamController<int>();
    var asked = 0;
    final first = slowToStop(events, onStopAsked: () => asked++).quick.first;
    events.add(7);
    expect(await first.timeout(const Duration(milliseconds: 200)), 7);
    expect(asked, 1);
  });

  test('quick: waiting for a cancel does not hang', () async {
    final events = StreamController<int>();
    final got = <int>[];
    final sub = slowToStop(events).quick.listen(got.add);
    events.add(1);
    events.add(2);
    await Future<void>.delayed(Duration.zero);
    await sub.cancel().timeout(const Duration(milliseconds: 200));
    events.add(3);
    await Future<void>.delayed(Duration.zero);
    expect(got, [1, 2]);
  });

  test('quick: events, errors and the end all pass through', () async {
    final events = StreamController<int>();
    final got = <Object>[];
    final done = Completer<void>();
    events.stream.quick.listen(got.add, onError: (Object e) => got.add('error: $e'), onDone: done.complete);
    events.add(1);
    events.addError('boom');
    events.add(2);
    await events.close();
    await done.future.timeout(const Duration(milliseconds: 200));
    expect(got, [1, 'error: boom', 2]);
  });
}
