import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'call_models.dart';
import 'guest_link.dart';

/// One line of the sample talk: who says it and what.
@immutable
class DemoLine {
  const DemoLine(this.speakerId, this.text);
  final String speakerId;
  final String text;
}

/// A call with made-up people, for tests, screenshots and trying the app
/// without a call server. Nothing is sent anywhere.
///
/// A timer plays [script] word by word. Whoever "says" the current line is
/// marked as speaking, and [caption] holds the words so far, so captions and
/// the speaking mark stay in step.
class DemoCallSession implements CallSession {
  DemoCallSession({
    required DateTime Function() now,
    required List<CallParticipant> people,
    this.script = const [],
    this.earlier = const [],
    this.arrivals = const {},
    Duration alreadyRunning = Duration.zero,
    this.tickEvery = const Duration(milliseconds: 200),
    this.startTick = 0,
    this.holdTicks = 9,
  }) : _now = now,
       _state = ValueNotifier(CallSnapshot(phase: CallPhase.live, participants: List.unmodifiable(people), startedAt: now().subtract(alreadyRunning), encrypted: true)) {
    _apply();
    _timer = Timer.periodic(tickEvery, (_) {
      _tick++;
      _apply();
    });
  }

  /// The call on the design board: three teammates, already 12:41 in.
  factory DemoCallSession.pricingReview({required DateTime Function() now, String me = 'Aina Rahman', bool mic = true, bool camera = false}) {
    final start = now().subtract(const Duration(minutes: 12, seconds: 41));
    CaptionLine said(String id, String name, int minute, String text) => CaptionLine(
      speakerId: id,
      speakerName: name,
      text: text,
      at: start.add(Duration(minutes: minute)),
      done: true,
    );
    return DemoCallSession(
      now: now,
      alreadyRunning: const Duration(minutes: 12, seconds: 41),
      startTick: 8,
      people: [
        CallParticipant(id: 'me', name: me, isMe: true, micOn: mic, cameraOn: camera),
        const CallParticipant(id: 'mei', name: 'Mei Tanaka'),
        const CallParticipant(id: 'daniel', name: 'Daniel Okafor'),
        const CallParticipant(id: 'ravi', name: 'Ravi Menon', micOn: false),
      ],
      earlier: [
        said('mei', 'Mei Tanaka', 2, 'Here is the pricing page draft.'),
        said('daniel', 'Daniel Okafor', 5, 'I checked the numbers against the sheet. They match.'),
        said('ravi', 'Ravi Menon', 8, 'I left two small fixes as comments in the doc.'),
      ],
      script: const [
        DemoLine('daniel', 'The numbers match the sheet. Only the yearly price needs a second look.'),
        DemoLine('mei', 'I can check the yearly price after this call and update the doc.'),
        DemoLine('daniel', 'Good. Then we ship on Thursday if nothing else comes up.'),
      ],
    );
  }

  /// A new meeting: only me at first, then Mei comes in after three seconds.
  factory DemoCallSession.instant({required DateTime Function() now, String me = 'Aina Rahman', bool mic = true, bool camera = false}) => DemoCallSession(
    now: now,
    people: [CallParticipant(id: 'me', name: me, isMe: true, micOn: mic, cameraOn: camera)],
    arrivals: const {15: CallParticipant(id: 'mei', name: 'Mei Tanaka')},
    startTick: -20,
    script: const [DemoLine('mei', 'Hi, I am here. Can you hear me?'), DemoLine('mei', 'Good. Tell me when you are ready to start.')],
  );

  final DateTime Function() _now;
  final ValueNotifier<CallSnapshot> _state;
  late final Timer _timer;
  int _tick = 0;
  String _captionKey = '';
  int _lineSeen = -1;
  DateTime? _lineStart;

  /// What people say, on a loop.
  final List<DemoLine> script;

  /// Things said before I came in. Notes can use them.
  final List<CaptionLine> earlier;

  /// Who comes in later, by tick number.
  final Map<int, CallParticipant> arrivals;
  final Duration tickEvery;

  /// Where in the script the call starts. Negative means a quiet start.
  final int startTick;

  /// How many ticks a finished line stays up before the next one.
  final int holdTicks;

  /// The line being said right now, growing word by word. Null when quiet.
  final ValueNotifier<CaptionLine?> caption = ValueNotifier(null);

  @override
  ValueListenable<CallSnapshot> get state => _state;

  @override
  Widget? videoFor(String participantId) => null;

  @override
  Widget? videoOfScreen(String screenId) => null;

  /// Two made-up screens and a window to pick from.
  static const sources = [
    ScreenSource(id: '1', name: 'Built-in display', whole: true),
    ScreenSource(id: '2', name: 'Studio Display', whole: true),
    ScreenSource(id: '71', name: 'Price sheet', whole: false),
  ];
  final _sources = <String, ScreenSource>{};

