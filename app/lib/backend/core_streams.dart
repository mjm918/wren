import 'dart:async';

/// Streams that come from the Rust core stop slowly: cancelling one only
/// finishes when its next event comes in, which may be never. Dart waits for
/// that in many places (`first`, `firstWhere`, `timeout`, `await for`, and
/// every `await subscription.cancel()`), so a screen or a call could hang on
/// a stream that had nothing more to say.
///
/// [quick] gives the same events from a stream whose cancel returns at once.
/// The core's own stream is still cancelled, just not waited for.
extension QuickCancel<T> on Stream<T> {
  Stream<T> get quick {
    final source = this;
    late final StreamController<T> out;
    StreamSubscription<T>? sub;
    out = StreamController<T>(
      onListen: () {
        sub = source.listen(
          out.add,
          onError: out.addError,
          onDone: () {
            if (!out.isClosed) out.close();
          },
        );
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () {
        final s = sub;
        sub = null;
        if (s != null) {
          unawaited(s.cancel().then<void>((_) {}, onError: (Object _) {}));
        }
      },
    );
    return out.stream;
  }
}
