import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../ai/ai_service.dart' show AiProblem;
import 'call_models.dart';
import 'call_together.dart' show CallNewcomers;

/// An open line to the service that turns speech into text.
abstract interface class Ears {
  /// The words as they come: the line so far, then the finished line.
  Stream<({String text, bool done})> get words;

  /// Sound to listen to: 16 kHz, one channel, 16 bit.
  Future<void> hear(Uint8List pcm);
  void close();
}

typedef OpenEars = Future<Ears> Function();

/// Lets speech through and keeps silence back, so nothing is sent (or paid
/// for) while nobody talks. A bit of sound from before the first word goes
/// along, and enough quiet after the last one for the service to see that the
/// line has ended.
class SpeechGate {
  SpeechGate({this.before = 300, this.after = 2200});

  /// How much sound goes along before and after, in milliseconds.
  final int before, after;

  static int msOf(Uint8List pcm) => pcm.length ~/ 32;

  final _held = <Uint8List>[];
  int _heldMs = 0, _quietMs = 0;
  double _floor = 60;
  bool _open = false;

  /// Somebody talks, or has just stopped.
  bool get open => _open;

  static double loudness(Uint8List pcm) {
    final n = pcm.length ~/ 2;
    if (n == 0) return 0;
    final data = ByteData.sublistView(pcm);
    var sum = 0.0;
    for (var i = 0; i < n; i++) {
      final v = data.getInt16(i * 2, Endian.little).toDouble();
      sum += v * v;
    }
    return math.sqrt(sum / n);
  }

  /// Takes a piece of sound and gives the pieces that may be sent now.
  List<Uint8List> add(Uint8List pcm) {
    final ms = msOf(pcm);
    if (ms == 0) return const [];
    final loud = loudness(pcm);
    // The noise in the room: goes down fast and up slowly, so a fan is noise
    // after a while and a word is not.
    _floor += (loud - _floor) * math.min(1, (loud < _floor ? .02 : .0003) * ms);
    final speech = loud > (_floor * 3).clamp(150, 900);
    if (speech) {
      _quietMs = 0;
      if (!_open) {
        _open = true;
        final out = [..._held, pcm];
        _held.clear();
        _heldMs = 0;
        return out;
      }
      return [pcm];
    }
    if (_open) {
      _quietMs += ms;
      if (_quietMs >= after) {
        _open = false;
        _quietMs = 0;
      }
      return [pcm];
    }
    _held.add(pcm);
    _heldMs += ms;
    while (_heldMs > before && _held.length > 1) {
      _heldMs -= msOf(_held.removeAt(0));
    }
    return const [];
  }

  /// The microphone went off: quiet at once, and nothing from before is kept.
  /// Gives the quiet that ends the line, when there is one.
  List<Uint8List> shut() {
    _held.clear();
    _heldMs = 0;
    if (!_open) return const [];
    final quiet = Uint8List((after - _quietMs) * 32);
    _open = false;
    _quietMs = 0;
    return [quiet];
  }
}

/// Turns the sound of one person into lines.
class _Listener {
  _Listener({required this.open, required this.onLine, required this.onProblem});

  final OpenEars open;
  final void Function(String text, DateTime at, bool done) onLine;
  final void Function(String message) onProblem;

  static const _packet = 3200; // 100 ms
  static const _mostWaiting = 100; // 10 s, while the line is being opened

  final _gate = SpeechGate();
  final _collect = BytesBuilder(copy: false);
  final _waiting = <Uint8List>[];
  Ears? _ears;
  StreamSubscription<({String text, bool done})>? _words;
  bool _opening = false, _closed = false;
  int _failed = 0;
  DateTime? _notBefore;
  Timer? _idle, _finish;
  String _text = '';
  DateTime? _at;

  void sound(Uint8List pcm) => _take(_gate.add(pcm));

  /// The microphone went off.
  void hush() => _take(_gate.shut());

  void _take(List<Uint8List> pieces) {
    if (_closed || pieces.isEmpty) return;
    for (final p in pieces) {
      _collect.add(p);
    }
    if (_collect.length < _packet && _gate.open) return;
    final packet = _collect.takeBytes();
    if (_ears case final ears?) {
      _send(ears, packet);
    } else {
      _waiting.add(packet);
      if (_waiting.length > _mostWaiting) _waiting.removeAt(0);
      unawaited(_connect());
    }
    _finish?.cancel();
    if (!_gate.open) {
      // The line should be finished by the service by itself. When it is
      // not, what there is counts, and the next words get a fresh start.
      _finish = Timer(const Duration(seconds: 5), () {
        if (_text.isNotEmpty) _hangUp();
      });
    }
  }

