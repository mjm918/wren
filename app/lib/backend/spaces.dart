import 'dart:async';

import '../data/record_store.dart';
import '../features/board/board_models.dart';
import '../features/calendar/models.dart';
import '../features/contacts/contact_models.dart';
import '../features/docs/docs_repository.dart';
import '../features/tasks/models.dart';
import 'matrix_records.dart';

// Who can see what.
//
// Every task list, calendar, doc and mind map has its own end-to-end encrypted room on
// the team's server. Only the people in that room have the keys, so only they
// can read it. A new list, calendar or doc starts with only its maker in the
// room: private. Sharing it invites people into the room; un-sharing takes
// them out (their Wren deletes it, and the server stops giving it to them).
//
// Three other places hold the rest:
// - the team room: what the whole team should see (the team calendar, the
//   team's address book, busy times). Its member list is the team.
// - my own room: only me. Folders, starred people, which calendars I hide,
//   private contacts.
// - each meeting's room: the meeting and its call.

/// What a room holds.
enum SpaceKind {
  team('team'),
  mine('me'),
  list('list'),
  calendar('calendar'),
  doc('doc'),
  board('board'),
  meeting('meeting');

  const SpaceKind(this.typeName);

  /// The last part of the room's type, as in "app.wren.list".
  final String typeName;

  /// The kind for a room type like "app.wren.list", or null.
  static SpaceKind? ofType(String? roomType, String namespace) {
    if (roomType == null || !roomType.startsWith('$namespace.')) return null;
    final name = roomType.substring(namespace.length + 1);
    for (final k in values) {
      if (k.typeName == name) return k;
    }
    return null;
  }

  /// Kinds that are shared by inviting people. Invites to these rooms are
  /// taken by themselves; invites to anything else are not.
  bool get shareable => this == list || this == calendar || this == doc || this == board || this == meeting;
}

/// One room that holds app data.
class Space {
  const Space(this.roomId, this.kind);
  final String roomId;
  final SpaceKind kind;

  @override
  bool operator ==(Object other) => other is Space && other.roomId == roomId && other.kind == kind;
  @override
  int get hashCode => Object.hash(roomId, kind);
}

/// Where a record belongs.
sealed class Home {
  const Home();
}

/// The team room: everyone in the team sees it.
class TeamHome extends Home {
  const TeamHome();
}

/// My own room: only me.
class MineHome extends Home {
  const MineHome();
}

/// The record is a list, calendar or doc: it gets a room of its own.
class OwnHome extends Home {
  const OwnHome(this.kind);
  final SpaceKind kind;
}

/// The record goes where another record is (a task goes with its list).
class WithHome extends Home {
  const WithHome(this.kind, this.id, {this.otherwise = const MineHome()});
  final String kind;
  final String id;

  /// Where it goes when that record is not found. Private, to be safe.
  final Home otherwise;
}

/// A room that is already known (a meeting's own room).
class RoomHome extends Home {
  const RoomHome(this.roomId);
  final String roomId;
}

/// The id of the one calendar the whole team shares.
const teamCalendarKey = 'team';