  @override
  Future<List<ScreenSource>> screenSources() async => sources;

  @override
  ScreenSource? sourceOf(String screenId) => _sources[screenId];

  void _screensChanged() {
    final me = _state.value.me;
    final mine = _sources.entries.toList();
    if (_over) return;
    _state.value = _state.value.copyWith(
      screens: [
        for (final s in _state.value.screens)
          if (!s.mine) s,
        for (final (i, e) in mine.indexed) SharedScreen(id: e.key, ownerId: me?.id ?? 'me', ownerName: me?.name ?? '', mine: true, whole: e.value.whole, number: mine.length > 1 ? i + 1 : 0),
      ],
      participants: List.unmodifiable([for (final p in _state.value.participants) p.isMe ? p.copyWith(screenSharing: mine.isNotEmpty) : p]),
    );
  }

  @override
  Future<void> shareScreens(List<ScreenSource> sources) async {
    for (final s in sources) {
      _sources['my/${s.id}'] = s;
    }
    _screensChanged();
  }

  @override
  Future<void> stopSharing([String? screenId]) async {
    screenId == null ? _sources.clear() : _sources.remove(screenId);
    _screensChanged();
  }

  /// Someone else shows a screen. For tests and pictures.
  void showScreenOf(CallParticipant who, {String id = 'theirs', bool whole = true, int number = 0}) => _state.value = _state.value.copyWith(
    screens: [
      ..._state.value.screens,
      SharedScreen(id: id, ownerId: who.id, ownerName: who.name, guest: who.guest, whole: whole, number: number),
    ],
  );

  /// What I sent to the others, oldest first.
  final sent = <({String topic, Map<String, dynamic> data, String? to})>[];
  final _messages = StreamController<CallMessage>.broadcast();

  @override
  Stream<CallMessage> get messages => _messages.stream;

  @override
  Future<void> send(String topic, Map<String, dynamic> data, {String? to, bool fast = false}) async => sent.add((topic: topic, data: data, to: to));

  /// Something the others send me. For tests and pictures.
  void receive(String from, String topic, Map<String, dynamic> data) => _messages.add(CallMessage(topic: topic, from: from, data: data));

  @override
  FutureOr<void> Function()? hear(String participantId, void Function(Uint8List pcm) onSound) => null;

  bool get _over => _state.value.phase == CallPhase.ended;

  void _apply() {
    if (_over) return;
    var people = _state.value.participants;
    final arriving = arrivals[_tick];
    if (arriving != null && !people.any((p) => p.id == arriving.id)) people = [...people, arriving];

    String? speaker;
    final at = _tick + startTick;
    if (script.isNotEmpty && at >= 0) {
      final lens = [for (final l in script) l.text.split(' ').length + holdTicks];
      final total = lens.reduce((a, b) => a + b);
      final firstPass = at < total;
      var left = at % total;
      var i = 0;
      while (left >= lens[i]) {
        left -= lens[i];
        i++;
      }
      final line = script[i];
      final who = people.where((p) => p.id == line.speakerId && p.micOn).firstOrNull;
      if (who != null) {
        final words = line.text.split(' ');
        final talking = left < words.length;
        if (talking) speaker = who.id;
        final lineNo = (at ~/ total) * script.length + i;
        if (lineNo != _lineSeen) {
          _lineSeen = lineNo;
          _lineStart = _now();
        }
        final shown = words.take(left + 1).join(' ');
        // A line counts as finished only the first time round, so notes do
        // not fill up with the same thing when the sample talk loops.
        final done = !talking && firstPass;
        final key = '$lineNo/$shown/$done';
        if (key != _captionKey) {
          _captionKey = key;
          caption.value = CaptionLine(speakerId: who.id, speakerName: who.name, text: shown, at: _lineStart ?? _now(), done: done);
        }
      }
    }

    final next = [for (final p in people) p.speaking == (p.id == speaker) ? p : p.copyWith(speaking: p.id == speaker)];
    if (!listEquals(next, _state.value.participants)) {
      _state.value = _state.value.copyWith(participants: List.unmodifiable(next));
    }
  }

  void _me(CallParticipant Function(CallParticipant me) change) {
    if (_over) return;
    _state.value = _state.value.copyWith(participants: List.unmodifiable([for (final p in _state.value.participants) p.isMe ? change(p) : p]));
  }

  @override
  Future<void> setMic(bool on) async => _me((p) => p.copyWith(micOn: on));

  @override
  Future<void> setCamera(bool on) async => _me((p) => p.copyWith(cameraOn: on));

