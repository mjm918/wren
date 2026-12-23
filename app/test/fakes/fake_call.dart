import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:wren/features/meetings/call_models.dart';

/// A call with several devices in it, all in this test. What one device
/// sends, the others get, like over the real call server.
class FakeCall {
  FakeCall({DateTime? startedAt}) : startedAt = startedAt ?? DateTime(2026, 12, 7, 11);
  final DateTime startedAt;
  final devices = <FakeDevice>[];

  FakeDevice join(String id, String name, {bool guest = false, bool mic = true, String? personId}) {
    final d = FakeDevice(this, id, name, guest: guest, micOn: mic, personId: personId ?? (guest ? null : '@$id:x'));
    devices.add(d);
    changed();
    return d;
  }

  void changed() {
    for (final d in [...devices]) {
      d.refresh();
    }
  }

  FakeDevice? find(String id) => devices.where((d) => d.id == id).firstOrNull;
}

class FakeDevice implements CallSession {
  FakeDevice(this.call, this.id, this.name, {required this.guest, required this.micOn, this.personId});
  final FakeCall call;
  final String id, name;
  final bool guest;
  final String? personId;
  bool micOn;
  bool left = false;

  /// What this device shows: the id everyone knows, and what it is here.
  final shown = <String, ScreenSource>{};
  final sent = <({String topic, Map<String, dynamic> data, String? to, bool fast})>[];
  final _in = StreamController<CallMessage>.broadcast();
  final heard = <String, void Function(Uint8List)>{};

  /// Draws the picture of a shown screen, by its id. Without it there is no
  /// picture, and the tile shows its sign.
  Widget? Function(String screenId)? drawScreen;

  late final _state = ValueNotifier<CallSnapshot>(_read());

  CallSnapshot _read() => CallSnapshot(
    phase: left ? CallPhase.ended : CallPhase.live,
    startedAt: call.startedAt,
    encrypted: true,
    participants: [
      for (final d in call.devices) CallParticipant(id: d.id, name: d.name, isMe: identical(d, this), guest: d.guest, micOn: d.micOn, personId: d.personId, screenSharing: d.shown.isNotEmpty),
    ],
    screens: [
      for (final d in call.devices)
        for (final e in d.shown.entries) SharedScreen(id: e.key, ownerId: d.id, ownerName: d.name, mine: identical(d, this), guest: d.guest, whole: e.value.whole, aspect: 1.6),
    ],
  );

  void refresh() => _state.value = _read();

  @override
  ValueListenable<CallSnapshot> get state => _state;
  @override
  Stream<CallMessage> get messages => _in.stream;

  @override
  Future<void> send(String topic, Map<String, dynamic> data, {String? to, bool fast = false}) async {
    if (left) return;
    sent.add((topic: topic, data: data, to: to, fast: fast));
    // Through JSON, like the real one.
    final copy = jsonEncode(data);
    for (final d in [...call.devices]) {
      if (identical(d, this) || (to != null && d.id != to)) continue;
      d._in.add(CallMessage(topic: topic, from: id, data: jsonDecode(copy) as Map<String, dynamic>));
    }
  }

  @override
  FutureOr<void> Function()? hear(String participantId, void Function(Uint8List pcm) onSound) {
    heard[participantId] = onSound;
    return () => heard.remove(participantId);
  }

  @override
  Future<void> setMic(bool on) async {
    micOn = on;
    call.changed();
  }

  @override
  Future<void> setCamera(bool on) async {}
  @override
  Future<void> setHandRaised(bool up) async {}
  @override
  Future<List<ScreenSource>> screenSources() async => const [
    ScreenSource(id: '1', name: 'Built-in display', whole: true),
    ScreenSource(id: '7', name: 'Price sheet', whole: false),
  ];
  @override
  Future<void> shareScreens(List<ScreenSource> sources) async {
    for (final s in sources) {
      shown['$id/${s.whole ? 's' : 'w'}${s.id}'] = s;
    }
    call.changed();
  }

  @override
  Future<void> stopSharing([String? screenId]) async {
    screenId == null ? shown.clear() : shown.remove(screenId);
    call.changed();
  }

  @override
  ScreenSource? sourceOf(String screenId) => shown[screenId];
  @override
  Widget? videoFor(String participantId) => null;
  @override
  Widget? videoOfScreen(String screenId) => drawScreen?.call(screenId);

  @override
  Future<void> leave() async {
    if (left) return;
    left = true;
    call.devices.remove(this);
    // The others hear of it a moment later, like over the network.
    scheduleMicrotask(() {
      call.changed();
      refresh();
    });
  }
}

class FakeCallConnector implements CallConnector {
  FakeCallConnector(this.device);
  final FakeDevice device;
  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async => device;
}
