import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'call_models.dart';
import 'guest_door.dart';
import 'guest_link.dart';
import 'meetings_state.dart';

/// Opens the guest link service for the call in a room. Null where there is
/// none, as with the sample data: then nothing about guests is shown.
final guestDoorProvider = Provider<GuestDoor Function(String roomId)?>((ref) => null);

/// The guest side of the call that is on.
@immutable
class CallGuests {
  const CallGuests({this.possible = false, this.link, this.waiting = const [], this.guestsIn = false, this.busy = false, this.problem});

  /// This call can have guests.
  final bool possible;

  /// The meeting's guest link, once somebody made it.
  final GuestLink? link;

  /// Who asks to be let in, the first one first.
  final List<Guest> waiting;

  /// Somebody is in the call as a guest.
  final bool guestsIn;

  /// The link is off, and copying makes a new one: a link that got into the
  /// wrong hands stays off for good. Not while guests are in, because those
  /// came with the old one.
  bool get newLinkNext => link != null && !link!.on && !guestsIn;

  /// The link is being made.
  final bool busy;

  /// A short line to show, like "Could not let Sam in."
  final String? problem;

  CallGuests copyWith({List<Guest>? waiting, bool? guestsIn, bool? busy, String? Function()? problem}) =>
      CallGuests(possible: possible, link: link, waiting: waiting ?? this.waiting, guestsIn: guestsIn ?? this.guestsIn, busy: busy ?? this.busy, problem: problem == null ? this.problem : problem());
}

const _notThere = "Your team's server does not have guest links yet. The person who runs it can add them by updating it.";
const _noAnswer = 'Could not reach the server. Check your connection.';

/// Keeps the door of the meeting's guest link while the call is on: tells the
/// team's server that somebody is here, hands it the locked key of the call,
/// and lets people in or not.
///
/// Every teammate's app in the call does this, so anyone in it can answer.
class CallGuestsController extends Notifier<CallGuests> {
  GuestDoor? _door;
  KeyedCall? _call;
  String _title = '';

  /// Goes up when a new round starts, so an old one stops.
  int _run = 0;

  /// The call whose key was looked at when it began, see [_begin].
  KeyedCall? _begun;

  /// Who was just answered. Hidden until the server has caught up.
  final _answered = <String>{};

  @override
  CallGuests build() {
    final run = ++_run;
    final call = ref.watch(activeCallProvider);
    final open = ref.watch(guestDoorProvider);
    final meeting = call?.meeting;
    final session = call?.session;
    if (call == null || meeting == null || open == null || session is! KeyedCall) {
      _door = null;
      _call = null;
      ref.read(activeCallProvider.notifier).endForGuests = null;
      return const CallGuests();
    }
    final link = ref.watch(meetingsProvider.select((all) => all.value?.where((m) => m.id == meeting.id).firstOrNull?.guests));
    final keyed = session as KeyedCall;
    final door = open(call.target.roomId);
    _door = door;
    _call = keyed;
    _title = call.target.title;
    ref.onDispose(door.close);
    ref.read(activeCallProvider.notifier).endForGuests = link == null ? null : () => _end(door, link);
    if (link != null) {
      void newKey() => unawaited(_sendKey(door, keyed, link).catchError((Object _) {}));
      keyed.key.addListener(newKey);
      ref.onDispose(() => keyed.key.removeListener(newKey));
      unawaited(_keep(run, door, keyed, link));
    }
    bool guestsIn() => session!.state.value.others.any((p) => p.guest);
    void people() {
      final now = guestsIn();
      if (_on(run) && now != state.guestsIn) state = state.copyWith(guestsIn: now);
    }

    session!.state.addListener(people);
    ref.onDispose(() => session.state.removeListener(people));
    return CallGuests(possible: true, link: link, guestsIn: guestsIn());
  }

  bool _on(int run) => ref.mounted && run == _run;

  Future<void> _sendKey(GuestDoor door, KeyedCall call, GuestLink link) {
    final key = call.key.value;
    return door.setKey(
      link.id,
      locked: lockForGuests(link, key: key.key, title: _title),
      madeAt: key.madeAt,
    );
  }

  /// Guests of an earlier call in this meeting still have its key. When a new
  /// call begins with me, it gets a key of its own.
  Future<void> _begin(KeyedCall call, GuestLink link) async {
    if (identical(_begun, call)) return;
    _begun = call;
    final alone = (call as CallSession).state.value.others.every((p) => p.guest);
    if (!alone) return;
    try {
      await call.changeKey();
    } on Object {
      // No connection. The server still keeps out who was not let in.
    }
  }

