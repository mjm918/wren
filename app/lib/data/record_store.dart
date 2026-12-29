import 'dart:async';

/// One saved item: a task, a calendar event, a doc, a contact note...
///
/// [data] is plain JSON. [updatedAt] is milliseconds since 1970 and is set by
/// the store. When two people change the same record, the newest write wins.
class Record {
  const Record({required this.kind, required this.id, required this.data, required this.updatedAt, this.updatedBy});

  final String kind;
  final String id;
  final Map<String, dynamic> data;
  final int updatedAt;
  final String? updatedBy;
}

/// A small shared database for one team space.
///
/// Feature code (Tasks, Calendar, Docs...) only talks to this. There are two
/// kinds behind it: [MemoryRecordStore] keeps everything in memory (demo data
/// and tests), and the real one saves every write as an end-to-end encrypted
/// event in a Matrix room, so the server never sees the content.
abstract class RecordStore {
  /// The id of the signed-in person, e.g. "@aina:example.org".
  String get me;

  /// All live records of one kind. Sends the full list again on every change.
  Stream<List<Record>> watch(String kind);

  /// The current list, once.
  Future<List<Record>> list(String kind);

  /// Creates or replaces a record.
  Future<void> put(String kind, String id, Map<String, dynamic> data);

  /// Deletes a record for everyone.
  Future<void> remove(String kind, String id);
}

class MemoryRecordStore implements RecordStore {
  MemoryRecordStore({this.me = '@me:local', int Function()? clock}) : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  @override
  final String me;
  final int Function() _clock;
  final _data = <String, Map<String, Record>>{};
  final _changes = StreamController<String>.broadcast();

  /// Fills the store without telling listeners one by one. For demo data.
  void seed(String kind, Iterable<Map<String, dynamic>> items, {String idKey = 'id'}) {
    final now = _clock();
    final map = _data.putIfAbsent(kind, () => {});
    for (final item in items) {
      final id = item[idKey] as String;
      map[id] = Record(kind: kind, id: id, data: Map<String, dynamic>.of(item), updatedAt: now, updatedBy: me);
    }
    _changes.add(kind);
  }

  List<Record> _snapshot(String kind) => List.unmodifiable(_data[kind]?.values ?? const <Record>[]);

  @override
  Stream<List<Record>> watch(String kind) => Stream.multi((c) {
        // Listens before anything is handed out: a change made right after
        // the first list must not be missed.
        final changes = _changes.stream.where((k) => k == kind).listen((_) => c.add(_snapshot(kind)), onDone: c.close);
        c
          // Nobody has to wait for this.
          ..onCancel = () {
            changes.cancel();
          }
          ..add(_snapshot(kind));
      });

  @override
  Future<List<Record>> list(String kind) async => _snapshot(kind);

  @override
  Future<void> put(String kind, String id, Map<String, dynamic> data) async {
    _data.putIfAbsent(kind, () => {})[id] =
        Record(kind: kind, id: id, data: Map<String, dynamic>.of(data), updatedAt: _clock(), updatedBy: me);
    _changes.add(kind);
  }

  @override
  Future<void> remove(String kind, String id) async {
    if (_data[kind]?.remove(id) != null) _changes.add(kind);
  }

  void dispose() => _changes.close();
}
