import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../state/clock.dart';
import '../call_models.dart';
import '../call_together.dart' show CallNewcomers;
import '../meetings_state.dart';
import 'call_recorder.dart';
import 'recording_jobs.dart';
import 'recordings.dart';

/// Makes the video. Null where this computer cannot (Windows, Linux).
final callRecorderProvider = Provider<CallRecorder?>((ref) => null);

/// Where recordings wait on this computer until the server has them.
final recordingShelfProvider = Provider<RecordingShelf?>((ref) => null);

enum RecordingPhase {
  off,

  /// I pressed Record, it begins in a moment.
  starting,

  /// The meeting is being recorded, by me or by somebody else.
  on,

  /// My recording is on its way to the team's server.
  saving,

  /// It did not work. [CallRecordingState.problem] says why.
  failed,
}

@immutable
class CallRecordingState {
  const CallRecordingState({this.supported = false, this.phase = RecordingPhase.off, this.since, this.by, this.mine = false, this.saved = 0, this.waiting = false, this.problem});

  /// This computer can record. When false, `start` says why not.
  final bool supported;
  final RecordingPhase phase;

  /// While [RecordingPhase.on]: since when, and who records.
  final DateTime? since;
  final String? by;

  /// I am the one who records: only then `stop` does something.
  final bool mine;

  /// While [RecordingPhase.saving]: 0 to 1.
  final double saved;

  /// Saving did not work just now. It is tried again by itself.
  final bool waiting;

  /// Plain words for the person.
  final String? problem;

  bool get on => phase == RecordingPhase.on;

  @override
  bool operator ==(Object other) =>
      other is CallRecordingState &&
      other.supported == supported &&
      other.phase == phase &&
      other.since == since &&
      other.by == by &&
      other.mine == mine &&
      other.saved == saved &&
      other.waiting == waiting &&
      other.problem == problem;
  @override
  int get hashCode => Object.hash(supported, phase, since, by, mine, saved, waiting, problem);
}

/// Records the meeting on this computer and tells everybody in it.
///
/// The call is locked end to end, so the team's server cannot record it. The
/// computer of the person who presses Record makes the video, locks it, and
/// sends it to the team's server when the recording ends.
///
/// Something in the app has to watch this all the time (the app shell does),
/// so a recording ends with its call and waiting ones are sent after a start.
class CallRecordingController extends Notifier<CallRecordingState> with CallNewcomers {
  static const topic = 'rec';

  /// Nobody means to record longer than this: it was forgotten.
  static const longest = Duration(hours: 6);

  CallRecorder? _recorder;
  CallSession? _session;
  ActiveCall? _call;
  StreamSubscription<CallMessage>? _messages;
  RecordingSender? _sender;

  /// Who else records, by their id in the call, and since when.
  final _others = <String, DateTime>{};
  RecordingJob? _job;
  DateTime? _since;
  bool _starting = false, _ending = false;
  String? _problem;
  Timer? _limit;
  Map<String, Object?>? _shown;
  final _spoke = <String, int>{};
  final _people = <String>{};

  @override
  CallRecordingState build() {
    final recorder = _recorder = ref.watch(callRecorderProvider);
    final room = ref.watch(recordingRoomProvider), notes = ref.watch(recordingNotesProvider), shelf = ref.watch(recordingShelfProvider);
    _sender?.close();
    _sender = null;
    if (room != null && notes != null && shelf != null && notes.me.isNotEmpty) {
      final sender = _sender = RecordingSender(shelf: shelf, recorder: recorder, room: room, notes: notes, changed: _show)..recording = _job?.id;
      unawaited(room.sweep().catchError((Object _) {}));
      // What an earlier run of Wren left behind.
      scheduleMicrotask(sender.run);
    }
    ref.listen(activeCallProvider, (_, call) => _join(call), fireImmediately: true);
    final broke = recorder?.problems.listen((why) => unawaited(_finish(why: why)));
    ref.onDispose(() {
      broke?.cancel();
      _sender?.close();
      _leave();
    });
    return _now();
  }

  CallRecordingState _now() {
    final supported = _recorder != null;
    if (_starting) return CallRecordingState(supported: supported, phase: RecordingPhase.starting, mine: true);
    if (_job != null && !_ending) return CallRecordingState(supported: supported, phase: RecordingPhase.on, since: _since, by: _session?.state.value.me?.name, mine: true);
    if (_others.isNotEmpty) {
      final first = _others.entries.reduce((a, b) => b.value.isBefore(a.value) ? b : a);
      final who = _session?.state.value.participants.where((p) => p.id == first.key).firstOrNull;
      return CallRecordingState(supported: supported, phase: RecordingPhase.on, since: first.value, by: who?.name);
    }
    if (_problem != null) return CallRecordingState(supported: supported, phase: RecordingPhase.failed, problem: _problem);
    final sender = _sender;
    if (_ending || sender?.progress != null) {
      return CallRecordingState(supported: supported, phase: RecordingPhase.saving, mine: true, saved: sender?.progress ?? 0, waiting: sender?.waiting ?? false);
    }
    return CallRecordingState(supported: supported);
  }

  void _show() {
    if (ref.mounted) state = _now();
  }

  // ---------------------------------------------------------------- the call

  void _join(ActiveCall? call) {
    if (identical(call?.session, _session)) return;
    _leave();
    _call = call;
    final session = _session = call?.session;
    if (session != null) {
      _problem = null;
      _messages = session.messages.where((m) => m.topic == topic).listen(_heard);
      session.state.addListener(_look);
      newcomers(session.state.value);
      _look();
    }
    // Also while this provider is being built: then build gives the state.
    scheduleMicrotask(_show);
  }

