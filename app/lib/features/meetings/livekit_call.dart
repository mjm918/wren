import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
// The package has its own ConnectionState and TimeoutException, so it gets a prefix.
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;

import 'call_models.dart';
import 'call_wire.dart';
import 'guest_door.dart';
import 'recording/call_recorder.dart' show RecordableCall;
import '../../platform/platform_info.dart' as os;

/// Real calls over a LiveKit server.
///
/// Sound and picture are encrypted on this device with the shared key from
/// the ticket before they leave, so the call server only passes on data it
/// cannot read.
///
/// Not run inside `flutter test`: it needs the native call plugin.
class LiveKitCallConnector implements CallConnector {
  /// [now] is the app clock, so the call time can be tested like the rest.
  LiveKitCallConnector(this.tickets, {required DateTime Function() now, this.nameOf}) : _now = now;

  /// The team's name for a person, by their id. The call server only knows
  /// devices by a code; the ticket says which person each code belongs to.
  final String? Function(String personId)? nameOf;

  final CallTicketSource tickets;

  final DateTime Function() _now;

  static const _cannotJoin = 'Could not join the call. Check your connection.';

  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async {
    // Joining never hangs for good: each step has a time limit, and running
    // out of it is told like any other connection problem.
    final watch = Stopwatch()..start();
    void note(String step) {
      assert(() {
        debugPrint('call join: $step after ${watch.elapsedMilliseconds} ms');
        return true;
      }());
    }

    final CallTicket ticket;
    try {
      ticket = await tickets.ticket(target.roomId).timeout(const Duration(seconds: 40));
      note('got the pass and the key');
    } on CallProblem {
      rethrow;
    } on Object catch (e) {
      note('no pass (${e.runtimeType})');
      throw const CallProblem(_cannotJoin);
    }

    lk.Room? room;
    final key = ValueNotifier<CallKey>((key: ticket.e2eeKey, madeAt: ticket.keyMadeAt));
    StreamSubscription<CallKey>? keySub;
    try {
      final keys = await lk.BaseKeyProvider.create();
      await keys.setSharedKey(ticket.e2eeKey);
      room = lk.Room(
        roomOptions: lk.RoomOptions(adaptiveStream: true, dynacast: true, encryption: lk.E2EEOptions(keyProvider: keys)),
      );
      note('encryption is ready');
      await room.connect(ticket.url, ticket.token).timeout(const Duration(seconds: 30));
      note('connected');
      // The room may get a newer secret while the call is on: switch to it.
      keySub = ticket.laterKeys?.listen((newer) {
        unawaited(keys.setSharedKey(newer.key));
        key.value = newer;
      }, onError: (Object _) {});
    } on Object catch (e) {
      note('could not connect (${e.runtimeType})');
      await keySub?.cancel();
      // Not waited for: a room that never connected may also never close.
      unawaited(room?.dispose().then<void>((_) {}, onError: (Object _) {}));
      throw CallProblem(_why(e));
    }

    final session = LiveKitCallSession._(room, _now(), key, ticket.changeKey, keySub, nameOf, ticket.who);
    // Turned on after joining, so a missing permission does not stop the call.
    if (mic) await session.setMic(true);
    if (camera) await session.setCamera(true);
    return session;
  }

  static String _why(Object e) {
    if (e is lk.LiveKitE2EEException) return 'Could not join the call. This device cannot encrypt calls.';
    if (e is lk.ConnectException && (e.statusCode == 401 || e.statusCode == 403)) {
      return 'Could not join the call. You are not allowed into this meeting.';
    }
    return _cannotJoin;
  }
}