/// Where a record belongs. Anything not listed here stays private.
Home homeOf(String kind, String id, Map<String, dynamic> data) {
  String? text(Object? v) => v is String && v.isNotEmpty ? v : null;
  switch (kind) {
    case TaskKinds.list:
      return const OwnHome(SpaceKind.list);
    case TaskKinds.task:
    case TaskKinds.idea:
      final list = text(data['list']);
      return list == null ? const MineHome() : WithHome(TaskKinds.list, list);
    case CalKinds.calendar:
      return id == teamCalendarKey ? const TeamHome() : const OwnHome(SpaceKind.calendar);
    case CalKinds.event:
      final cal = text(data['calendar']);
      if (cal == teamCalendarKey) return const TeamHome();
      return cal == null ? const MineHome() : WithHome(CalKinds.calendar, cal);
    case CalKinds.brief:
      // A brief has the id of its event and goes with it.
      return WithHome(CalKinds.event, id);
    case CalKinds.busy:
      // Only the times, never what they are: the team may see those.
      return const TeamHome();
    case CalKinds.view:
      return const MineHome();
    case DocKinds.doc:
      return const OwnHome(SpaceKind.doc);
    case DocKinds.body:
      return WithHome(DocKinds.doc, id);
    case DocKinds.comment:
      final doc = text(data['docId']);
      return doc == null ? const MineHome() : WithHome(DocKinds.doc, doc);
    case DocKinds.folder:
    case docPrefKind:
      return const MineHome();
    case BoardKinds.board:
      return const OwnHome(SpaceKind.board);
    case BoardKinds.item:
      final board = text(data['board']);
      return board == null ? const MineHome() : WithHome(BoardKinds.board, board);
    case ContactKinds.contact:
    case ContactKinds.group:
      // The team's address book, unless marked as only mine.
      return data['private'] == true ? const MineHome() : const TeamHome();
    case ContactKinds.favourites:
      return const MineHome();
    case 'meeting':
      // Meetings are on the team's list, so teammates can find and join them.
      return const TeamHome();
  }
  return const MineHome();
}

/// What the store needs from the server's rooms.
abstract class SpaceRooms {
  /// The rooms with app data I am in, as they change.
  Stream<List<Space>> watch();

  /// Makes a new room of [kind] with only me in it. Returns its id.
  Future<String> create(SpaceKind kind);

  /// The team room's id.
  Future<String> team();

  /// Leaves a room I no longer need.
  Future<void> leave(String roomId);
}

/// All of the app's records, kept in many rooms, seen as one store.
///
/// Reading gives the records of every room I am in. Writing puts each record
/// in the room it belongs to (see [homeOf]); a record that is already
/// somewhere stays there.
class SpacesHub implements RecordStore {
  SpacesHub({
    required this.me,
    required SpaceRooms rooms,
    required RecordRoom Function(String roomId) roomFor,
    this.loadWait = const Duration(seconds: 20),
    this.resendDelay = const Duration(seconds: 4),
    this.eraseDelay = const Duration(seconds: 2),
    this.eraseExtra,
  }) : _rooms = rooms,
       _roomFor = roomFor;

  /// How long after a delete my old copies of it are deleted.
  final Duration eraseDelay;

  /// Deletes what else of a deleted record I keep in a room (a doc's live
  /// text). See [MatrixRecordStore.onErase].
  final Future<void> Function(String roomId, String kind, String id)? eraseExtra;

  @override
  final String me;
  final SpaceRooms _rooms;
  final RecordRoom Function(String roomId) _roomFor;

  /// How long one slow room may hold up a full list.
  final Duration loadWait;

  /// How long after someone joins a room my device sends my records there
  /// again, for the newcomer (see [MatrixRecordStore]).
  final Duration resendDelay;

  final _stores = <String, MatrixRecordStore>{};
  final _subs = <String, StreamSubscription<String>>{};
  final _kinds = <String, SpaceKind>{};
  final _listed = <String>{};
  final _changes = StreamController<String>.broadcast();
  final _made = <String, Future<String>>{};
  final _first = Completer<void>();
  StreamSubscription<List<Space>>? _watch;
  Future<String>? _mine;
  bool _closed = false;

  /// The rooms I am in right now, with what each holds.
  Map<String, SpaceKind> get spaces => Map.unmodifiable(_kinds);

  Future<void> _start() {
    _watch ??= _rooms.watch().listen(
      _onSpaces,
      onError: (Object _) {
        if (!_first.isCompleted) _first.complete();
      },
    );
    return _first.future;
  }

  void _onSpaces(List<Space> spaces) {
    if (_closed) return;
    final now = {for (final s in spaces) s.roomId: s.kind};
    // Rooms I left or was taken out of: forget what they held.
    for (final id in _listed.difference(now.keys.toSet()).toList()) {
      _listed.remove(id);
      _kinds.remove(id);
      _drop(id);
    }
    for (final e in now.entries) {
      _listed.add(e.key);
      _kinds[e.key] = e.value;
      _storeFor(e.key);
    }
    if (!_first.isCompleted) _first.complete();
    _tellAll();
  }