  void _leave() {
    final session = _session;
    if (session == null) return;
    session.state.removeListener(_look);
    _messages?.cancel();
    // The recording ends with the call, and is kept.
    if (_job != null) unawaited(_finish());
    _session = null;
    _call = null;
    _others.clear();
    _people.clear();
    _spoke.clear();
    forgetNewcomers();
  }

  void _heard(CallMessage m) {
    // Only somebody of the team can say so.
    final who = _session?.state.value.participants.where((p) => p.id == m.from).firstOrNull;
    if (who == null || who.guest || who.isMe) return;
    if (m.data['on'] == true) {
      final ago = m.data['sec'];
      _others.putIfAbsent(m.from, () => ref.read(clockProvider)().subtract(Duration(seconds: ago is int && ago > 0 ? ago : 0)));
    } else {
      _others.remove(m.from);
    }
    _show();
  }

  Map<String, dynamic> _say({required bool on}) => {'on': on, if (on && _since != null) 'sec': ref.read(clockProvider)().difference(_since!).inSeconds};

  void _look() {
    final session = _session;
    if (session == null) return;
    final snap = session.state.value;
    final fresh = newcomers(snap);
    var turn = _spoke.values.fold(0, (a, b) => a > b ? a : b);
    for (final p in snap.participants) {
      if (p.speaking) _spoke[p.id] = ++turn;
      if (p.personId case final id? when !p.guest && _people.add(id)) _job?.setPeople(_people);
    }
    if (_others.keys.any((id) => !snap.participants.any((p) => p.id == id))) {
      _others.removeWhere((id, _) => !snap.participants.any((p) => p.id == id));
      scheduleMicrotask(_show);
    }
    if (snap.phase == CallPhase.ended) {
      if (_job != null) unawaited(_finish());
      return;
    }
    if (_job == null || _starting || _ending) return;
    for (final id in fresh) {
      unawaited(session.send(topic, _say(on: true), to: id).catchError((Object _) {}));
    }
    // A call that is just finding its way back shows nobody for a moment.
    if (snap.phase == CallPhase.live) unawaited(_draw(session));
  }

  Map<String, Object?> _scene(CallSession session) => recordingScene(session.state.value, session is RecordableCall ? session as RecordableCall : null, spoke: _spoke);

  Future<void> _draw(CallSession session) async {
    final scene = _scene(session);
    if (_same(scene, _shown)) return;
    _shown = scene;
    await _recorder?.show(scene).catchError((Object _) {});
  }

  static bool _same(Object? a, Object? b) {
    if (a is Map && b is Map) return a.length == b.length && a.keys.every((k) => b.containsKey(k) && _same(a[k], b[k]));
    if (a is List && b is List) return a.length == b.length && [for (var i = 0; i < a.length; i++) i].every((i) => _same(a[i], b[i]));
    return a == b;
  }

  // ---------------------------------------------------------------- record

  /// Starts recording the call I am in, and tells everybody.
  Future<void> start() async {
    final session = _session, call = _call;
    if (session == null || call == null || _starting || _job != null || _others.isNotEmpty) return;
    final recorder = _recorder, shelf = ref.read(recordingShelfProvider), notes = ref.read(recordingNotesProvider);
    _problem = recorder == null ? noRecorderHere : (shelf == null || notes == null ? 'Sign in to your team first.' : null);
    if (recorder == null || shelf == null || notes == null) return _show();
    _starting = true;
    _show();
    RecordingJob? job;
    try {
      job = shelf.begin(me: notes.me, roomId: call.target.roomId, meetingId: call.meeting?.id, at: ref.read(clockProvider)(), people: _people);
      _sender?.recording = job.id;
      final scene = _shown = _scene(session);
      if (session is RecordableCall) (session as RecordableCall).keepVideos(true);
      await recorder.start(job.video, scene);
      _job = job;
      _since = ref.read(clockProvider)();
      _limit = Timer(longest, () => unawaited(stop()));
    } on Object catch (e) {
      _problem = e is RecordingProblem ? e.message : 'The recording could not be started.';
      _sender?.recording = null;
      job?.delete();
      if (session is RecordableCall) (session as RecordableCall).keepVideos(false);
    }
    _starting = false;
    if (!ref.mounted) return;
    _show();
    if (_job == null) return;
    // The call ended while this began.
    if (!identical(session, _session) || session.state.value.phase == CallPhase.ended) return _finish();
    unawaited(_draw(session));
    await session.send(topic, _say(on: true)).catchError((Object _) {});
  }

  /// Ends my recording. It is then sent to the team's server.
  Future<void> stop() => _finish();

  /// Takes the line about a problem away.
  void dismiss() {
    _problem = null;
    _show();
  }

  Future<void> _finish({String? why}) async {
    final job = _job, session = _session;
    if (job == null || _ending) return;
    _ending = true;
    _limit?.cancel();
    scheduleMicrotask(_show);
    if (session != null) unawaited(session.send(topic, _say(on: false)).catchError((Object _) {}));
    if (session is RecordableCall) (session as RecordableCall).keepVideos(false);
    try {
      final facts = await _recorder!.stop();
      job.finish(facts);
      // It broke, but what there is of it is kept and sent.
      _problem = why;
    } on Object catch (e) {
      _problem = why ?? (e is RecordingProblem ? e.message : 'The recording could not be finished.');
      job.delete();
    }
    _job = null;
    _since = null;
    _shown = null;
    _ending = false;
    _sender?.recording = null;
    _show();
    await _sender?.run();
  }
}

final callRecordingProvider = NotifierProvider<CallRecordingController, CallRecordingState>(CallRecordingController.new);