class LiveKitCallSession implements CallSession, KeyedCall, RecordableCall {
  LiveKitCallSession._(this._room, this._startedAt, this.key, this._changeKey, [this._keySub, this._nameOf, this._who]) : _wire = CallWire(key.value.key) {
    key.addListener(_newKey);
    _state = ValueNotifier(_read());
    _earlyOver = Timer(const Duration(seconds: 30), () => _early = null);
    _room.addListener(_sync);
    _who?.addListener(_sync);
    _events = _room.createListener()
      ..on<lk.RoomEvent>((e) {
        if (e is lk.RoomDisconnectedEvent) {
          _over = true;
          _endedWhy = _whyEnded(e.reason);
        }
        if (e is lk.ReconnectingEvent || e is lk.RoomAttemptReconnectEvent) _away = true;
        if (e is lk.RoomReconnectedEvent) _away = false;
        if (e is lk.DataReceivedEvent && e.topic == _handTopic) _hands[e.participantIdentity] = _handIn(e.data);
        if (e is lk.DataReceivedEvent && e.topic == wireTopic) _take(e.participantIdentity, e.data);
        if (e is lk.DataReceivedEvent && e.topic == _whoTopic) unawaited(_sayName(e.participantIdentity).catchError((Object _) {}));
        if (e is lk.ParticipantDisconnectedEvent) _hands.remove(e.participant.identity);
        // Someone new does not know my hand is up: say it again.
        if (e is lk.ParticipantConnectedEvent && _myHand) unawaited(_sayHand().catchError((Object _) {}));
        _sync();
      });
  }

  /// Raised hands go from device to device as small notes in the call. (The
  /// team server's passes do not let a device change its own call profile.)
  static const _handTopic = 'wren.hand';
  final _hands = <String, bool>{};
  bool _myHand = false;

  /// Locked messages, see [CallWire].
  static const wireTopic = 'wren.wire';
  final CallWire _wire;
  late final Timer _earlyOver;
  final _messages = StreamController<CallMessage>.broadcast();

  void _newKey() => _wire.newSecret(key.value.key);

  void _take(String from, List<int> piece) {
    if (from.isEmpty || _closed) return;
    if (_wire.open(from, piece) case (final topic, final data)?) {
      // The library hands locked messages to everyone, so each device looks
      // for itself who a message is for.
      final to = data['to'];
      if (to != null && to != _room.localParticipant?.identity) return;
      final message = CallMessage(topic: topic, from: from, data: data);
      if (_early != null && !_onlyLive.contains(topic)) _early!.add(message);
      _messages.add(message);
    }
  }

  /// The others tell a newcomer at once what is going on, and that can come
  /// before the parts of the app that want to know are there. So the first
  /// messages wait for them. What is old a moment later does not.
  List<CallMessage>? _early = [];
  static const _onlyLive = {'board', 'control', 'caption'};

  @override
  late final Stream<CallMessage> messages = Stream.multi((out) {
    _early?.forEach(out.add);
    final sub = _messages.stream.listen(out.add, onDone: out.close);
    out.onCancel = sub.cancel;
  }, isBroadcast: true);

  @override
  Future<void> send(String topic, Map<String, dynamic> data, {String? to, bool fast = false}) async {
    final me = _room.localParticipant;
    if (_closed || me == null) return;
    for (final piece in _wire.lock(me.identity, topic, to == null ? data : {...data, 'to': to})) {
      await me.publishData(piece, reliable: !fast, topic: wireTopic, destinationIdentities: to == null ? null : [to]);
    }
  }

  @override
  FutureOr<void> Function()? hear(String participantId, void Function(Uint8List pcm) onSound) {
    final track = _find(participantId)?.getTrackPublicationBySource(lk.TrackSource.microphone)?.track;
    if (_closed || track is! lk.AudioTrack) return null;
    return track.addAudioRenderer(
      options: const lk.AudioRendererOptions(sampleRate: 16000),
      onFrame: (f) => onSound(f.data),
    );
  }

  /// A guest's page knows teammates only by a code. It asks everyone's app
  /// for the name, and each app answers, encrypted like the rest.
  static const _whoTopic = 'wren.who', _nameTopic = 'wren.name';

  Future<void> _sayName(String to) async {
    final me = _room.localParticipant;
    if (me == null || !to.startsWith(Guest.prefix)) return;
    await me.publishData(utf8.encode(jsonEncode({'name': _name(me)})), reliable: true, topic: _nameTopic, destinationIdentities: [to]);
  }