  /// Asks the server for news, over and over, until the call or link changes.
  Future<void> _keep(int run, GuestDoor door, KeyedCall call, GuestLink link) async {
    // After build(), so that state can be set.
    await Future<void>.value();
    await _begin(call, link);
    int? rev;
    while (_on(run)) {
      try {
        final view = rev == null ? await door.put(link.id, open: link.on) : await door.watch(link.id, rev);
        if (!_on(run)) return;
        if (rev == null || !view.hasKey) await _sendKey(door, call, link);
        if (!_on(run)) return;
        rev = view.rev;
        _answered.retainAll({for (final g in view.waiting) g.id});
        state = state.copyWith(
          waiting: [
            for (final g in view.waiting)
              if (!_answered.contains(g.id)) g,
          ],
        );
        // However much happens at the door, ask only a few times a second.
        await Future<void>.delayed(const Duration(milliseconds: 250));
      } on DoorProblem catch (e) {
        if (!_on(run)) return;
        if (e.trouble == DoorTrouble.notThere) {
          state = state.copyWith(waiting: const [], problem: () => _notThere);
          return;
        }
        // The service was restarted and forgot the door: put it back. With no
        // connection the same happens once it is there again.
        rev = null;
        await Future<void>.delayed(Duration(seconds: e.trouble == DoorTrouble.unknown ? 1 : 3));
      }
    }
  }

  /// The link to send to guests. Makes it the first time. Null when that did
  /// not work; [CallGuests.problem] says why.
  Future<String?> linkToShare() async {
    final door = _door, call = _call;
    final meeting = ref.read(activeCallProvider)?.meeting;
    if (door == null || call == null || meeting == null || state.busy) return null;
    final had = state.link;
    if (had != null && had.on) return '${door.address(had.id)}#${had.secret}';
    state = state.copyWith(busy: true, problem: () => null);
    try {
      final link = had == null || state.newLinkNext ? GuestLink.fresh(await door.room()) : had.turned(on: true);
      // The first link: no guest can know this call's key yet.
      if (had == null) _begun = call;
      // First the server, then the team: a link that does not work is never
      // kept or copied.
      await door.put(link.id, open: true);
      await _sendKey(door, call, link);
      await ref.read(meetingsRepositoryProvider).setGuests(meeting.id, link);
      return '${door.address(link.id)}#${link.secret}';
    } on Object catch (e) {
      if (ref.mounted) state = state.copyWith(problem: () => e is DoorProblem && e.trouble == DoorTrouble.notThere ? _notThere : _noAnswer);
      return null;
    } finally {
      if (ref.mounted) state = state.copyWith(busy: false);
    }
  }

  /// Off: nobody new can ask. Guests who are in the call stay.
  Future<void> turn({required bool on}) async {
    final meeting = ref.read(activeCallProvider)?.meeting;
    final link = state.link;
    if (meeting == null || link == null || link.on == on) return;
    try {
      await _door?.put(link.id, open: on);
      await ref.read(meetingsRepositoryProvider).setGuests(meeting.id, link.turned(on: on));
    } on Object {
      if (ref.mounted) state = state.copyWith(problem: () => _noAnswer);
    }
  }

  Future<void> letIn(Guest guest) => _answer(guest, (door, link) => door.letIn(link, guest.id), 'Could not let ${guest.name} in.');

  Future<void> refuse(Guest guest) => _answer(guest, (door, link) async {
    // Somebody else may have let them in a moment before. Then they are taken
    // out again, and know the key.
    if (await door.sendAway(link, guest.id)) await _call?.changeKey();
  }, 'Could not answer ${guest.name}.');

  Future<void> _answer(Guest guest, Future<void> Function(GuestDoor door, String link) tell, String ifItFails) async {
    final door = _door, link = state.link;
    if (door == null || link == null) return;
    // The card goes away at once; it comes back if the server did not hear it.
    _answered.add(guest.id);
    state = state.copyWith(
      waiting: [
        for (final g in state.waiting)
          if (g != guest) g,
      ],
      problem: () => null,
    );
    try {
      await tell(door, link.id);
    } on Object catch (e) {
      // Somebody else in the call was first, or the guest left.
      if (e is DoorProblem && e.trouble == DoorTrouble.unknown || !ref.mounted) return;
      _answered.remove(guest.id);
      state = state.copyWith(waiting: [guest, ...state.waiting], problem: () => ifItFails);
    }
  }

  /// Takes a guest out of the call. The call then gets a new key, so what is
  /// said from now on stays locked for them even if they kept the old one.
  Future<void> takeOut(CallParticipant p) async {
    final door = _door, call = _call, link = state.link;
    if (!p.guest || door == null || call == null || link == null) return;
    try {
      await door.sendAway(link.id, p.id.substring(Guest.prefix.length));
      await call.changeKey();
    } on Object {
      if (ref.mounted) state = state.copyWith(problem: () => 'Could not take ${p.name} out. Try again.');
    }
  }

  void clearProblem() => state = state.copyWith(problem: () => null);

  /// The last teammate hangs up. Guests cannot stay alone.
  static Future<void> _end(GuestDoor door, GuestLink link) async {
    try {
      await door.end(link.id);
    } on Object {
      // The server notices by itself after a minute and a half.
    }
  }
}

final callGuestsProvider = NotifierProvider<CallGuestsController, CallGuests>(CallGuestsController.new);
