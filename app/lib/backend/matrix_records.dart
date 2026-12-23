import 'core_streams.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../data/record_store.dart';
import '../src/rust/api/core.dart' as rust;

/// One saved change as it travels through the room.
class RecordEvent {
  const RecordEvent({required this.eventId, required this.senderId, required this.contentJson});
  final String eventId;
  final String senderId;
  final String contentJson;
}

/// The three things the store needs from a room. The real one is the Rust
/// core; tests use a room in memory.
abstract class RecordRoom {
  /// Sends a change, end-to-end encrypted. Returns its event id.
  Future<String> send(String contentJson);

  /// Every change in the room so far, oldest first.
  Future<List<RecordEvent>> load();

  /// Changes as they arrive, my own included.
  Stream<RecordEvent> watch();

  /// How many people are in the room right now.
  Stream<int> watchMembers();

  /// Deletes one of my changes for everyone: the server drops its content
  /// and every device deletes its copy.
  Future<void> redact(String eventId);
}

/// The room of the team's shared data, through the Rust core.
class RustRecordRoom implements RecordRoom {
  RustRecordRoom(this.roomId);
  final String roomId;

  static String get type => '${rust.appNamespace()}.rec';

  @override
  Future<String> send(String contentJson) => rust.sendAppEvent(roomId: roomId, eventType: type, contentJson: contentJson);

  @override
  Future<List<RecordEvent>> load() async => [
    for (final e in await rust.loadAppEvents(roomId: roomId, typePrefix: type)) RecordEvent(eventId: e.eventId, senderId: e.senderId, contentJson: e.contentJson),
  ];

  @override
  Stream<RecordEvent> watch() => rust
      .watchAppEvents(roomId: roomId, typePrefix: type)
      .quick
      .expand(
        (u) => switch (u) {
          rust.AppEventUpdate_Added(:final field0) => [RecordEvent(eventId: field0.eventId, senderId: field0.senderId, contentJson: field0.contentJson)],
          rust.AppEventUpdate_Redacted() => const <RecordEvent>[],
        },
      );

  @override
  Future<void> redact(String eventId) => rust.redactEvent(roomId: roomId, eventId: eventId);

  @override
  Stream<int> watchMembers() => rust.watchRooms().quick.map((rooms) => rooms.where((r) => r.id == roomId).firstOrNull?.joinedMembers.toInt() ?? 0).distinct();
}

/// Tasks, events, docs and the rest, saved as end-to-end encrypted events in
/// one room of the team's server. The server stores them but cannot read them.
///
/// Every change is one event: `{k: kind, id, d: data, ts}`. `d: null` means
/// deleted. When two changes hit the same record, the one with the newer `ts`
/// wins; on a tie the bigger sender id wins, so every device ends up the same.
///
/// A person who joins later cannot read what was sent before (the keys were
/// not made for them). So when someone new joins, each device sends the live
/// records it wrote once more. The `ts` stays the same, so nothing changes for
/// the others.
///
/// Deleted means deleted: when a record is deleted (or moved to another
/// room), each person's device deletes the changes that person wrote to it
/// before (Matrix redaction), so their content is gone from the server and
/// from every device in the room. Nobody needs the right to delete other
/// people's messages for this.
class MatrixRecordStore implements RecordStore {
  MatrixRecordStore({
    required this.me,
    required Future<RecordRoom> Function() openRoom,
    int Function()? clock,
    this.resendDelay = const Duration(seconds: 4),
    this.eraseDelay = const Duration(seconds: 2),
    this.onErase,
    this.passOn = const {},
  }) : _openRoom = openRoom,
       _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  @override
  final String me;
  final Future<RecordRoom> Function() _openRoom;
  final int Function() _clock;

  /// How long to wait after someone joins before sending my records again.
  final Duration resendDelay;

  /// Kinds every device sends to a newcomer, not only the device that wrote
  /// them. For what a newcomer needs at once, also when the writer is away.
  final Set<String> passOn;

  /// How long to wait after a delete before deleting my old changes of it.
  final Duration eraseDelay;

  /// Called once per deleted record when my old changes of it are deleted,
  /// for data kept elsewhere in the room (a doc's live text).
  final Future<void> Function(String kind, String id)? onErase;

  /// My changes with content, per record: (event id, ts).
  final _mine = <(String, String), List<(String, int)>>{};
  final _erased = <String>{};

  /// How often a record of a [passOn] kind arrived.
  final _heardAt = <(String, String), int>{};
  final _random = Random();
  final _erasedRecords = <(String, String)>{};
  Timer? _eraseTimer;
  bool _erasing = false;

