import 'core_streams.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../data/record_store.dart';
import '../features/contacts/people.dart';
import '../features/meetings/call_models.dart';
import '../features/meetings/guest_link.dart';
import '../src/rust/api/core.dart' as rust;

/// The room every person of the team is in. It holds the team's shared data
/// (tasks, calendar, docs, meetings) as end-to-end encrypted events, and its
/// member list is the team's list of people.
const teamRoomAddress = 'wren-team';
String get teamRoomType => '${rust.appNamespace()}.team';
String get meetingRoomType => '${rust.appNamespace()}.meeting';

/// Joins the team room, or makes it when this is the first person.
Future<String> openTeamRoom() => rust.openSharedRoom(aliasLocalpart: teamRoomAddress, name: 'Team', roomType: teamRoomType);

/// A new team gets one calendar, so events have a home. The id is fixed, so
/// two people doing this at the same moment end up with one calendar.
Future<void> ensureTeamBasics(RecordStore store) async {
  try {
    if (!(await store.list('calendar')).any((r) => r.id == teamCalendarId)) {
      await store.put('calendar', teamCalendarId, {'id': teamCalendarId, 'name': 'Team', 'color': null, 'order': 0});
    }
  } on Object {
    // Offline or not in the room yet: the next start tries again.
  }
}

const teamCalendarId = 'team';

// ---------------------------------------------------------------- people

const _colors = [0xFF2F74E6, 0xFFD9603F, 0xFF2A9A62, 0xFFB9841A, 0xFFCF4A87, 0xFF7D63D6];

/// The same person gets the same colour on every device.
int colorFor(String id) => _colors[id.codeUnits.fold<int>(7, (a, c) => (a * 31 + c) & 0x7fffffff) % _colors.length];

/// "@mei.tanaka:example.org" becomes "Mei Tanaka" when she set no name.
String nameFor(String userId, String? displayName) {
  final given = (displayName ?? '').trim();
  if (given.isNotEmpty) return given;
  final local = userId.startsWith('@') ? userId.substring(1).split(':').first : userId;
  final words = local.split(RegExp(r'[._\-]+')).where((w) => w.isNotEmpty);
  if (words.isEmpty) return userId;
  return words.map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
}

/// The name to show for someone in a call. The call server knows a person
/// as their user id, or as "user id:device id".
String? callName(String identity, Iterable<Person> people) {
  if (!identity.startsWith('@')) return null;
  for (final p in people) {
    if (identity == p.id || identity.startsWith('${p.id}:')) return p.name;
  }
  // Not in the list yet: make a name from the id, so no raw id is shown.
  return nameFor(identity, null);
}

/// One person of the team, as the server knows them.
typedef TeamMember = ({String userId, String? displayName, bool joined});

List<Person> peopleFromMembers(Iterable<TeamMember> members) {
  final people = [
    for (final m in members)
      if (m.joined) Person(id: m.userId, name: nameFor(m.userId, m.displayName), colorValue: colorFor(m.userId)),
  ];
  people.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return people;
}

/// The team's people: everyone in the team room. Sends the list again when
/// someone joins or leaves.
Stream<List<Person>> watchTeamPeople(Future<String> room) async* {
  final String roomId;
  try {
    roomId = await room;
  } on Object {
    yield const [];
    return;
  }
  Future<List<Person>> load() async {
    try {
      final members = await rust.roomMembers(roomId: roomId);
      return peopleFromMembers([for (final m in members) (userId: m.userId, displayName: m.displayName, joined: m.isJoined)]);
    } on Object {
      return const [];
    }
  }

  yield await load();
  final counts = rust.watchRooms().quick.map((rooms) => rooms.where((r) => r.id == roomId).firstOrNull?.joinedMembers.toInt() ?? 0).distinct();
  await for (final _ in counts.skip(1)) {
    yield await load();
  }
}

// ---------------------------------------------------------------- meetings

const meetingKind = 'meeting';

/// A code people can read out loud: three groups of letters, no look-alikes.
String newMeetingCode([Random? random]) {
  final r = random ?? Random.secure();
  const letters = 'abcdefghjkmnpqrstuvwxyz';
  String group(int n) => [for (var i = 0; i < n; i++) letters[r.nextInt(letters.length)]].join();
  return '${group(3)}-${group(4)}-${group(3)}';
}

/// A pasted link ends with the code. Codes are lower-case.
String meetingCodeFrom(String typed) => typed.trim().toLowerCase().split('/').where((p) => p.isNotEmpty).lastOrNull ?? '';