  static bool _handIn(List<int> data) {
    try {
      return (jsonDecode(utf8.decode(data)) as Map)['up'] == true;
    } on Object {
      return false;
    }
  }

  Future<void> _sayHand() async {
    await _room.localParticipant?.publishData(utf8.encode(jsonEncode({'up': _myHand})), reliable: true, topic: _handTopic);
  }

  static String _whyEnded(lk.DisconnectReason? reason) => switch (reason) {
    lk.DisconnectReason.roomDeleted => 'The meeting was ended for everyone.',
    lk.DisconnectReason.participantRemoved => 'You were taken out of the meeting.',
    lk.DisconnectReason.duplicateIdentity => 'You joined this meeting from another device.',
    _ => 'The call was lost. Check your connection.',
  };

  final lk.Room _room;

  @visibleForTesting
  lk.Room get room => _room;

  /// Follows the room's call secret for as long as the call is on.
  final StreamSubscription<CallKey>? _keySub;

  @override
  final ValueNotifier<CallKey> key;
  final Future<void> Function()? _changeKey;

  @override
  Future<void> changeKey() async => _changeKey?.call();

  final String? Function(String personId)? _nameOf;

  /// The call server's code of each device, to the person it belongs to.
  final ValueListenable<Map<String, String>>? _who;
  final DateTime _startedAt;
  late final ValueNotifier<CallSnapshot> _state;
  late final lk.EventsListener<lk.RoomEvent> _events;
  String? _problem;

  /// Why the call ended when it was not me who left.
  String? _endedWhy;
  bool _closed = false;

  /// The room is gone for good.
  bool _over = false;

  /// The line dropped and the library is getting it back. Then it says
  /// "disconnected" for a moment, and after that "connected" while nobody is
  /// there yet. Neither is true for the call: it goes on.
  bool _away = false;

  @override
  ValueListenable<CallSnapshot> get state => _state;

  CallSnapshot _read() {
    final me = _room.localParticipant;
    if (_room.connectionState != lk.ConnectionState.connected) _away = true;
    final phase = _over ? CallPhase.ended : (_away ? CallPhase.reconnecting : CallPhase.live);
    return CallSnapshot(
      phase: phase,
      participants: List.unmodifiable([if (me != null) _person(me, isMe: true), for (final p in _room.remoteParticipants.values) _person(p, isMe: false)]),
      screens: List.unmodifiable([if (me != null) ..._screens(me, isMe: true), for (final p in _room.remoteParticipants.values) ..._screens(p, isMe: false)]),
      startedAt: _startedAt,
      // Only say "encrypted" when the room really runs with media encryption.
      encrypted: _room.e2eeManager != null,
      // A call that ends by itself always says so in plain words.
      problem: phase == CallPhase.ended ? (_endedWhy ?? 'The call ended.') : _problem,
    );
  }

  CallParticipant _person(lk.Participant p, {required bool isMe}) => CallParticipant(
    id: p.identity,
    name: _name(p),
    micOn: p.isMicrophoneEnabled(),
    cameraOn: p.isCameraEnabled(),
    speaking: p.isSpeaking,
    screenSharing: p.isScreenShareEnabled(),
    isMe: isMe,
    guest: p.identity.startsWith(Guest.prefix),
    personId: _who?.value[p.identity],
    ready: isMe || p.state == lk.ParticipantState.active,
    handRaised: (isMe ? _myHand : (_hands[p.identity] ?? false)) || p.attributes['hand'] == '1',
  );

  /// The name of a shown window or screen on the call server. It says only
  /// which of the two it is: a window's title can be private.
  static const _wholeName = 'screen', _windowName = 'window';

