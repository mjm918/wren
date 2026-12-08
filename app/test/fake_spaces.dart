// An in-memory team server with many rooms, for the sharing tests.
import 'dart:async';

import 'package:wren/backend/matrix_records.dart';
import 'package:wren/backend/spaces.dart';

/// A team server in memory with many rooms. A person reads only the rooms
/// they are in, and only what was sent while they were in it (like keys).
class Server {
  final rooms = <String, ServerRoom>{};
  var _n = 0;

  ServerRoom make(SpaceKind kind, String who) {
    final r = rooms['!r${_n++}'] = ServerRoom(this, '!r${_n - 1}', kind);
    r.members.add(who);
    changed();
    return r;
  }

  final changeCtl = StreamController<void>.broadcast();
  void changed() => changeCtl.add(null);

  String send(String roomId, String who, String json) {
    final r = rooms[roomId]!;
    if (!r.members.contains(who)) throw Exception('not in the room');
    final e = RecordEvent(eventId: '\$e${_n++}', senderId: who, contentJson: json);
    r.events.add((e, Set.of(r.members)));
    r.live.add(e);
    return e.eventId;
  }
}

class ServerRoom {
  ServerRoom(this.server, this.id, this.kind);
  final Server server;
  final String id;
  final SpaceKind kind;
  final members = <String>{};
  final events = <(RecordEvent, Set<String>)>[];
  final live = StreamController<RecordEvent>.broadcast();

  /// The content of every event still on the server (redacted ones gone).
  List<String> get contents => [for (final (e, _) in events) e.contentJson];

  void add(String who) {
    members.add(who);
    server.changed();
  }

  void take(String who) {
    members.remove(who);
    server.changed();
  }
}

/// One person's view of the server.
class PersonRooms implements SpaceRooms {
  PersonRooms(this.server, this.me, this.teamId);
  final Server server;
  final String me;
  final String teamId;
  final left = <String>[];

  List<Space> _mine() => [
        for (final r in server.rooms.values)
          if (r.members.contains(me)) Space(r.id, r.kind),
      ];

  @override
  Stream<List<Space>> watch() async* {
    yield _mine();
    yield* server.changeCtl.stream.map((_) => _mine());
  }

  @override
  Future<String> create(SpaceKind kind) async => server.make(kind, me).id;

  @override
  Future<String> team() async => teamId;

  @override
  Future<void> leave(String roomId) async {
    left.add(roomId);
    server.rooms[roomId]!.take(me);
  }

  RecordRoom room(String roomId) => _PersonRoom(server, me, roomId);
}

class _PersonRoom implements RecordRoom {
  _PersonRoom(this.server, this.me, this.roomId);
  final Server server;
  final String me;
  final String roomId;
  ServerRoom get _r => server.rooms[roomId]!;

  @override
  Future<String> send(String contentJson) async => server.send(roomId, me, contentJson);
  @override
  Future<List<RecordEvent>> load() async => [
        for (final (e, readers) in _r.events)
          if (readers.contains(me)) e,
      ];
  @override
  Stream<RecordEvent> watch() => _r.live.stream.where((_) => _r.members.contains(me));
  @override
  Stream<int> watchMembers() async* {
    yield _r.members.length;
    yield* server.changeCtl.stream.map((_) => _r.members.length);
  }

  @override
  Future<void> redact(String eventId) async {
    if (!_r.members.contains(me)) throw Exception('not in the room');
    final i = _r.events.indexWhere((x) => x.$1.eventId == eventId);
    if (i < 0) return;
    if (_r.events[i].$1.senderId != me) throw Exception('only your own');
    _r.events.removeAt(i);
  }
}


SpaceSharing fakeSharing(Server server, SpacesHub h) => SpaceSharing(
      hub: h,
      members: (id) async => [for (final m in server.rooms[id]!.members) (userId: m, joined: true)],
      invite: (id, who) async => server.rooms[id]!.add(who),
      remove: (id, who) async => server.rooms[id]!.take(who),
      roomsChanged: () => server.changeCtl.stream,
    );