/// Meetings kept as shared, encrypted records in the team room. Each meeting
/// has its own encrypted room on the team's server, found by its code; the
/// call runs in that room.
class RecordMeetingsRepository implements MeetingsRepository {
  RecordMeetingsRepository(this.store, {required this.now, required this.openRoom, this.names = const {}, Random? random}) : _random = random;

  final RecordStore store;
  final DateTime Function() now;

  /// Joins (or makes) the room with this address and returns its id.
  final Future<String> Function(String address, String title) openRoom;

  /// User id to name, to show who is in a meeting.
  final Map<String, String> names;
  final Random? _random;

  static String roomAddress(String code) => 'wren-meet-$code';

  Meeting _meeting(Record r) {
    final d = r.data;
    final by = d['by'] as String? ?? '';
    return Meeting(
      id: r.id,
      title: d['title'] as String? ?? 'Meeting',
      roomId: d['room'] as String? ?? '',
      code: d['code'] as String? ?? r.id,
      start: DateTime.fromMillisecondsSinceEpoch((d['start'] as num?)?.toInt() ?? 0),
      length: Duration(minutes: (d['minutes'] as num?)?.toInt() ?? 30),
      people: [if (by.isNotEmpty && by != store.me) names[by] ?? nameFor(by, null)],
      live: d['live'] == true,
      ended: d['ended'] == true,
      guests: GuestLink.fromData(d['guest']),
    );
  }

  @override
  Stream<List<Meeting>> watchMeetings() => store.watch(meetingKind).map((rs) => [for (final r in rs) _meeting(r)]);

  @override
  Future<Meeting> startInstant(String title) async {
    final code = newMeetingCode(_random);
    final name = title.trim().isEmpty ? 'Meeting' : title.trim();
    final roomId = await openRoom(roomAddress(code), name);
    final data = {'title': name, 'room': roomId, 'code': code, 'start': now().millisecondsSinceEpoch, 'minutes': 30, 'by': store.me, 'live': true, 'ended': false};
    await store.put(meetingKind, code, data);
    return _meeting(Record(kind: meetingKind, id: code, data: data, updatedAt: now().millisecondsSinceEpoch));
  }

  @override
  Future<Meeting> schedule({required String title, required DateTime start, Duration length = const Duration(minutes: 30)}) async {
    final code = newMeetingCode(_random);
    final name = title.trim().isEmpty ? 'Meeting' : title.trim();
    // The room is made now, so the guest link can be made before the meeting.
    final roomId = await openRoom(roomAddress(code), name);
    final data = {'title': name, 'room': roomId, 'code': code, 'start': start.millisecondsSinceEpoch, 'minutes': max(1, length.inMinutes), 'by': store.me, 'live': false, 'ended': false};
    await store.put(meetingKind, code, data);
    return _meeting(Record(kind: meetingKind, id: code, data: data, updatedAt: now().millisecondsSinceEpoch));
  }

  Future<Record?> _record(String meetingId) async => (await store.list(meetingKind)).where((r) => r.id == meetingId).firstOrNull;

  @override
  Future<Meeting?> change(String meetingId, {String? title, DateTime? start, Duration? length}) async {
    final r = await _record(meetingId);
    if (r == null || r.data['ended'] == true) return null;
    final name = title?.trim() ?? '';
    final data = {...r.data, if (name.isNotEmpty) 'title': name, if (start != null) 'start': start.millisecondsSinceEpoch, if (length != null) 'minutes': max(1, length.inMinutes)};
    await store.put(meetingKind, meetingId, data);
    return _meeting(Record(kind: meetingKind, id: meetingId, data: data, updatedAt: now().millisecondsSinceEpoch));
  }

  @override
  Future<void> markLive(String meetingId) async {
    final r = await _record(meetingId);
    if (r == null || (r.data['live'] == true && r.data['ended'] != true)) return;
    await store.put(meetingKind, meetingId, {...r.data, 'live': true, 'ended': false});
  }

  @override
  Future<Meeting?> findByCode(String code) async {
    final typed = meetingCodeFrom(code);
    if (typed.isEmpty) return null;
    // Somebody of the team may paste the link that was meant for guests.
    final guestLink = GuestLink.idIn(code);
    final found = (await store.list(
      meetingKind,
    )).where((r) => r.data['ended'] != true && (r.data['code'] == typed || (guestLink != null && GuestLink.fromData(r.data['guest'])?.id == guestLink))).firstOrNull;
    if (found == null) return null;
    final wanted = found.data['code'] as String? ?? found.id;
    // Joining the meeting's room is what lets this person into its call.
    final roomId = await openRoom(roomAddress(wanted), found.data['title'] as String? ?? 'Meeting');
    return _meeting(Record(kind: meetingKind, id: found.id, data: {...found.data, 'room': roomId}, updatedAt: found.updatedAt));
  }