  void _send(Ears ears, Uint8List packet) {
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 45), _hangUp);
    ears.hear(packet).catchError((Object e) => _broken(ears, e));
  }

  Future<void> _connect() async {
    if (_opening || _closed) return;
    final wait = _notBefore;
    if (wait != null && DateTime.now().isBefore(wait)) {
      _waiting.clear();
      return;
    }
    _opening = true;
    final Ears ears;
    try {
      ears = await open();
    } on Object catch (e) {
      _opening = false;
      _broken(null, e);
      return;
    }
    _opening = false;
    if (_closed) return ears.close();
    _ears = ears;
    _words = ears.words.listen((w) => _heard(w.text, w.done), onError: (Object e) => _broken(ears, e), onDone: () => _over(ears));
    final waiting = [..._waiting];
    _waiting.clear();
    for (final packet in waiting) {
      _send(ears, packet);
    }
  }

  void _heard(String text, bool done) {
    if (_closed) return;
    _failed = 0;
    final t = text.trim();
    if (t.isEmpty) {
      if (done) _end();
      return;
    }
    _text = t;
    final at = _at ??= DateTime.now();
    if (!done) return onLine(t, at, false);
    _end();
  }

  /// Finishes the line that is being said, if there is one.
  void _end() {
    _finish?.cancel();
    final text = _text, at = _at;
    _text = '';
    _at = null;
    if (text.isNotEmpty) onLine(text, at ?? DateTime.now(), true);
  }

  void _over(Ears ears) {
    if (!identical(_ears, ears)) return;
    _hangUp();
  }

  void _broken(Ears? ears, Object e) {
    if (_closed || (ears != null && !identical(_ears, ears))) return;
    _hangUp();
    _waiting.clear();
    // Not again and again: 5 seconds, 10, 20, up to a minute.
    final wait = math.min(60, 5 * (1 << math.min(_failed, 4)));
    _failed++;
    _notBefore = DateTime.now().add(Duration(seconds: wait));
    onProblem(e is AiProblem ? e.message : 'The captions stopped. Wren tries again in a moment.');
  }

  void _hangUp() {
    _idle?.cancel();
    final ears = _ears;
    _ears = null;
    unawaited(_words?.cancel());
    _words = null;
    ears?.close();
    _end();
  }

  void close() {
    if (_closed) return;
    _hangUp();
    _closed = true;
    _finish?.cancel();
    _waiting.clear();
  }
}

/// Live captions for a call, made by the people in it.
///
/// Each device turns its own microphone into text and tells the others, so
/// everybody's words are sent out once. For guests, and for teammates whose
/// device cannot, one device does it: the capable one with the smallest id.
/// Nothing is listened to while nobody in the call wants captions or notes.
class CallCaptioner with CallNewcomers {
  CallCaptioner({required this.session, required this.wants, this.openEars, this.onActive}) {
    _sub = session.messages.listen(_message);
    session.state.addListener(_look);
    wants.addListener(_changed);
    newcomers(session.state.value);
    _tell();
    _look();
  }

  static const stateTopic = 'captions', lineTopic = 'caption';
  static const graceTime = Duration(seconds: 4);
  static const _longest = 4000;

  final CallSession session;

  /// Whether this person looks at captions, or at notes made from them.
  final ValueListenable<bool> wants;

  /// Null when this device has no voice key.
  final OpenEars? openEars;

  /// Told when words begin or stop to be turned into text in this call.
  final void Function(bool on)? onActive;

  final _out = StreamController<CaptionLine>.broadcast();

  /// Everyone's lines, mine too. A problem comes as an error with a plain
  /// message; the lines go on after it.
  Stream<CaptionLine> get lines => _out.stream;

  late final StreamSubscription<CallMessage> _sub;
  final _peers = <String, ({bool can, bool want})>{};

  /// Who has been here for a while. A device that has said nothing by then
  /// cannot write its own captions.
  final _settled = <String>{};
  final _soon = <String, Timer>{};
  final _ears = <String, ({_Listener listener, FutureOr<void> Function() stop})>{};
  final _done = <String>{};
  final _sent = <String, DateTime>{};
  bool _active = false, _closed = false;
  int _count = 0;

