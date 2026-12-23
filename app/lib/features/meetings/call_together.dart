import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'call_models.dart';
import 'meetings_state.dart';

// The messages of a call (see `CallSession.send` and `CallWire`), by topic:
//
//   chat      {id, text, at}              a line in the meeting's chat
//   together  {kind, id, open}            a doc or mind map for the team
//   board     {board, x}                  a mind map changing right now, sealed
//   captions  {can, want}                 who can write captions, who wants them
//   caption   {id, text, done, at, who?}  words somebody says
//   rec       {on}                        the meeting is being recorded
//   control   {...}                       remote control, sealed for two
//
// Someone who comes in later gets what they need sent to them alone.

/// Tells when a device comes into the call, so it can be told what it missed.
mixin CallNewcomers {
  final _met = <String>{};
  bool _looked = false;

  /// The ids that are new since the last look, once they can hear messages.
  /// The first look finds nobody: they were there before me.
  List<String> newcomers(CallSnapshot snap) {
    final fresh = [
      for (final p in snap.participants)
        if ((p.ready || p.isMe) && _met.add(p.id) && !p.isMe && _looked) p.id,
    ];
    _looked = true;
    _met.retainAll({for (final p in snap.participants) p.id});
    return fresh;
  }

  void forgetNewcomers() {
    _met.clear();
    _looked = false;
  }
}

enum TogetherKind { doc, board }

/// A doc or a mind map that is open for everyone in the call.
@immutable
class CallTogether {
  const CallTogether({required this.kind, required this.id, required this.mine, this.hidden = false});
  final TogetherKind kind;
  final String id;

  /// I opened it. Then only I can close it for everyone.
  final bool mine;

  /// I put it away on my own screen. It goes on for the others.
  final bool hidden;

  CallTogether copyWith({bool? hidden}) => CallTogether(kind: kind, id: id, mine: mine, hidden: hidden ?? this.hidden);
}

/// Lets the people in a call open a doc or mind map. The real app overrides
/// this: only someone it is shared with can open it.
final callTogetherShareProvider = Provider<Future<void> Function(TogetherKind kind, String id, Set<String> people)?>((ref) => null);

class CallTogetherController extends Notifier<CallTogether?> with CallNewcomers {
  static const topic = 'together';
  CallSession? _session;
  String? _from;
  Set<String> _sharedWith = const {};

  @override
  CallTogether? build() {
    final session = _session = ref.watch(activeCallProvider)?.session;
    _from = null;
    _sharedWith = const {};
    forgetNewcomers();
    if (session == null) return null;
    final sub = session.messages.where((m) => m.topic == topic).listen(_heard);
    void look() => _look(session);
    session.state.addListener(look);
    newcomers(session.state.value);
    ref.onDispose(() {
      sub.cancel();
      session.state.removeListener(look);
    });
    return null;
  }

  // Not the title: guests get these messages too, and it may say a lot.
  Map<String, dynamic> _say(CallTogether t, {bool open = true}) => {'kind': t.kind.name, 'id': t.id, 'open': open};

  void _heard(CallMessage m) {
    // Guests cannot open the team's docs for the team.
    final who = _session?.state.value.participants.where((p) => p.id == m.from).firstOrNull;
    if (who == null || who.guest) return;
    final kind = TogetherKind.values.where((k) => k.name == m.data['kind']).firstOrNull;
    final id = m.data['id'];
    if (kind == null || id is! String) return;
    if (m.data['open'] != true) {
      if (state?.id == id && _from == m.from) state = null;
      return;
    }
    if (state?.id == id) return;
    _from = m.from;
    state = CallTogether(kind: kind, id: id, mine: false);
  }

  void _look(CallSession session) {
    final snap = session.state.value;
    final fresh = newcomers(snap);
    final now = state;
    if (now == null) return;
    if (now.mine) {
      unawaited(_share(now));
      for (final id in fresh) {
        unawaited(session.send(topic, _say(now), to: id).catchError((Object _) {}));
      }
    } else if (!snap.participants.any((p) => p.id == _from)) {
      // Whoever opened it left. What was written stays; the call goes back.
      Future.microtask(() {
        if (ref.mounted && identical(state, now)) state = null;
      });
    }
  }

  Future<void> _share(CallTogether t) async {
    final share = ref.read(callTogetherShareProvider);
    final people = {
      for (final p in _session?.state.value.others ?? const <CallParticipant>[]) ?p.personId,
    };
    final fresh = people.difference(_sharedWith);
    if (share == null || fresh.isEmpty) return;
    _sharedWith = {..._sharedWith, ...fresh};
    await share(t.kind, t.id, fresh).catchError((Object _) => _sharedWith = _sharedWith.difference(fresh));
  }

  /// Opens a doc or a mind map for everyone in the call.
  Future<void> open(TogetherKind kind, String id) async {
    final session = _session;
    if (session == null) return;
    await close();
    _sharedWith = const {};
    _from = null;
    final t = state = CallTogether(kind: kind, id: id, mine: true);
    await _share(t);
    await session.send(topic, _say(t));
  }

  /// Mine: closed for everyone. Someone else's: put away for me only.
  Future<void> close() async {
    final now = state;
    if (now == null) return;
    if (!now.mine) {
      state = now.copyWith(hidden: true);
      return;
    }
    state = null;
    await _session?.send(topic, _say(now, open: false)).catchError((Object _) {});
  }

  void showAgain() => state = state?.copyWith(hidden: false);
}

final callTogetherProvider = NotifierProvider<CallTogetherController, CallTogether?>(CallTogetherController.new);