  @override
  Future<void> markEnded(String meetingId, Duration length) async {
    final r = await _record(meetingId);
    if (r == null) return;
    if (now().millisecondsSinceEpoch < ((r.data['start'] as num?)?.toInt() ?? 0)) {
      // Everybody left before its time: it is still planned.
      await store.put(meetingKind, meetingId, {...r.data, 'live': false, 'ended': false});
      return;
    }
    await store.put(meetingKind, meetingId, {...r.data, 'live': false, 'ended': true, 'minutes': max(1, length.inMinutes)});
  }

  @override
  Future<void> setGuests(String meetingId, GuestLink link) async {
    final r = await _record(meetingId);
    if (r == null) return;
    await store.put(meetingKind, meetingId, {...r.data, 'guest': link.toData()});
  }

  @override
  Future<void> remove(String meetingId) => store.remove(meetingKind, meetingId);
}

// ---------------------------------------------------------------- calls

/// One saved call key of a room, as it came from the server.
@immutable
class CallKeyEvent {
  const CallKeyEvent({required this.eventId, required this.ts, required this.json, this.sender = ''});
  final String eventId;
  final int ts;
  final String json;

  /// Who sent it. The chat server vouches for this, so it can be trusted.
  final String sender;
}

Map<String, dynamic>? _content(CallKeyEvent e) {
  try {
    final m = jsonDecode(e.json);
    return m is Map<String, dynamic> ? m : null;
  } on Object {
    return null;
  }
}

CallKey? _readKey(CallKeyEvent e) {
  final m = _content(e);
  final key = m?['key'];
  if (key is! String || key.length < 32) return null;
  // Handing a key on to a new person keeps the time it was made.
  final madeAt = m?['ts'];
  return (key: key, madeAt: madeAt is int ? madeAt : e.ts);
}

bool _newerKey(CallKey a, CallKey? than) => than == null || a.madeAt > than.madeAt || (a.madeAt == than.madeAt && a.key.compareTo(than.key) > 0);

/// The newest readable key wins: the one made last, and on a tie the bigger
/// one, so every device picks the same. Null when there is none yet.
CallKey? newestCallKey(Iterable<CallKeyEvent> events) {
  CallKey? best;
  for (final e in events) {
    final k = _readKey(e);
    if (k != null && _newerKey(k, best)) best = k;
  }
  return best;
}

String? pickCallKey(Iterable<CallKeyEvent> events) => newestCallKey(events)?.key;

/// The id the call server knows a device by: the "sub" written in its pass.
/// Null when the pass is not in the usual form.
String? callIdentity(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return null;
  try {
    final body = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    final sub = body is Map<String, dynamic> ? body['sub'] : null;
    return sub is String && sub.isNotEmpty ? sub : null;
  } on Object {
    return null;
  }
}

/// A meeting from the team's list has its own room, and only people in that
/// room get a pass for its call. This puts the person in the room of the
/// meeting that uses [roomId]. False when no meeting uses that room.
Future<bool> enterMeetingRoom(RecordStore store, String roomId, {Future<String> Function(String address, String title)? openRoom}) async {
  final r = (await store.list(meetingKind)).where((r) => r.data['room'] == roomId).firstOrNull;
  if (r == null) return false;
  final address = RecordMeetingsRepository.roomAddress(r.data['code'] as String? ?? r.id);
  final title = r.data['title'] as String? ?? 'Meeting';
  await (openRoom ?? ((a, t) => rust.openSharedRoom(aliasLocalpart: a, name: t, roomType: meetingRoomType)))(address, title);
  return true;
}