  List<SharedScreen> _screens(lk.Participant p, {required bool isMe}) {
    final shown = [
      for (final pub in p.videoTrackPublications)
        if (pub.source == lk.TrackSource.screenShareVideo && !pub.muted) pub,
    ];
    return [
      for (final (i, pub) in shown.indexed)
        SharedScreen(
          id: pub.sid,
          ownerId: p.identity,
          ownerName: _name(p),
          mine: isMe,
          guest: p.identity.startsWith(Guest.prefix),
          whole: pub.name != _windowName,
          number: shown.length > 1 ? i + 1 : 0,
          aspect: switch (pub.dimensions) {
            final d? when d.width > 0 && d.height > 0 => d.width / d.height,
            _ => null,
          },
        ),
    ];
  }

  /// Never a raw code: the team's name, else what the call server calls the
  /// person, else "Someone" until they have said who they are.
  String _name(lk.Participant p) {
    final person = _who?.value[p.identity];
    final known = _nameOf?.call(person ?? p.identity);
    if (known != null && known.isNotEmpty) return known;
    return p.name.isNotEmpty && p.name != p.identity ? p.name : 'Someone';
  }

  void _sync() {
    if (_closed) return;
    _keep();
    _state.value = _read();
  }

  lk.Participant? _find(String id) {
    final me = _room.localParticipant;
    if (me != null && me.identity == id) return me;
    return _room.remoteParticipants[id];
  }

  // For the recording of the meeting (see `recording/`).

  @override
  String? micTrackOf(String participantId) => _find(participantId)?.getTrackPublicationBySource(lk.TrackSource.microphone)?.track?.mediaStreamTrack.id;

  @override
  String? cameraTrackOf(String participantId) {
    final pub = _find(participantId)?.getTrackPublicationBySource(lk.TrackSource.camera);
    return pub == null || pub.muted ? null : pub.track?.mediaStreamTrack.id;
  }

  @override
  String? screenTrackOf(String screenId) {
    for (final p in <lk.Participant>[?_room.localParticipant, ..._room.remoteParticipants.values]) {
      for (final pub in p.videoTrackPublications) {
        if (pub.sid == screenId) return pub.track?.mediaStreamTrack.id;
      }
    }
    return null;
  }

  /// While I record, videos this window does not show keep coming, and small
  /// ones come bigger than they are shown.
  bool _recorded = false;

  @override
  void keepVideos(bool on) {
    _recorded = on;
    _keep();
  }

  void _keep() {
    if (!_recorded || _closed) return;
    for (final p in _room.remoteParticipants.values) {
      for (final pub in p.videoTrackPublications) {
        if (pub.subscribed) unawaited(pub.enable().catchError((Object _) {}));
      }
    }
  }

  lk.AdaptiveStreamPixelDensity get _density => _recorded ? const lk.AdaptiveStreamPixelDensity.fixed(3) : lk.AdaptiveStreamPixelDensity.auto;

  @override
  Widget? videoFor(String participantId) {
    if (_closed) return null;
    final p = _find(participantId);
    final pub = p?.getTrackPublicationBySource(lk.TrackSource.camera);
    final track = pub?.track;
    if (p == null || pub == null || pub.muted || track is! lk.VideoTrack) return null;
    return lk.VideoTrackRenderer(track, key: ValueKey('${p.sid}/${pub.sid}'), fit: lk.VideoViewFit.cover, adaptiveStreamPixelDensity: _density);
  }

  @override
  Widget? videoOfScreen(String screenId) {
    if (_closed) return null;
    for (final p in <lk.Participant>[?_room.localParticipant, ..._room.remoteParticipants.values]) {
      for (final pub in p.videoTrackPublications) {
        if (pub.sid != screenId) continue;
        final track = pub.track;
        return track is lk.VideoTrack ? lk.VideoTrackRenderer(track, key: ValueKey('${p.sid}/${pub.sid}'), fit: lk.VideoViewFit.contain, adaptiveStreamPixelDensity: _density) : null;
      }
    }
    return null;
  }