  MatrixRecordStore _storeFor(String roomId) {
    final had = _stores[roomId];
    if (had != null) return had;
    final extra = eraseExtra;
    final store = MatrixRecordStore(
      me: me,
      openRoom: () async => _roomFor(roomId),
      resendDelay: resendDelay,
      eraseDelay: eraseDelay,
      onErase: extra == null ? null : (kind, id) => extra(roomId, kind, id),
    );
    _stores[roomId] = store;
    _subs[roomId] = store.changes.listen((kind) {
      if (!_changes.isClosed) _changes.add(kind);
    });
    unawaited(store.ready().then((_) => _tellAll(), onError: (Object _) {}));
    return store;
  }

  void _drop(String roomId) {
    unawaited(_subs.remove(roomId)?.cancel());
    final store = _stores.remove(roomId);
    if (store != null) unawaited(store.dispose());
  }

  /// Something changed in more than one kind (a room came or went).
  void _tellAll() {
    if (!_changes.isClosed) _changes.add('*');
  }

  List<Record> _merged(String kind) {
    final out = <String, Record>{};
    for (final store in _stores.values) {
      if (!store.loaded) continue;
      for (final r in store.current(kind)) {
        final had = out[r.id];
        if (had == null || r.updatedAt > had.updatedAt) out[r.id] = r;
      }
    }
    return List.unmodifiable(out.values);
  }

  Future<void> _allLoaded() async {
    await _start();
    await Future.wait([for (final s in _stores.values.toList()) s.ready().timeout(loadWait).then<void>((_) {}, onError: (Object _) {})]);
  }

  @override
  Stream<List<Record>> watch(String kind) {
    late final StreamController<List<Record>> out;
    StreamSubscription<String>? sub;
    out = StreamController<List<Record>>(
      onListen: () async {
        sub = _changes.stream.where((k) => k == kind || k == '*').listen((_) {
          if (!out.isClosed) out.add(_merged(kind));
        });
        await _start();
        if (!out.isClosed) out.add(_merged(kind));
      },
      onCancel: () => sub?.cancel(),
    );
    return out.stream;
  }

  @override
  Future<List<Record>> list(String kind) async {
    await _allLoaded();
    return _merged(kind);
  }

  /// The room that holds the live record, if any.
  String? roomOf(String kind, String id) {
    for (final e in _stores.entries) {
      if (e.value.loaded && e.value.holds(kind, id)) return e.key;
    }
    return null;
  }

  /// The room a record belongs in. Makes a room when it needs one.
  Future<String> _roomFor0(String kind, String id, Home home) async {
    switch (home) {
      case TeamHome():
        return _rooms.team();
      case MineHome():
        return _myRoom();
      case RoomHome(:final roomId):
        return roomId;
      case WithHome(kind: final k, id: final i, :final otherwise):
        return roomOf(k, i) ?? await _roomFor0(kind, id, otherwise);
      case OwnHome(kind: final spaceKind):
        // One room per record, also when put is called twice quickly.
        final key = '$kind/$id';
        final made = _made[key] ??= _rooms.create(spaceKind);
        try {
          final roomId = await made;
          _kinds[roomId] ??= spaceKind;
          return roomId;
        } on Object {
          _made.remove(key);
          rethrow;
        }
    }
  }

  /// My own room: the oldest one I have, or a new one.
  Future<String> _myRoom() async {
    final mine = [
      for (final e in _kinds.entries)
        if (e.value == SpaceKind.mine) e.key,
    ]..sort();
    if (mine.isNotEmpty) return mine.first;
    final made = _mine ??= _rooms.create(SpaceKind.mine);
    try {
      final id = await made;
      _kinds[id] ??= SpaceKind.mine;
      return id;
    } on Object {
      _mine = null;
      rethrow;
    }
  }

  @override
  Future<void> put(String kind, String id, Map<String, dynamic> data) async {
    await _allLoaded();
    final roomId = roomOf(kind, id) ?? await _roomFor0(kind, id, homeOf(kind, id, data));
    await _storeFor(roomId).put(kind, id, data);
  }