  final _records = <String, Map<String, _Entry>>{};
  final _seen = <String>{};
  final _changes = StreamController<String>.broadcast();
  Future<RecordRoom>? _room;
  Future<void>? _ready;
  StreamSubscription<RecordEvent>? _live;
  StreamSubscription<int>? _membersSub;
  Timer? _resend;
  int _members = 0;
  bool _closed = false;

  Future<RecordRoom> _getRoom() => _room ??= _openRoom();

  /// Loads what is in the room and starts listening. Safe to call often.
  Future<void> ready() => _ready ??= _start().then((_) => _loaded = true);
  bool _loaded = false;

  /// True once the room's records are loaded.
  bool get loaded => _loaded;

  /// The kinds that changed, as they change. For a store made of many rooms.
  Stream<String> get changes => _changes.stream;

  /// The live records of one kind right now, without waiting.
  List<Record> current(String kind) => _snapshot(kind);

  /// True when this room holds a live record of [kind] with [id].
  bool holds(String kind, String id) => _records[kind]?[id]?.data != null;

  /// True when this room holds no live record at all.
  bool get empty => _records.values.every((m) => m.values.every((e) => e.data == null));

  Future<void> _start() async {
    final room = await _getRoom();
    // Listen first, so nothing that arrives while loading is lost.
    _live = room.watch().listen(_apply);
    for (final e in await room.load()) {
      _apply(e, tell: false);
    }
    for (final kind in _records.keys.toList()) {
      _changes.add(kind);
    }
    _eraseSoon();
    _membersSub = room.watchMembers().listen((n) {
      final grew = _members > 0 && n > _members;
      _members = n;
      if (grew) {
        _resend?.cancel();
        _resend = Timer(resendDelay, () => unawaited(_sendMineAgain()));
      }
    });
  }

  bool _newer(int ts, String by, _Entry old) => ts > old.ts || (ts == old.ts && by.compareTo(old.by) > 0);