  @override
  Future<void> setHandRaised(bool up) async => _me((p) => p.copyWith(handRaised: up));

  @override
  Future<void> leave() async {
    if (_over) return;
    _timer.cancel();
    _state.value = _state.value.copyWith(phase: CallPhase.ended, participants: List.unmodifiable([for (final p in _state.value.participants) p.copyWith(speaking: false)]));
  }
}

/// Opens [DemoCallSession]s. The default until the real call server is wired.
class DemoCallConnector implements CallConnector {
  DemoCallConnector({required this.now, this.me = 'Aina Rahman', this.delay = const Duration(milliseconds: 700)});

  final DateTime Function() now;
  final String me;

  /// How long "joining" takes, so the waiting state can be seen.
  final Duration delay;

  /// Sessions opened so far. Handy in tests.
  final List<DemoCallSession> opened = [];

  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async {
    await Future<void>.delayed(delay);
    final session = target.roomId == DemoMeetingsRepository.liveRoomId
        ? DemoCallSession.pricingReview(now: now, me: me, mic: mic, camera: camera)
        : DemoCallSession.instant(now: now, me: me, mic: mic, camera: camera);
    opened.add(session);
    return session;
  }
}

/// Sample meetings, kept in memory.
class DemoMeetingsRepository implements MeetingsRepository {
  DemoMeetingsRepository({required this.now}) {
    final t = now();
    DateTime day(int offset, int hour, int minute) => DateTime(t.year, t.month, t.day + offset, hour, minute);
    _all = [
      Meeting(
        id: 'pricing-review',
        title: 'Pricing review',
        roomId: liveRoomId,
        code: 'pricing-review',
        start: day(0, 11, 0),
        length: const Duration(minutes: 45),
        people: const ['Mei Tanaka', 'Daniel Okafor', 'Ravi Menon'],
        live: true,
      ),
      Meeting(id: 'launch-check', title: 'Launch day check-in', roomId: 'launch-check', code: 'launch-check', start: day(0, 15, 30), people: const ['Sofia Marin', 'Tomas Berg', 'Mei Tanaka']),
      Meeting(
        id: 'design-weekly',
        title: 'Design weekly',
        roomId: 'design-weekly',
        code: 'design-weekly',
        start: day(1, 10, 0),
        length: const Duration(minutes: 45),
        people: const ['Ravi Menon', 'Mei Tanaka'],
      ),
      Meeting(
        id: 'weekly-sync',
        title: 'Weekly sync',
        roomId: 'weekly-sync',
        code: 'weekly-sync',
        start: day(-1, 10, 0),
        length: const Duration(minutes: 32),
        people: const ['Sofia Marin', 'Daniel Okafor', 'Mei Tanaka', 'Tomas Berg'],
        ended: true,
      ),
      Meeting(id: 'icons', title: 'New icons', roomId: 'icons', code: 'icons', start: day(-3, 14, 0), length: const Duration(minutes: 18), people: const ['Ravi Menon'], ended: true),
    ];
  }

  /// The room of the sample meeting that is live.
  static const liveRoomId = 'pricing-review';

  final DateTime Function() now;
  late List<Meeting> _all;
  final _changes = StreamController<List<Meeting>>.broadcast();
  int _made = 0;

  void dispose() => _changes.close();

  void _set(List<Meeting> next) {
    _all = next;
    if (!_changes.isClosed) _changes.add(List.unmodifiable(_all));
  }

  @override
  Stream<List<Meeting>> watchMeetings() async* {
    yield List.unmodifiable(_all);
    yield* _changes.stream;
  }

  @override
  Future<Meeting> startInstant(String title) async {
    _made++;
    final id = 'instant-$_made';
    final m = Meeting(id: id, title: title, roomId: id, code: 'wren-${1000 + _made * 37}', start: now(), live: true);
    _set([..._all, m]);
    return m;
  }

  @override
  Future<Meeting> schedule({required String title, required DateTime start, Duration length = const Duration(minutes: 30)}) async {
    _made++;
    final id = 'planned-$_made';
    final m = Meeting(id: id, title: title.trim().isEmpty ? 'Meeting' : title.trim(), roomId: id, code: 'wren-${1000 + _made * 37}', start: start, length: length);
    _set([..._all, m]);
    return m;
  }

  @override
  Future<Meeting?> change(String meetingId, {String? title, DateTime? start, Duration? length}) async {
    final had = _all.where((m) => m.id == meetingId && !m.ended).firstOrNull;
    if (had == null) return null;
    final name = title?.trim() ?? '';
    final next = had.copyWith(title: name.isEmpty ? null : name, start: start, length: length);
    _set([for (final m in _all) m.id == meetingId ? next : m]);
    return next;
  }

