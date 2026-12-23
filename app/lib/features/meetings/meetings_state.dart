import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../ai/ai_service.dart' show AiProblem;
import 'call_models.dart';
import 'demo_call.dart';

/// Opens calls. The demo one until the real call server is wired in.
final callConnectorProvider = Provider<CallConnector>((ref) => DemoCallConnector(now: ref.watch(clockProvider), me: ref.watch(chatRepositoryProvider).me.name));

final meetingsRepositoryProvider = Provider<MeetingsRepository>((ref) {
  final repo = DemoMeetingsRepository(now: ref.watch(clockProvider));
  ref.onDispose(repo.dispose);
  return repo;
});

final meetingsProvider = StreamProvider<List<Meeting>>((ref) => ref.watch(meetingsRepositoryProvider).watchMeetings());

/// Live captions and notes. Null means AI is not set up.
final callAiProvider = Provider<CallAi?>((ref) => null);

// Hooks into other parts of the app. Each is null until that part is wired.
// While a hook is null its button is not shown.

/// "Add to Tasks": gets one action item from the notes.
final callAddTaskProvider = Provider<Future<void> Function(CallActionItem item)?>((ref) => null);

/// Where "Share notes in ..." sends the notes.
@immutable
class CallShareNotes {
  const CallShareNotes({required this.chatName, required this.send});

  /// Shown on the button: "Share notes in [chatName]".
  final String chatName;
  final Future<void> Function(String notes) send;
}

final callShareNotesProvider = Provider<CallShareNotes?>((ref) => null);

// What is open on the screen.

/// 0 is the grid, 1 is the speaker view.
final callLayoutProvider = value<int>(0);

/// Goes up by one when Esc is pressed and there is nothing else for it to
/// close. The call's stage then puts an enlarged screen back to normal size.
final callStageBackProvider = value<int>(0);

/// Whether the AI notes panel is open. Null means the user has not picked
/// yet: open when the window is wide.
final callNotesOpenProvider = value<bool?>(null);

/// 0 notes, 1 tasks, 2 people.
final callNotesTabProvider = value<int>(0);
final callCaptionsOnProvider = value<bool>(true);

/// Action items already sent to Tasks in this call.
final callAddedTasksProvider = value<Set<CallActionItem>>(const {});

/// Whether the chat panel is open. It takes the place of the notes.
final callChatOpenProvider = value<bool>(false);

/// Whether the chat is on the screen, so new lines count as read.
final callChatWatchedProvider = value<bool>(false);

/// Whether the notes are on the screen. They are only written while they are.
final callNotesWatchedProvider = value<bool>(false);

/// Whether anybody's words are being turned into text in this call, also when
/// I do not look at captions myself.
final callCaptionsRunningProvider = value<bool>(false);

/// The language captions are shown in. The real [CallAi] reads this.
final callCaptionLanguageProvider = value<String>(asSpoken);
const asSpoken = 'As spoken';
const callCaptionLanguages = [asSpoken, 'English', 'Spanish', 'French', 'German', 'Japanese', 'Bengali'];

/// The call that is on right now.
@immutable
class ActiveCall {
  const ActiveCall({required this.target, required this.session, required this.talk, this.meeting});
  final CallTarget target;
  final CallSession session;
  final Meeting? meeting;

  /// How long each person has talked since I joined, by participant id.
  final ValueListenable<Map<String, Duration>> talk;
}

/// Holds the live call. It lives outside the screen, so the call goes on
/// while the user looks at another part of the app.
class ActiveCallController extends Notifier<ActiveCall?> {
  final _talk = ValueNotifier<Map<String, Duration>>(const {});
  CallSession? _session;

  /// Tells guests that the meeting is over. Set by the guest part while the
  /// call has a guest link; it knows this controller, not the other way round.
  Future<void> Function()? endForGuests;
  Set<String> _speaking = const {};
  DateTime? _since;

  /// Who else is in the call. While the line is lost nobody is there to see;
  /// then these are the people who were there before.
  List<CallParticipant> get others => _others;
  List<CallParticipant> _others = const [];