  /// Runs one change on my own side. On failure the call goes on and
  /// [CallSnapshot.problem] says what went wrong.
  Future<void> _mine(String ifItFails, Future<void> Function(lk.LocalParticipant me) change) async {
    final me = _room.localParticipant;
    if (_closed || me == null) return;
    try {
      await change(me);
      _problem = null;
    } on Object {
      _problem = ifItFails;
    }
    _sync();
  }

  @override
  Future<void> setMic(bool on) => _mine('Could not turn on the microphone. Check that Wren may use it in ${os.privacySettingsName}.', (me) => me.setMicrophoneEnabled(on));

  @override
  Future<void> setCamera(bool on) => _mine('Could not turn on the camera. Check that Wren may use it in ${os.privacySettingsName}.', (me) => me.setCameraEnabled(on));

  /// What I show now. Not kept by the id everyone knows it by: that is a new
  /// one after the line was lost.
  final _sources = <lk.Track, ScreenSource>{};

  @override
  ScreenSource? sourceOf(String screenId) => _sources[_room.localParticipant?.videoTrackPublications.where((p) => p.sid == screenId).firstOrNull?.track];

  @override
  Future<List<ScreenSource>> screenSources() async {
    final found = await rtc.desktopCapturer.getSources(types: [rtc.SourceType.Screen, rtc.SourceType.Window], thumbnailSize: rtc.ThumbnailSize(400, 250));
    return [for (final s in found) ScreenSource(id: s.id, name: s.name, whole: s.type == rtc.SourceType.Screen, picture: s.thumbnail)];
  }

  @override
  Future<void> shareScreens(List<ScreenSource> sources) => _mine('Could not share your screen. Check that Wren may record the screen in ${os.privacySettingsName}.', (me) async {
    for (final source in sources) {
      if (_sources.values.any((s) => s.id == source.id && s.whole == source.whole)) continue;
      final track = await lk.LocalVideoTrack.createScreenShareTrack(lk.ScreenShareCaptureOptions(sourceId: source.id, maxFrameRate: 15));
      // Closing a shown window, or "Stop sharing" of the system, ends it.
      track.mediaStreamTrack.onEnded = () => unawaited(_unshare(track));
      try {
        _sources[track] = source;
        await me.publishVideoTrack(track, publishOptions: lk.VideoPublishOptions(name: source.whole ? _wholeName : _windowName));
      } on Object {
        _sources.remove(track);
        await track.stop();
        rethrow;
      }
    }
  });

  Future<void> _unshare(lk.LocalVideoTrack track) async {
    final sid = _room.localParticipant?.videoTrackPublications.where((p) => p.track == track).firstOrNull?.sid;
    if (sid != null) await stopSharing(sid);
  }

  @override
  Future<void> stopSharing([String? screenId]) => _mine('Could not stop sharing. Leave the call to stop it.', (me) async {
    for (final pub in me.videoTrackPublications.toList()) {
      if (pub.source != lk.TrackSource.screenShareVideo || (screenId != null && pub.sid != screenId)) continue;
      final track = pub.track;
      await me.removePublishedTrack(pub.sid);
      _sources.remove(track);
    }
  });

  /// Kept as a note on my own entry in the room, which everyone gets.
  /// The call pass must allow changing your own details for this to work.
  @override
  Future<void> setHandRaised(bool up) => _mine('Could not raise your hand in this call.', (me) async {
    final before = _myHand;
    _myHand = up;
    try {
      await _sayHand();
    } on Object {
      _myHand = before;
      rethrow;
    }
  });

  @override
  Future<void> leave() async {
    if (_closed) return;
    _closed = true;
    _earlyOver.cancel();
    _room.removeListener(_sync);
    _who?.removeListener(_sync);
    key.removeListener(_newKey);
    unawaited(_messages.close());
    // I left myself, so there is nothing to explain.
    _state.value = _state.value.copyWith(phase: CallPhase.ended, problem: () => null);
    await _keySub?.cancel();
    try {
      await _room.disconnect();
    } finally {
      await _events.dispose();
      await _room.dispose();
    }
  }
}