  @override
  Future<void> markLive(String meetingId) async {
    if (_all.any((m) => m.id == meetingId && (!m.live || m.ended))) _set([for (final m in _all) m.id == meetingId ? m.copyWith(live: true, ended: false) : m]);
  }

  @override
  Future<Meeting?> findByCode(String code) async {
    // A pasted link ends with the code.
    final wanted = code.trim().toLowerCase().split('/').where((p) => p.isNotEmpty).lastOrNull ?? '';
    if (wanted.isEmpty) return null;
    return _all.where((m) => !m.ended && m.code == wanted).firstOrNull;
  }

  @override
  Future<void> remove(String meetingId) async => _set([
    for (final m in _all)
      if (m.id != meetingId) m,
  ]);

  @override
  Future<void> setGuests(String meetingId, GuestLink link) async => _set([for (final m in _all) m.id == meetingId ? m.copyWith(guests: link) : m]);

  @override
  Future<void> markEnded(String meetingId, Duration length) async {
    final t = now();
    _set([
      for (final m in _all)
        if (m.id != meetingId)
          m
        else if (t.isBefore(m.start))
          // Everybody left before its time: it is still planned.
          m.copyWith(live: false, ended: false)
        else
          m.copyWith(live: false, ended: true, length: length.inMinutes < 1 ? const Duration(minutes: 1) : length),
    ]);
  }
}

/// Captions and notes that follow a [DemoCallSession]. Made up, word for
/// word; no model is asked. For tests and screenshots.
class DemoCallAi implements CallAi {
  const DemoCallAi({this.wordEvery = const Duration(milliseconds: 20), this.captionsBy = 'ElevenLabs Scribe'});

  /// The pause between two words of the notes.
  final Duration wordEvery;

  @override
  final String captionsBy;
  @override
  bool get hasCaptions => true;
  @override
  bool get hasNotes => true;
  @override
  Duration notesPause(int lines) => const Duration(milliseconds: 150);

  static const _notes = {
    'Here is the pricing page draft.': 'Mei shared the pricing page draft.',
    'I checked the numbers against the sheet. They match.': 'Daniel checked the numbers against the sheet. They match.',
    'I left two small fixes as comments in the doc.': 'Ravi left two small fixes as comments in the doc.',
    'The numbers match the sheet. Only the yearly price needs a second look.': 'Only the yearly price needs a second look.',
    'I can check the yearly price after this call and update the doc.': 'Mei will check the yearly price after the call.',
    'Good. Then we ship on Thursday if nothing else comes up.': 'Ship on Thursday if nothing else comes up.',
  };

  static const _tasks = {
    'I checked the numbers against the sheet. They match.': 'Task: Check the yearly price | Mei | today',
    'I left two small fixes as comments in the doc.': 'Task: Fix the two comments in the doc | Ravi | tomorrow',
    'Here is the pricing page draft.': 'Task: Ship the pricing page | You | Thursday',
  };

  @override
  Stream<CaptionLine> captions(CallSession s) {
    if (s is! DemoCallSession) return const Stream.empty();
    late final StreamController<CaptionLine> out;
    void push() {
      final line = s.caption.value;
      if (line != null && !out.isClosed) out.add(line);
    }

    out = StreamController<CaptionLine>(
      onListen: () {
        s.earlier.forEach(out.add);
        push();
        s.caption.addListener(push);
      },
      onCancel: () => s.caption.removeListener(push),
    );
    return out.stream;
  }

  /// The whole notes text for [lines]. [notes] sends this out word by word.
  static String textFor(List<CaptionLine> lines) {
    String two(int n) => n.toString().padLeft(2, '0');
    final out = <String>[];
    for (final l in lines) {
      final note = _notes[l.text] ?? '${l.speakerName.split(' ').first} said: ${l.text}';
      out.add('${two(l.at.hour)}:${two(l.at.minute)} $note');
    }
    for (final entry in _tasks.entries) {
      if (lines.any((l) => l.text == entry.key)) out.add(entry.value);
    }
    return out.join('\n');
  }

  @override
  Stream<String> notes(List<CaptionLine> lines) {
    final pieces = RegExp(r'\S+\s*').allMatches(textFor(lines)).map((m) => m.group(0)!).toList();
    Timer? timer;
    var i = 0;
    late final StreamController<String> out;
    out = StreamController<String>(
      onListen: () {
        if (pieces.isEmpty) {
          out.close();
          return;
        }
        timer = Timer.periodic(wordEvery, (t) {
          out.add(pieces[i++]);
          if (i >= pieces.length) {
            t.cancel();
            out.close();
          }
        });
      },
      onCancel: () => timer?.cancel(),
    );
    return out.stream;
  }
}