  /// Adds up talk time once a second, so a long turn shows while it lasts.
  Timer? _count;

  @override
  ActiveCall? build() {
    ref.onDispose(() {
      final s = _session;
      _session = null;
      _count?.cancel();
      _count = null;
      s?.state.removeListener(_changed);
      s?.leave();
    });
    return null;
  }

  DateTime _now() => ref.read(clockProvider)();

  /// Joins [target]. Throws [CallProblem] when it does not work.
  Future<void> join(CallTarget target, {bool mic = true, bool camera = false, Meeting? meeting}) async {
    await leave();
    final CallSession session;
    try {
      session = await ref.read(callConnectorProvider).join(target, mic: mic, camera: camera);
    } on CallProblem {
      rethrow;
    } on Object {
      throw const CallProblem('Could not join the call. Check your connection.');
    }
    if (!ref.mounted) {
      await session.leave();
      return;
    }
    _session = session;
    ref.read(callAddedTasksProvider.notifier).set(const {});
    _talk.value = const {};
    _speaking = const {};
    _others = const [];
    _since = _now();
    session.state.addListener(_changed);
    _count?.cancel();
    _count = Timer.periodic(const Duration(seconds: 1), (_) => _changed());
    state = ActiveCall(target: target, session: session, meeting: meeting, talk: _talk);
    // Somebody is in it now. For a planned meeting this is what makes its row
    // say "Live" for the others.
    if (meeting != null) unawaited(ref.read(meetingsRepositoryProvider).markLive(meeting.id).catchError((Object _) {}));
    _changed();
  }

  void _changed() {
    final session = _session;
    if (session == null) return;
    final snap = session.state.value;
    if (snap.phase == CallPhase.live) _others = snap.others;

    // Add the time since the last change to everyone who was talking.
    final now = _now();
    final gap = now.difference(_since ?? now);
    if (_speaking.isNotEmpty && gap > Duration.zero) {
      _talk.value = {..._talk.value, for (final id in _speaking) id: (_talk.value[id] ?? Duration.zero) + gap};
    }
    _since = now;
    _speaking = {
      for (final p in snap.participants)
        if (p.speaking) p.id,
    };

    if (snap.phase == CallPhase.ended) {
      // The other side ended it, or the line dropped for good.
      ref.read(callEndedNoteProvider.notifier).set(snap.problem);
      _close(session);
    }
  }

  void _close(CallSession session) {
    session.state.removeListener(_changed);
    if (_session == session) {
      _session = null;
      _count?.cancel();
      _count = null;
    }
    unawaited(session.leave());
    state = null;
  }

  Future<void> leave() async {
    final call = state;
    final session = _session;
    if (call == null || session == null) return;
    final snap = session.state.value;
    final meeting = call.meeting;
    final last = meeting != null && _others.every((p) => p.guest);
    // Asked now: once the call is gone, so is what it needs.
    final guests = last ? endForGuests?.call() : null;
    session.state.removeListener(_changed);
    _session = null;
    _count?.cancel();
    _count = null;
    state = null;
    // When I was the last one of the team in, the meeting is over, also for
    // guests who are still there. This is written down first: hanging up can
    // take a moment, and the app may be closed by then.
    Future<void>? over;
    if (last) {
      over = ref.read(meetingsRepositoryProvider).markEnded(meeting.id, _now().difference(snap.startedAt)).catchError((Object _) {});
    }
    try {
      await session.leave();
    } finally {
      await over;
      await guests;
    }
  }
}

final activeCallProvider = NotifierProvider<ActiveCallController, ActiveCall?>(ActiveCallController.new);

/// A line to show on the home screen after a call ended by itself.
final callEndedNoteProvider = value<String?>(null);

/// Captions and notes for the live call.
@immutable
class CallLiveAi {
  const CallLiveAi({this.caption, this.lines = const [], this.notesText = '', this.writing = false, this.problem});

  /// The line being said right now.
  final CaptionLine? caption;

  /// Finished lines, oldest first.
  final List<CaptionLine> lines;