  Map<String, dynamic> get _mine => {'can': openEars != null, 'want': wants.value};

  void _tell({String? to}) => unawaited(session.send(stateTopic, _mine, to: to).catchError((Object _) {}));

  void _changed() {
    _tell();
    _look();
  }

  CallParticipant? _person(String id) => session.state.value.participants.where((p) => p.id == id).firstOrNull;

  /// The device that listens for the ones that cannot.
  String? _helper(CallSnapshot snap) {
    final able = [
      for (final p in snap.participants)
        if (!p.guest && (p.isMe ? openEars != null : (_peers[p.id]?.can ?? false))) p.id,
    ]..sort();
    return able.firstOrNull;
  }

  void _look() {
    if (_closed) return;
    final snap = session.state.value;
    for (final id in newcomers(snap)) {
      _tell(to: id);
    }
    final here = {for (final p in snap.participants) p.id};
    _peers.removeWhere((id, _) => !here.contains(id));
    _settled.retainAll(here);
    _soon.removeWhere((id, timer) {
      if (here.contains(id)) return false;
      timer.cancel();
      return true;
    });
    for (final id in here) {
      _soon.putIfAbsent(
        id,
        () => Timer(graceTime, () {
          _settled.add(id);
          _look();
        }),
      );
    }

    final helper = _helper(snap);
    final on = helper != null && (wants.value || _peers.values.any((p) => p.want));
    if (on != _active) {
      _active = on;
      onActive?.call(on);
    }

    final mine = <String>{
      if (on && openEars != null)
        for (final p in snap.participants)
          if (p.isMe) p.id else if (helper == snap.me?.id && !(_peers[p.id]?.can ?? false) && _settled.contains(p.id)) p.id,
    };
    for (final id in _ears.keys.toList()) {
      final p = _person(id);
      if (mine.contains(id) && (p?.micOn ?? false)) continue;
      // Off means off: a closed microphone is not listened to at all.
      if (mine.contains(id)) {
        _rest(id);
      } else {
        _stop(id);
      }
    }
    for (final id in mine) {
      if (_person(id)?.micOn ?? false) _start(id);
    }
  }

  void _start(String id) {
    final before = _ears[id];
    if (before != null && !_resting.contains(id)) return;
    final listener = before?.listener ?? _listenerFor(id);
    final stop = session.hear(id, listener.sound);
    if (stop == null) {
      // There is no sound yet. The next change of the call asks again.
      if (before == null) listener.close();
      return;
    }
    _resting.remove(id);
    _ears[id] = (listener: listener, stop: stop);
  }

  final _resting = <String>{};

  /// The microphone is off. The line to the service stays for a while.
  void _rest(String id) {
    if (!_resting.add(id)) return;
    final e = _ears[id]!;
    unawaited(Future.sync(e.stop));
    e.listener.hush();
  }

  void _stop(String id) {
    final e = _ears.remove(id);
    if (e == null) return;
    if (!_resting.remove(id)) unawaited(Future.sync(e.stop));
    e.listener.close();
  }

  _Listener _listenerFor(String id) {
    var line = '${_count++}';
    return _Listener(
      open: openEars!,
      onProblem: (m) {
        if (!_out.isClosed) _out.addError(AiProblem(m));
      },
      onLine: (text, at, done) {
        final p = _person(id);
        if (p == null || _out.isClosed) return;
        final short = text.length > _longest ? text.substring(0, _longest) : text;
        _out.add(CaptionLine(speakerId: id, speakerName: p.name, text: short, at: at, done: done));
        _share(line, id, p.isMe, short, at, done);
        if (done) line = '${_count++}';
      },
    );
  }

  void _share(String line, String who, bool me, String text, DateTime at, bool done) {
    final now = DateTime.now();
    final last = _sent[line];
    if (!done && last != null && now.difference(last) < const Duration(milliseconds: 250)) return;
    if (done) {
      _sent.remove(line);
    } else {
      _sent[line] = now;
    }
    final data = {'id': line, 'text': text, 'done': done, 'at': at.millisecondsSinceEpoch, if (!me) 'who': who};
    unawaited(session.send(lineTopic, data, fast: !done).catchError((Object _) {}));
  }

