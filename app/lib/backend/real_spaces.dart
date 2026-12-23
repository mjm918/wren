import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../src/rust/api/core.dart' as rust;
import '../features/docs/docs_repository.dart' show DocKinds;
import '../features/signin/signin_controller.dart';
import 'real.dart' show teamRoomProvider;
import 'core_streams.dart';
import 'live_docs.dart' show RustDocLive;
import 'matrix_records.dart';
import 'spaces.dart';
import 'team.dart' show ensureTeamBasics;

/// The rooms of lists, calendars, docs and my own room, on the team's server.
class RustSpaceRooms implements SpaceRooms {
  RustSpaceRooms({required this.me, required Future<String> teamRoom}) : _team = teamRoom;

  final String me;
  final Future<String> _team;
  final _tried = <String>{};

  String get _ns => rust.appNamespace();

  @override
  Stream<List<Space>> watch() => rust.watchRooms().quick.map((rooms) {
    for (final r in rooms) {
      if (r.isInvite) _maybeAccept(r);
    }
    return [
      for (final r in rooms)
        if (!r.isInvite)
          if (SpaceKind.ofType(r.roomType, _ns) case final kind? when kind != SpaceKind.meeting) Space(r.id, kind),
    ];
  });

  /// Someone shared a list, calendar or doc: take the invite, so it shows up.
  /// Only from people of my own server; anything else waits.
  void _maybeAccept(rust.RoomSummary r) {
    final kind = SpaceKind.ofType(r.roomType, _ns);
    if (kind == null || !kind.shareable || kind == SpaceKind.meeting || !_tried.add(r.id)) return;
    unawaited(() async {
      try {
        final myServer = me.split(':').skip(1).join(':');
        try {
          final people = await rust.roomMembers(roomId: r.id);
          if (people.any((m) => m.userId.split(':').skip(1).join(':') != myServer)) return;
        } on Object {
          // The list may not be readable before joining. The team's server
          // does not talk to other servers, so the invite is from a teammate.
        }
        await rust.acceptInvite(roomId: r.id);
      } on Object catch (e) {
        _tried.remove(r.id);
        debugPrint('spaces: could not take an invite: $e');
      }
    }());
  }

  @override
  Future<String> create(SpaceKind kind) =>
      // No name: room names are not encrypted, and the server should not
      // learn what a list or doc is called.
      rust.createRoom(name: '', inviteUserIds: const [], roomType: '$_ns.${kind.typeName}');

  @override
  Future<String> team() => _team;

  @override
  Future<void> leave(String roomId) => rust.leaveRoom(roomId: roomId);
}

/// Every list, calendar and doc I can see, from all their rooms. Null while
/// signed out.
final spacesHubProvider = Provider<SpacesHub?>((ref) {
  final account = ref.watch(sessionProvider);
  final team = ref.watch(teamRoomProvider);
  if (account == null || team == null) return null;
  final hub = SpacesHub(
    me: account.userId,
    rooms: RustSpaceRooms(me: account.userId, teamRoom: team),
    roomFor: RustRecordRoom.new,
    eraseExtra: (roomId, kind, id) => eraseDocText(roomId: roomId, me: account.userId, kind: kind, id: id),
  );
  ref.onDispose(hub.dispose);
  unawaited(wipeRoomsWhenLeft().then<void>((_) {}, onError: (Object e) => debugPrint('spaces: could not wipe old rooms: $e')));
  // A new team gets its team calendar. Older versions kept folders and
  // stars in the team room: those move to my own room.
  unawaited(ensureTeamBasics(hub));
  unawaited(hub.tidy().then<void>((_) {}, onError: (Object _) {}));
  return hub;
});

/// Taken out of a list, calendar or doc (or left it): this device wipes it,
/// and the server forgets it for me. Returns the rooms wiped right away.
Future<List<String>> wipeRoomsWhenLeft() {
  final ns = rust.appNamespace();
  return rust.forgetRoomsWhenLeft(roomTypes: [for (final k in const [SpaceKind.list, SpaceKind.calendar, SpaceKind.doc, SpaceKind.board]) '$ns.${k.typeName}']);
}

/// Sharing lists, calendars and docs with people. Null while signed out.
final spaceSharingProvider = Provider<SpaceSharing?>((ref) {
  final hub = ref.watch(spacesHubProvider);
  if (hub == null) return null;
  return SpaceSharing(
    hub: hub,
    members: (roomId) async => [for (final m in await rust.roomMembers(roomId: roomId)) (userId: m.userId, joined: m.isJoined)],
    invite: (roomId, userId) => rust.invite(roomId: roomId, userId: userId),
    remove: (roomId, userId) => rust.removeMember(roomId: roomId, userId: userId),
    roomsChanged: () => rust.watchRooms().quick.map((_) {}),
  );
});

/// A doc that left a room (deleted, or moved to another room): deletes the
/// live text I wrote to it there, so it is gone from the server and from
/// everyone's devices in that room.
Future<void> eraseDocText({required String roomId, required String me, required String kind, required String id}) async {
  if (kind != DocKinds.doc) return;
  final events = await rust.loadAppEvents(roomId: roomId, typePrefix: RustDocLive.type);
  for (final e in events) {
    if (e.senderId != me) continue;
    try {
      if ((jsonDecode(e.contentJson) as Map)['d'] != id) continue;
    } on Object {
      continue;
    }
    await rust.redactEvent(roomId: roomId, eventId: e.eventId);
  }
}