/// Gets what a device needs to join a room's call: the call server's address
/// and a pass from the team's server, and the key that encrypts sound and
/// video. The key is kept in the room as an end-to-end encrypted event, so
/// only people in the room have it. The call server never sees it.
///
/// The same events say who is who: the call server knows each device only by
/// a code, so each device writes its code next to the key, and the chat
/// server vouches for who sent that.
///
/// Someone who joins the room later cannot read what was sent before (that
/// is how the encryption works). So:
/// - while a device is in a call it sends key and code again whenever a new
///   person joins the room;
/// - a person with no readable key waits a moment for that before making a
///   new one;
/// - when a newer key shows up during a call, the call switches to it.
class MatrixCallTickets implements CallTicketSource {
  MatrixCallTickets({
    this.me,
    Future<({String url, String token})> Function(String roomId)? pass,
    Future<List<CallKeyEvent>> Function(String roomId)? loadKeys,
    Stream<CallKeyEvent> Function(String roomId)? watchKeys,
    Future<void> Function(String roomId, String json)? sendKey,
    Stream<int> Function(String roomId)? watchMembers,
    Future<bool> Function(String roomId)? enterRoom,
    int Function()? clock,
    this.waitForKey = const Duration(seconds: 8),
    this.historyWait = const Duration(seconds: 6),
    Random? random,
  }) : _pass = pass ?? _rustPass,
       _loadKeys = loadKeys ?? _rustLoadKeys,
       _watchKeys = watchKeys ?? _rustWatchKeys,
       _sendKey = sendKey ?? _rustSendKey,
       _watchMembers = watchMembers ?? _rustWatchMembers,
       _enterRoom = enterRoom,
       _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch),
       _random = random ?? Random.secure();

  /// The id of the person using this device.
  final String? me;

  final Future<({String url, String token})> Function(String roomId) _pass;
  final Future<List<CallKeyEvent>> Function(String roomId) _loadKeys;
  final Stream<CallKeyEvent> Function(String roomId) _watchKeys;
  final Future<void> Function(String roomId, String json) _sendKey;
  final Stream<int> Function(String roomId) _watchMembers;

  /// Puts this person in the room when the server says they are not in it.
  /// True when it did. Used for meetings picked from the team's list.
  final Future<bool> Function(String roomId)? _enterRoom;
  final int Function() _clock;
  final Random _random;

  /// How long a person with no readable key waits for someone in the call
  /// to hand it over, before making a new one.
  final Duration waitForKey;

  /// How long reading the room's saved keys may take before the call goes
  /// on without them.
  final Duration historyWait;

  static String get keyType => '${rust.appNamespace()}.call';

  static Future<({String url, String token})> _rustPass(String roomId) async {
    final p = await rust.callTicket(roomId: roomId);
    return (url: p.url, token: p.token);
  }

  static CallKeyEvent _event(rust.AppEvent e) => CallKeyEvent(eventId: e.eventId, ts: e.timestampMs.toInt(), json: e.contentJson, sender: e.senderId);

  static Future<List<CallKeyEvent>> _rustLoadKeys(String roomId) async => [for (final e in await rust.loadAppEvents(roomId: roomId, typePrefix: keyType)) _event(e)];

  static Stream<CallKeyEvent> _rustWatchKeys(String roomId) => rust
      .watchAppEvents(roomId: roomId, typePrefix: keyType)
      .quick
      .expand(
        (u) => switch (u) {
          rust.AppEventUpdate_Added(:final field0) => [_event(field0)],
          rust.AppEventUpdate_Redacted() => const <CallKeyEvent>[],
        },
      );

  static Future<void> _rustSendKey(String roomId, String json) async {
    await rust.sendAppEvent(roomId: roomId, eventType: keyType, contentJson: json);
  }

  static Stream<int> _rustWatchMembers(String roomId) => rust.watchRooms().quick.map((rooms) => rooms.where((r) => r.id == roomId).firstOrNull?.joinedMembers.toInt() ?? 0).distinct();

  /// The key, when it was made, and (when known) this device's code.
  static String _json(CallKey k, String? myId) => jsonEncode({'key': k.key, 'ts': k.madeAt, 'id': ?myId});

  Future<({String url, String token})> _passFor(String roomId) async {
    try {
      try {
        return await _pass(roomId);
      } on rust.Failure catch (e) {
        final enter = _enterRoom;
        if (e.kind != 'Forbidden' || enter == null || !await enter(roomId)) rethrow;
        return await _pass(roomId);
      }
    } on rust.Failure catch (e) {
      throw CallProblem(switch (e.kind) {
        'CallsNotSetUp' => "This team's server has no calls set up. Ask the person who runs it.",
        'Forbidden' => 'You are not in this chat, so you cannot join its call.',
        _ => 'Could not join the call. Check your connection.',
      });
    }
  }

  /// Reads the room's saved keys. Reading a room's history can be slow right
  /// after the room was made or the app was started. A call must not wait on
  /// that: after [historyWait] it goes on with what comes in live.
  Future<List<CallKeyEvent>> _history(String roomId) async {
    try {
      return await _loadKeys(roomId).timeout(historyWait);
    } on TimeoutException {
      _note('reading the saved keys took over ${historyWait.inSeconds} s; going on without them');
      return const [];
    }
  }

  static void _note(String what) {
    assert(() {
      debugPrint('call ticket: $what');
      return true;
    }());
  }

  @override
  Future<CallTicket> ticket(String roomId) async {
    final watch = Stopwatch()..start();
    final pass = await _passFor(roomId);
    _note('pass after ${watch.elapsedMilliseconds} ms');
    final myId = callIdentity(pass.token);
    final who = ValueNotifier<Map<String, String>>({if (myId != null && me != null) myId: me!});
    void note(CallKeyEvent e) {
      final id = _content(e)?['id'];
      if (id is String && id.isNotEmpty && e.sender.isNotEmpty && who.value[id] != e.sender) who.value = {...who.value, id: e.sender};
    }

    // Listen before reading, so a key that comes in right now is not lost.
    final seen = <CallKeyEvent>[];
    final arrived = StreamController<void>.broadcast();
    final live = _watchKeys(roomId).listen((e) {
      seen.add(e);
      arrived.add(null);
    }, onError: (Object _) {});
    CallKey? key;
    try {
      final loaded = await _history(roomId);
      _note('saved keys read after ${watch.elapsedMilliseconds} ms (${loaded.length})');
      key = newestCallKey([...loaded, ...seen]);
      if (key == null && await _othersInRoom(roomId)) {
        // Someone in the call hands the key over when they see me join.
        final end = DateTime.now().add(waitForKey);
        while (key == null) {
          final left = end.difference(DateTime.now());
          if (left <= Duration.zero) break;
          await arrived.stream.first.timeout(left, onTimeout: () {});
          key = newestCallKey(seen);
        }
      }
      if (key == null) {
        final fresh = (key: _newKey(), madeAt: _clock());
        await _sendKey(roomId, _json(fresh, myId)).timeout(const Duration(seconds: 20));
        _note('new key sent after ${watch.elapsedMilliseconds} ms');
        // Two people may have made a key at the same moment: read again, so
        // both end up with the same one.
        key = newestCallKey([...await _history(roomId), ...seen, CallKeyEvent(eventId: '', ts: fresh.madeAt, json: _json(fresh, null))]);
      } else if (myId != null) {
        // The key stays. This only says which person this device is.
        unawaited(_sendKey(roomId, _json(key, myId)).catchError((Object _) {}));
      }
      for (final e in [...loaded, ...seen]) {
        note(e);
      }
    } finally {
      unawaited(live.cancel());
      unawaited(arrived.close());
    }
    _note('done after ${watch.elapsedMilliseconds} ms');
    final (laterKeys, changeKey) = _follow(roomId, key!, myId, note);
    return CallTicket(url: pass.url, token: pass.token, e2eeKey: key.key, keyMadeAt: key.madeAt, laterKeys: laterKeys, changeKey: changeKey, who: who);
  }

  String _newKey() => base64UrlEncode([for (var i = 0; i < 32; i++) _random.nextInt(256)]);

  Future<bool> _othersInRoom(String roomId) async {
    try {
      return await _watchMembers(roomId).first.timeout(const Duration(seconds: 5)) > 1;
    } on Object {
      return false;
    }
  }

  /// While someone listens (the call is on): gives each newer key of the
  /// room, keeps track of who is who, and sends the current key and this
  /// device's code again when a new person joins the room.
  ///
  /// The second part gives the room a new key, for everyone in it.
  (Stream<CallKey>, Future<void> Function()) _follow(String roomId, CallKey start, String? myId, void Function(CallKeyEvent) note) {
    late final StreamController<CallKey> out;
    StreamSubscription<CallKeyEvent>? keys;
    StreamSubscription<int>? members;
    var current = start;
    var count = 0;
    out = StreamController<CallKey>(
      onListen: () {
        keys = _watchKeys(roomId).listen((e) {
          note(e);
          final k = _readKey(e);
          if (k == null || k.key == current.key || !_newerKey(k, current)) return;
          current = k;
          out.add(k);
        }, onError: (Object _) {});
        members = _watchMembers(roomId).listen((n) {
          final grew = count > 0 && n > count;
          count = n;
          if (grew) unawaited(_sendKey(roomId, _json(current, myId)).catchError((Object _) {}));
        }, onError: (Object _) {});
      },
      onCancel: () {
        unawaited(keys?.cancel());
        unawaited(members?.cancel());
      },
    );
    Future<void> change() async {
      // Never older than the one it replaces, also when a clock is wrong.
      final fresh = (key: _newKey(), madeAt: max(_clock(), current.madeAt + 1));
      await _sendKey(roomId, _json(fresh, myId)).timeout(const Duration(seconds: 20));
      if (!_newerKey(fresh, current)) return;
      current = fresh;
      if (!out.isClosed) out.add(fresh);
    }

    return (out.stream, change);
  }
}