  /// The notes as the AI wrote them. See [CallNotes.parse].
  final String notesText;

  /// True while new notes are being written.
  final bool writing;

  /// Why there are no captions right now, in plain words.
  final String? problem;

  CallNotes get notes => CallNotes.parse(notesText);

  CallLiveAi copyWith({CaptionLine? caption, List<CaptionLine>? lines, String? notesText, bool? writing, String? Function()? problem}) => CallLiveAi(
    caption: caption ?? this.caption,
    lines: lines ?? this.lines,
    notesText: notesText ?? this.notesText,
    writing: writing ?? this.writing,
    problem: problem == null ? this.problem : problem(),
  );
}

/// Listens to the captions of the live call and keeps the notes fresh.
class CallLiveAiController extends Notifier<CallLiveAi> {
  StreamSubscription<CaptionLine>? _captions;
  StreamSubscription<String>? _notes;
  Timer? _soon;
  int _run = 0;

  /// New lines came in while notes were being written.
  bool _stale = false;

  CallSession? _session;

  /// How many lines the notes were last written from.
  int _written = 0;

  @override
  CallLiveAi build() {
    final ai = ref.watch(callAiProvider);
    final call = ref.watch(activeCallProvider);
    final run = ++_run;
    _stale = false;
    // The AI can change while a call is on (a key was added). What was said
    // so far stays.
    final kept = call != null && identical(call.session, _session) ? stateOrNull : null;
    _session = call?.session;
    if (kept == null) _written = 0;
    if (ai != null) {
      ref.listen(callNotesWatchedProvider, (_, on) {
        if (on && state.lines.length > _written) _write(ai);
      });
    }
    ref.onDispose(() {
      _captions?.cancel();
      _notes?.cancel();
      _soon?.cancel();
      _captions = null;
      _notes = null;
      _soon = null;
    });
    if (ai != null && call != null) {
      // Start after this build is done, so the first lines can change state.
      scheduleMicrotask(() {
        if (run != _run || !ref.mounted) return;
        _captions = ai.captions(call.session).listen(
          (line) => _heard(ai, line),
          onError: (Object e) => state = state.copyWith(problem: () => e is AiProblem ? e.message : 'The captions stopped.'),
        );
      });
    }
    return kept == null ? const CallLiveAi() : CallLiveAi(lines: kept.lines, notesText: kept.notesText);
  }

  void _heard(CallAi ai, CaptionLine line) {
    if (!line.done) {
      state = state.copyWith(caption: line, problem: () => null);
      return;
    }
    state = state.copyWith(caption: line, lines: [...state.lines, line], problem: () => null);
    // Several lines can end close together. Write notes once for all of them.
    if (_soon?.isActive ?? false) return;
    _soon = Timer(ai.notesPause(state.lines.length), () => _write(ai));
  }

  void _write(CallAi ai) {
    if (!ai.hasNotes || state.lines.isEmpty || !ref.read(callNotesWatchedProvider)) return;
    // One set of notes at a time. A half-written one is never thrown away:
    // it finishes, then the notes are written again with the new lines.
    if (_notes != null) {
      _stale = true;
      return;
    }
    final first = state.notesText.isEmpty;
    _written = state.lines.length;
    final buffer = StringBuffer();
    state = state.copyWith(writing: true);

    void finished() {
      _notes = null;
      if (_stale) {
        _stale = false;
        _write(ai);
      }
    }

    _notes = ai
        .notes(state.lines)
        .listen(
          (piece) {
            buffer.write(piece);
            // The first notes show up word by word. Later ones swap in when
            // they are complete, so the list does not jump around.
            if (first) state = state.copyWith(notesText: buffer.toString());
          },
          onError: (Object _) {
            state = state.copyWith(writing: false);
            finished();
          },
          onDone: () {
            final text = buffer.toString();
            state = state.copyWith(notesText: text.trim().isEmpty ? null : text, writing: false);
            finished();
          },
          cancelOnError: true,
        );
  }
}

final callLiveAiProvider = NotifierProvider<CallLiveAiController, CallLiveAi>(CallLiveAiController.new);