  @override
  Future<void> remove(String kind, String id) async {
    await _allLoaded();
    for (final e in _stores.entries.toList()) {
      if (!e.value.holds(kind, id)) continue;
      await e.value.remove(kind, id);
      // A list, calendar or doc that is gone: its room is not needed any more.
      final own = homeOf(kind, id, const {}) is OwnHome;
      if (own && e.value.empty && _kinds[e.key] != SpaceKind.team && _kinds[e.key] != SpaceKind.mine) {
        unawaited(_rooms.leave(e.key).catchError((Object _) {}));
      }
    }
  }

  /// The kinds that belong to one person only.
  static const personalKinds = [CalKinds.view, ContactKinds.favourites, DocKinds.folder, docPrefKind];

  /// Moves my personal records (folders, stars, hidden calendars) out of the
  /// team room into my own room. Older versions kept them in the team room.
  /// Safe to run on every start: there is nothing to move the second time.
  Future<int> tidy() async {
    await _allLoaded();
    final team = [
      for (final e in _kinds.entries)
        if (e.value == SpaceKind.team) e.key,
    ];
    var moved = 0;
    for (final roomId in team) {
      final store = _stores[roomId];
      if (store == null || !store.loaded) continue;
      for (final kind in personalKinds) {
        for (final r in store.current(kind)) {
          if (r.updatedBy != me) continue;
          final mine = await _myRoom();
          await _storeFor(mine).put(kind, r.id, r.data);
          await store.remove(kind, r.id);
          moved++;
        }
      }
    }
    return moved;
  }

  /// Moves a list, calendar or doc, with everything in it (tasks, events,
  /// text, comments), to another room: the team room to show it to everyone,
  /// or a new room of its own to show it only to the people added.
  ///
  /// The old copies are deleted: each person's app deletes the changes that
  /// person made to it in the old room (see [MatrixRecordStore]).
  Future<String> move(String kind, String id, {required bool toTeam}) async {
    await _allLoaded();
    final from = roomOf(kind, id);
    if (from == null) throw const SharingProblem('This was not found. It may have been deleted.');
    final own = homeOf(kind, id, const {});
    if (own is! OwnHome) throw const SharingProblem('This cannot be moved.');
    final String to;
    if (toTeam) {
      to = await _rooms.team();
    } else {
      to = await _rooms.create(own.kind);
      _kinds[to] ??= own.kind;
    }
    if (to == from) return to;
    final source = _stores[from]!;
    final target = _storeFor(to);

    // What goes along: the record, then whatever goes with it, and so on.
    final picked = <(String, String)>{(kind, id)};
    var grew = true;
    while (grew) {
      grew = false;
      for (final k in _allKinds) {
        for (final r in source.current(k)) {
          if (picked.contains((k, r.id))) continue;
          final home = homeOf(k, r.id, r.data);
          if (home is WithHome && picked.contains((home.kind, home.id))) {
            picked.add((k, r.id));
            grew = true;
          }
        }
      }
    }
    // The main record first, so the rest finds its new home.
    final order = [(kind, id), ...picked.where((x) => x != (kind, id))];
    for (final (k, rid) in order) {
      final r = source.current(k).where((x) => x.id == rid).firstOrNull;
      if (r != null) await target.put(k, rid, r.data);
    }
    for (final (k, rid) in order.reversed) {
      await source.remove(k, rid);
    }
    if (source.empty && _kinds[from] != SpaceKind.team && _kinds[from] != SpaceKind.mine) {
      unawaited(_rooms.leave(from).catchError((Object _) {}));
    }
    return to;
  }

  static const _allKinds = [
    TaskKinds.list, TaskKinds.task, TaskKinds.idea, //
    CalKinds.calendar, CalKinds.event, CalKinds.brief, CalKinds.busy, CalKinds.view,
    DocKinds.doc, DocKinds.body, DocKinds.comment, DocKinds.folder, docPrefKind,
    ContactKinds.contact, ContactKinds.group, ContactKinds.favourites,
    BoardKinds.board, BoardKinds.item,
  ];

