import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/guest_door.dart';

/// The guest service, in memory. The test knocks and reads what was said.
class FakeGuestDoor implements GuestDoor {
  final open = <String, bool>{};
  final said = <String>[];
  String? locked;
  int _madeAt = -1;

  /// Every question fails with this while it is set.
  DoorTrouble? trouble;
  var _waiting = <Guest>[];
  int _rev = 1;
  // Made on first use, so it belongs to the test's own clock.
  late var _news = Completer<void>();

  void _changed() {
    _rev++;
    _news.complete();
    _news = Completer<void>();
  }

  void knock(List<Guest> guests) {
    _waiting = [..._waiting, ...guests];
    _changed();
  }

  /// The service was restarted.
  void forget() {
    open.clear();
    locked = null;
    _madeAt = -1;
    _waiting = [];
    _changed();
  }

  void _check() {
    if (trouble case final t?) throw DoorProblem(t);
  }

  DoorView _view(String id) {
    _check();
    if (!open.containsKey(id)) throw const DoorProblem(DoorTrouble.unknown);
    return DoorView(rev: _rev, hasKey: locked != null, waiting: List.of(_waiting));
  }

  @override
  Future<String> room() async {
    _check();
    return 'call-room';
  }

  @override
  String address(String linkId) => 'https://team.example.com/meet/$linkId';

  @override
  Future<DoorView> put(String linkId, {required bool open}) async {
    _check();
    said.add('put $linkId $open');
    this.open[linkId] = open;
    return _view(linkId);
  }

  @override
  Future<DoorView> watch(String linkId, int rev) async {
    _view(linkId);
    if (rev == _rev) await _news.future;
    return _view(linkId);
  }

  @override
  Future<void> setKey(String linkId, {required String locked, required int madeAt}) async {
    _view(linkId);
    if (madeAt <= _madeAt) return;
    _madeAt = madeAt;
    this.locked = locked;
  }

  void _gone(String id) {
    _waiting = [
      for (final g in _waiting)
        if (g.id != id) g,
    ];
    _changed();
  }

  @override
  Future<void> letIn(String linkId, String guestId) async {
    _view(linkId);
    said.add('let in $guestId');
    _gone(guestId);
  }

  @override
  Future<bool> sendAway(String linkId, String guestId) async {
    _view(linkId);
    said.add('send away $guestId');
    final waiting = _waiting.any((g) => g.id == guestId) && !letInByOthers;
    _gone(guestId);
    return !waiting;
  }

  /// Somebody else let the guests in, but my app has not heard of it yet.
  bool letInByOthers = false;

  @override
  Future<void> end(String linkId) async => said.add('end');

  @override
  void close() {}
}

/// A call with a key, moved by hand. I am alone in it at first.
class KeyedSession implements CallSession, KeyedCall {
  KeyedSession(DateTime start)
    : state = ValueNotifier(
        CallSnapshot(
          phase: CallPhase.live,
          startedAt: start,
          encrypted: true,
          participants: const [CallParticipant(id: 'me', name: 'Aina Rahman', isMe: true)],
        ),
      );

  @override
  final ValueNotifier<CallSnapshot> state;
  @override
  final ValueNotifier<CallKey> key = ValueNotifier((key: 'first-key-${'k' * 34}', madeAt: 100));

  void add(CallParticipant p) => state.value = state.value.copyWith(participants: [...state.value.participants, p]);

  @override
  Future<void> changeKey() async => key.value = (key: 'next-key-${key.value.madeAt}-${'k' * 34}', madeAt: key.value.madeAt + 1);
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
  Future<void> leave() async {}
}

class KeyedConnector implements CallConnector {
  KeyedConnector(this.session);
  final KeyedSession session;
  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async => session;
}