  void _apply(RecordEvent e, {bool tell = true}) {
    if (_closed || !_seen.add(e.eventId)) return;
    Object? decoded;
    try {
      decoded = jsonDecode(e.contentJson);
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    final kind = decoded['k'], id = decoded['id'], ts = decoded['ts'], data = decoded['d'];
    if (kind is! String || id is! String || ts is! int) return;
    if (data != null && data is! Map<String, dynamic>) return;
    if (tell && passOn.contains(kind)) _heardAt[(kind, id)] = (_heardAt[(kind, id)] ?? 0) + 1;
    if (e.senderId == me && data != null) (_mine[(kind, id)] ??= []).add((e.eventId, ts));
    if (_put(kind, id, _Entry(data as Map<String, dynamic>?, ts, e.senderId)) && tell) _changes.add(kind);
    if (tell && (data == null || e.senderId == me)) _eraseSoon();
  }

  void _eraseSoon() {
    if (_closed || !_loaded && _ready == null) return;
    _eraseTimer?.cancel();
    _eraseTimer = Timer(eraseDelay, () => unawaited(_erase()));
  }

  /// Deletes my changes of records that are deleted now. One at a time;
  /// what fails (offline) is tried again on the next change or start.
  Future<void> _erase() async {
    if (_closed || _erasing) return;
    _erasing = true;
    try {
      final room = await _getRoom();
      for (final MapEntry(key: (kind, id), value: entry) in [
        for (final k in _records.entries)
          for (final r in k.value.entries) MapEntry((k.key, r.key), r.value),
      ]) {
        if (_closed) return;
        if (entry.data != null) continue;
        var failed = false;
        for (final (eventId, ts) in _mine[(kind, id)] ?? const <(String, int)>[]) {
          if (ts >= entry.ts || _erased.contains(eventId)) continue;
          try {
            await room.redact(eventId);
            _erased.add(eventId);
          } on Object {
            failed = true;
            break;
          }
        }
        if (failed) return;
        if (onErase != null && _erasedRecords.add((kind, id))) {
          try {
            await onErase!(kind, id);
          } on Object {
            _erasedRecords.remove((kind, id));
          }
        }
      }
    } on Object {
      // The room is not reachable now. Next time.
    } finally {
      _erasing = false;
    }
  }

  bool _put(String kind, String id, _Entry entry) {
    final map = _records.putIfAbsent(kind, () => {});
    final old = map[id];
    if (old != null && !_newer(entry.ts, entry.by, old)) return false;
    map[id] = entry;
    return true;
  }

  List<Record> _snapshot(String kind) => List.unmodifiable([
    for (final e in (_records[kind] ?? const <String, _Entry>{}).entries)
      if (e.value.data != null) Record(kind: kind, id: e.key, data: e.value.data!, updatedAt: e.value.ts, updatedBy: e.value.by),
  ]);

  @override
  Stream<List<Record>> watch(String kind) {
    late final StreamController<List<Record>> out;
    StreamSubscription<String>? sub;
    out = StreamController<List<Record>>(
      onListen: () async {
        sub = _changes.stream.where((k) => k == kind).listen((_) => out.add(_snapshot(kind)));
        try {
          await ready();
          if (!out.isClosed) out.add(_snapshot(kind));
        } on Object catch (e, st) {
          if (!out.isClosed) out.addError(e, st);
        }
      },
      onCancel: () => sub?.cancel(),
    );
    return out.stream;
  }

  @override
  Future<List<Record>> list(String kind) async {
    await ready();
    return _snapshot(kind);
  }

  Future<void> _write(String kind, String id, Map<String, dynamic>? data) async {
    await ready();
    final map = _records.putIfAbsent(kind, () => {});
    final old = map[id];
    // Always later than what I can see, even if this computer's clock is behind.
    var ts = _clock();
    if (old != null && ts <= old.ts) ts = old.ts + 1;
    final entry = _Entry(data == null ? null : Map<String, dynamic>.of(data), ts, me);
    map[id] = entry;
    _changes.add(kind);
    try {
      final room = await _getRoom();
      final eventId = await room.send(jsonEncode({'k': kind, 'id': id, 'd': data, 'ts': ts}));
      _seen.add(eventId);
      if (data != null) (_mine[(kind, id)] ??= []).add((eventId, ts));
      if (data == null) _eraseSoon();
    } on Object {
      // Not saved: show the old state again and let the caller say so.
      if (identical(map[id], entry)) {
        old == null ? map.remove(id) : map[id] = old;
        _changes.add(kind);
      }
      rethrow;
    }
  }

  @override
  Future<void> put(String kind, String id, Map<String, dynamic> data) => _write(kind, id, data);

  @override
  Future<void> remove(String kind, String id) async {
    await ready();
    if (_records[kind]?[id]?.data == null) return;
    await _write(kind, id, null);
  }

  /// Sends the live records I wrote once more, for people who just joined.
  Future<void> _sendMineAgain() async {
    if (_closed) return;
    final heard = Map.of(_heardAt);
    final room = await _getRoom();
    for (final kind in _records.keys.toList()) {
      for (final e in _records[kind]!.entries.toList()) {
        if (_closed) return;
        final v = e.value;
        if (v.by != me || v.data == null) continue;
        try {
          final eventId = await room.send(jsonEncode({'k': kind, 'id': e.key, 'd': v.data, 'ts': v.ts}));
          _seen.add(eventId);
          (_mine[(kind, e.key)] ??= []).add((eventId, v.ts));
        } on Object {
          return; // Offline. The next join tries again.
        }
      }
    }
    await _passOn(room, heard);
  }

  /// Sends others' records of the [passOn] kinds, when nobody else did. Each
  /// device waits a different time, so mostly only the first one sends.
  Future<void> _passOn(RecordRoom room, Map<(String, String), int> before) async {
    if (passOn.isEmpty) return;
    await Future<void>.delayed(resendDelay * (1 + _random.nextDouble() * 3));
    for (final kind in passOn) {
      for (final e in (_records[kind] ?? const <String, _Entry>{}).entries.toList()) {
        if (_closed) return;
        final v = e.value, key = (kind, e.key);
        if (v.by == me || v.data == null || _heardAt[key] != before[key]) continue;
        try {
          final eventId = await room.send(jsonEncode({'k': kind, 'id': e.key, 'd': v.data, 'ts': v.ts}));
          _seen.add(eventId);
          (_mine[key] ??= []).add((eventId, v.ts));
        } on Object {
          return;
        }
      }
    }
  }

  Future<void> dispose() async {
    _closed = true;
    _resend?.cancel();
    _eraseTimer?.cancel();
    await _live?.cancel();
    await _membersSub?.cancel();
    await _changes.close();
  }
}

class _Entry {
  const _Entry(this.data, this.ts, this.by);

  /// null when the record was deleted.
  final Map<String, dynamic>? data;
  final int ts;
  final String by;
}