  void _message(CallMessage m) {
    final from = _person(m.from);
    if (from == null || from.isMe || from.guest) return;
    if (m.topic == stateTopic) {
      final before = _peers[m.from];
      final now = _peers[m.from] = (can: m.data['can'] == true, want: m.data['want'] == true);
      // Somebody who is new here does not know yet what I can.
      if (before == null) _tell(to: m.from);
      if (before != now) _look();
      return;
    }
    if (m.topic != lineTopic) return;
    final id = m.data['id'], text = m.data['text'], at = m.data['at'], who = m.data['who'];
    if (id is! String || text is! String || at is! int || text.isEmpty || text.length > _longest) return;
    var speaker = from;
    if (who != null) {
      // Only the one device that does it may speak for someone else.
      final other = who is String ? _person(who) : null;
      if (other == null || m.from != _helper(session.state.value)) return;
      speaker = other;
    }
    final key = '${m.from}/$id';
    if (_done.contains(key)) return;
    final done = m.data['done'] == true;
    if (done) _done.add(key);
    if (!_out.isClosed) {
      _out.add(CaptionLine(speakerId: speaker.id, speakerName: speaker.name, text: text, at: DateTime.fromMillisecondsSinceEpoch(at), done: done));
    }
  }

  void close() {
    if (_closed) return;
    for (final id in _ears.keys.toList()) {
      _stop(id);
    }
    _closed = true;
    for (final t in _soon.values) {
      t.cancel();
    }
    session.state.removeListener(_look);
    wants.removeListener(_changed);
    unawaited(_sub.cancel());
    unawaited(_out.close());
    if (_active) onActive?.call(false);
  }
}

/// Captions and notes of a real call.
class LiveCallAi implements CallAi {
  LiveCallAi({required this.wants, required this.language, this.openEars, this.writeNotes, this.translate, this.onActive, this.captionsBy = 'ElevenLabs Scribe'});

  final ValueListenable<bool> wants;
  final OpenEars? openEars;

  /// Null without an AI service.
  final Future<String> Function(List<CaptionLine> lines)? writeNotes;
  final Future<String> Function(String text, String language)? translate;

  /// The language to show, or null for the words as they were said.
  final String? Function() language;
  final void Function(bool on)? onActive;

  @override
  final String captionsBy;
  @override
  bool get hasCaptions => openEars != null;
  @override
  bool get hasNotes => writeNotes != null;

  @override
  Duration notesPause(int lines) => Duration(seconds: lines < 6 ? 8 : (lines < 60 ? 30 : (lines < 250 ? 60 : 150)));

  @override
  Stream<CaptionLine> captions(CallSession s) {
    late final StreamController<CaptionLine> out;
    CallCaptioner? captioner;
    StreamSubscription<CaptionLine>? sub;
    // Finished lines keep their order, also when one takes longer.
    var turn = Future<void>.value();
    void add(CaptionLine l) {
      if (!out.isClosed) out.add(l);
    }

    out = StreamController<CaptionLine>(
      onListen: () {
        captioner = CallCaptioner(session: s, wants: wants, openEars: openEars, onActive: onActive);
        sub = captioner!.lines.listen((line) {
          final to = language(), translate = this.translate;
          if (!line.done || to == null || translate == null) {
            if (line.done) {
              turn = turn.then((_) => add(line));
            } else {
              add(line);
            }
            return;
          }
          final text = translate(line.text, to).timeout(const Duration(seconds: 12)).then((t) => t.trim().isEmpty ? line.text : t.trim(), onError: (Object _) => line.text);
          turn = turn.then((_) async => add(CaptionLine(speakerId: line.speakerId, speakerName: line.speakerName, text: await text, at: line.at, done: true)));
        }, onError: (Object e) {
          if (!out.isClosed) out.addError(e);
        });
      },
      onCancel: () {
        unawaited(sub?.cancel());
        captioner?.close();
      },
    );
    return out.stream;
  }

  @override
  Stream<String> notes(List<CaptionLine> lines) => Stream.fromFuture(writeNotes?.call(lines) ?? Future.value(''));
}

/// Notes in the form that [CallNotes.parse] reads.
String callNotesText({required String summary, List<String> decisions = const [], List<({String title, String? who, String? due})> tasks = const []}) {
  String one(String s) => s.replaceAll(RegExp(r'[\s|]+'), ' ').trim();
  return [
    for (final l in summary.split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
    for (final d in decisions)
      if (one(d).isNotEmpty) 'Decided: ${one(d)}',
    for (final t in tasks)
      if (one(t.title).isNotEmpty) 'Task: ${one(t.title)} | ${one(t.who ?? '')} | ${one(t.due ?? '')}',
  ].join('\n');
}