  Future<void> dispose() async {
    _closed = true;
    await _watch?.cancel();
    for (final id in _stores.keys.toList()) {
      _drop(id);
    }
    await _changes.close();
  }
}

// ---------------------------------------------------------------- sharing

/// Who can see a list, calendar or doc.
class Audience {
  const Audience({required this.everyone, required this.people, this.invited = const [], this.mineOnly = false});

  /// True when it is in the team room: the whole team sees it.
  final bool everyone;

  /// The people in its room (me included).
  final List<String> people;

  /// People who were added and have not opened it yet.
  final List<String> invited;

  /// True when it is in my own room and cannot be shared.
  final bool mineOnly;
}

/// One person of a room, as the server lists them.
typedef RoomPerson = ({String userId, bool joined});

/// Shares lists, calendars and docs by inviting people into their rooms.
class SpaceSharing {
  SpaceSharing({
    required this.hub,
    required Future<List<RoomPerson>> Function(String roomId) members,
    required Future<void> Function(String roomId, String userId) invite,
    required Future<void> Function(String roomId, String userId) remove,
    required Stream<void> Function() roomsChanged,
  }) : _members = members,
       _invite = invite,
       _remove = remove,
       _roomsChanged = roomsChanged;

  final SpacesHub hub;
  final Future<List<RoomPerson>> Function(String roomId) _members;
  final Future<void> Function(String roomId, String userId) _invite;
  final Future<void> Function(String roomId, String userId) _remove;
  final Stream<void> Function() _roomsChanged;

  Future<String> _room(String kind, String id) async {
    await hub.list(kind);
    final room = hub.roomOf(kind, id);
    if (room == null) throw const SharingProblem('This was not found. It may have been deleted.');
    return room;
  }

  Future<Audience> audience(String kind, String id) async {
    final room = await _room(kind, id);
    final what = hub.spaces[room];
    if (what == SpaceKind.team) return const Audience(everyone: true, people: []);
    if (what == SpaceKind.mine) return Audience(everyone: false, people: [hub.me], mineOnly: true);
    final all = await _members(room);
    return Audience(
      everyone: false,
      people: [
        for (final m in all)
          if (m.joined) m.userId,
      ],
      invited: [
        for (final m in all)
          if (!m.joined) m.userId,
      ],
    );
  }

  /// The audience now, and again whenever the rooms change.
  Stream<Audience> watch(String kind, String id) async* {
    yield await audience(kind, id);
    await for (final _ in _roomsChanged()) {
      try {
        yield await audience(kind, id);
      } on SharingProblem {
        return;
      }
    }
  }

  Future<String> _shareableRoom(String kind, String id) async {
    final room = await _room(kind, id);
    final what = hub.spaces[room];
    if (what == SpaceKind.team) throw const SharingProblem('The whole team can already see this.');
    if (what == SpaceKind.mine) throw const SharingProblem('This is private to you and cannot be shared.');
    return room;
  }

  /// Lets these people see and change it.
  Future<void> add(String kind, String id, Iterable<String> userIds) async {
    final room = await _shareableRoom(kind, id);
    for (final u in userIds) {
      if (u == hub.me) continue;
      await _invite(room, u);
    }
  }

  /// Shows it to the whole team, or only to the people added (a room of its
  /// own, with only me in it at first).
  Future<void> setEveryone(String kind, String id, bool everyone) async {
    final now = await audience(kind, id);
    if (now.mineOnly) throw const SharingProblem('This is private to you and cannot be shared.');
    if (now.everyone == everyone) return;
    await hub.move(kind, id, toTeam: everyone);
  }

  /// Stops sharing with one person. Their Wren deletes it from their
  /// devices (see `forget_rooms_when_left` in the core).
  Future<void> removePerson(String kind, String id, String userId) async {
    if (userId == hub.me) throw const SharingProblem('You cannot take yourself out. Delete it instead.');
    await _remove(await _shareableRoom(kind, id), userId);
  }
}

class SharingProblem implements Exception {
  const SharingProblem(this.message);
  final String message;
  @override
  String toString() => message;
}
