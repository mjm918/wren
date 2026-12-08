import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;

import '../features/docs/doc_live.dart';
import '../features/docs/docs_repository.dart';
import '../src/rust/api/core.dart' as rust;
import '../src/rust/api/docs.dart' as live;
import 'core_streams.dart';
import 'spaces.dart';
import 'team.dart' show colorFor, nameFor;

/// Where the live updates of docs travel: encrypted events in each doc's own
/// room, so only the people the doc is shared with can read them.
///
/// Content: `{d: docId, u: base64 bytes}`. Big updates (the first state of a
/// long doc) are cut in parts: `{d, c: chunk id, i, n, p: base64 part}`,
/// because one event may hold at most 64 KB.
///
/// Who is in the doc, and where their cursor is, goes as signals: short
/// messages encrypted for each device of the people in the room, not stored
/// in the room (`{d, c: {a, o, b, e} or null, hi, bye}`). Nobody gets these
/// when nobody else has the doc open, apart from a hello, a beat every 30
/// seconds and a goodbye.
class RustDocLive implements DocLiveSession {
  RustDocLive._(this.roomId, this.docId);

  final String roomId;
  final String docId;

  static String get type => '${rust.appNamespace()}.doc.u';

  /// Signals about who is here and where their cursor is.
  static String get hereType => '${rust.appNamespace()}.doc.here';

  /// At most this often a moving cursor is sent.
  static const cursorEvery = Duration(milliseconds: 250);

  /// A beat while the doc is open, and how long without one means gone.
  static const beatEvery = Duration(seconds: 30);
  static const goneAfter = Duration(seconds: 75);

  /// Raw bytes per event part. Base64 makes it a third bigger.
  static const partSize = 30 * 1024;

  /// Opens the live copy of a doc. Null when the doc has no room of its own.
  static Future<RustDocLive?> open({required SpacesHub hub, required String docId, required Map<String, dynamic> saved}) async {
    await hub.list(DocKinds.doc);
    final room = hub.roomOf(DocKinds.doc, docId);
    if (room == null) return null;
    final s = RustDocLive._(room, docId);
    try {
      await s._start(saved);
      s._startPresence();
    } on Object {
      await s.close();
      rethrow;
    }
    return s;
  }

  late live.LiveDoc _doc;
  Map<String, dynamic>? _start0;
  final _seen = <String>{};
  final _chunks = <String, Map<int, String>>{};
  final _remote = StreamController<LiveChange>.broadcast();
  final _sending = ValueNotifier(false);
  final _queue = <Uint8List>[];
  StreamSubscription<rust.AppEventUpdate>? _sub;
  Timer? _retry;
  bool _loaded = false, _closed = false, _busy = false;
  void Function()? _beforeRemote;
  final _early = <rust.AppEvent>[];

  Future<void> _start(Map<String, dynamic> saved) async {
    // Listen first, so nothing sent while loading is lost.
    _sub = rust.watchAppEvents(roomId: roomId, typePrefix: type).quick.listen((u) {
      if (u case rust.AppEventUpdate_Added(:final field0)) {
        _loaded ? _onEvent(field0) : _early.add(field0);
      }
    });
    final events = await rust.loadAppEvents(roomId: roomId, typePrefix: type);
    final parts = <Uint8List>[];
    for (final e in [...events, ..._early]) {
      final bytes = _read(e);
      if (bytes != null) parts.add(bytes);
    }
    _early.clear();
    if (parts.isEmpty) {
      // Never edited together yet: the saved text is the start. Two people
      // who do this at once from the same text make the same bytes.
      final seed = live.LiveDoc.seed(docId: docId, json: jsonEncode(saved));
      _doc = live.LiveDoc.open(parts: [if (seed.isNotEmpty) seed]);
      if (seed.isNotEmpty) _send(seed);
    } else {
      _doc = live.LiveDoc.open(parts: parts);
      _start0 = jsonDecode(_doc.document()) as Map<String, dynamic>;
    }
    _loaded = true;
  }

  /// The bytes of an event once all its parts are here; null otherwise.
  Uint8List? _read(rust.AppEvent e) {
    if (!_seen.add(e.eventId)) return null;
    Object? c;
    try {
      c = jsonDecode(e.contentJson);
    } on FormatException {
      return null;
    }
    if (c is! Map || c['d'] != docId) return null;
    try {
      if (c['u'] is String) return base64Decode(c['u'] as String);
      final id = c['c'], i = c['i'], n = c['n'], p = c['p'];
      if (id is! String || i is! int || n is! int || p is! String || n <= 0 || n > 4096) return null;
      final got = _chunks.putIfAbsent(id, () => {})..[i] = p;
      if (got.length < n) return null;
      _chunks.remove(id);
      return base64Decode([for (var k = 0; k < n; k++) got[k] ?? ''].join());
    } on FormatException {
      return null;
    }
  }

  void _onEvent(rust.AppEvent e) {
    if (_closed) return;
    final bytes = _read(e);
    if (bytes == null) return;
    // Edits not handed over yet go first, so the steps fit the editor.
    _beforeRemote?.call();
    final result = _doc.import_(bytes: bytes);
    if (result.steps.isEmpty) return;
    _remote.add(LiveChange([for (final s in result.steps) _step(s)], jsonDecode(result.document) as Map<String, dynamic>));
  }

  static LiveStep _step(live.DocStep s) => LiveStep(
    s.kind,
    s.id,
    parent: s.parent,
    after: s.after,
    block: s.block == null ? null : jsonDecode(s.block!) as Map<String, dynamic>,
    ops: [for (final o in s.ops) LiveTextOp(o.kind, n: o.n, text: o.text, attrs: o.attrs == '{}' ? null : (jsonDecode(o.attrs) as Map).cast<String, dynamic>())],
  );

  void _send(Uint8List bytes) {
    _queue.add(bytes);
    unawaited(_flush());
  }

  Future<void> _flush() async {
    if (_busy || _closed) return;
    _busy = true;
    _sending.value = _queue.isNotEmpty;
    try {
      while (_queue.isNotEmpty && !_closed) {
        final bytes = _queue.first;
        for (final content in _contents(bytes)) {
          _seen.add(await rust.sendAppEvent(roomId: roomId, eventType: type, contentJson: jsonEncode(content)));
        }
        _queue.removeAt(0);
      }
    } on Object catch (e) {
      // Offline: try again in a moment. Nothing is lost; the order stays.
      debugPrint('docs: an edit is waiting to be sent: $e');
      _retry?.cancel();
      _retry = Timer(const Duration(seconds: 5), () => unawaited(_flush()));
    } finally {
      _busy = false;
      if (!_closed) _sending.value = _queue.isNotEmpty;
    }
  }

  List<Map<String, Object>> _contents(Uint8List bytes) {
    if (bytes.length <= partSize) {
      return [
        {'d': docId, 'u': base64Encode(bytes)},
      ];
    }
    final id = '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${bytes.length}';
    final n = (bytes.length / partSize).ceil();
    return [
      for (var i = 0; i < n; i++) {'d': docId, 'c': id, 'i': i, 'n': n, 'p': base64Encode(bytes.sublist(i * partSize, ((i + 1) * partSize).clamp(0, bytes.length)))},
    ];
  }

  // ------------------------------------------------------------ presence

  final _peers = ValueNotifier<List<LivePeer>>(const []);
  final _peerMap = <String, (LivePeer, DateTime)>{};
  final _names = <String, String>{};
  DateTime _namesAt = DateTime.fromMillisecondsSinceEpoch(0);
  CursorMark? _mine;
  DateTime _cursorSent = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _cursorTimer, _beat, _sweep, _reply;
  StreamSubscription<rust.Signal>? _signals;

  void _startPresence() {
    _signals = rust.watchSignals(roomId: roomId, typePrefix: hereType).quick.listen(_onSignal, onError: (Object e) => debugPrint('docs: no cursors: $e'));
    unawaited(_loadNames());
    _sendHere(hello: true);
    _beat = Timer.periodic(beatEvery, (_) => _sendHere());
    _sweep = Timer.periodic(const Duration(seconds: 10), (_) => _expire());
  }

  Future<void> _loadNames() async {
    _namesAt = DateTime.now();
    try {
      for (final m in await rust.roomMembers(roomId: roomId)) {
        _names[m.userId] = nameFor(m.userId, m.displayName);
      }
      _publish();
    } on Object {
      // The names come from the ids until the next try.
    }
  }

  Map<String, Object?>? _mark(CursorMark? m) => m == null ? null : {'a': m.id, 'o': m.offset, 'b': m.endId, 'e': m.endOffset};

  static CursorMark? _readMark(Object? c) {
    if (c is! Map) return null;
    final a = c['a'], o = c['o'], b = c['b'], e = c['e'];
    if (a is! String || o is! int || o < 0) return null;
    return (id: a, offset: o, endId: b is String ? b : a, endOffset: e is int && e >= 0 ? e : o);
  }

  void _sendHere({bool hello = false, bool bye = false}) {
    if (_closed && !bye) return;
    final content = <String, Object?>{'d': docId, 'c': bye ? null : _mark(_mine), if (hello) 'hi': true, if (bye) 'bye': true};
    _cursorSent = DateTime.now();
    unawaited(
      rust.sendSignal(roomId: roomId, eventType: hereType, contentJson: jsonEncode(content)).then<void>((_) {}, onError: (Object e) {
        debugPrint('docs: a cursor was not sent: $e');
      }),
    );
  }

  @override
  void cursor(CursorMark? mark) {
    if (_closed || mark == _mine) return;
    _mine = mark;
    // Nobody else here: nothing to tell.
    if (_peerMap.isEmpty) return;
    final wait = cursorEvery - DateTime.now().difference(_cursorSent);
    if (wait <= Duration.zero) {
      _cursorTimer?.cancel();
      _sendHere();
    } else {
      _cursorTimer ??= Timer(wait, () {
        _cursorTimer = null;
        _sendHere();
      });
    }
  }

  void _onSignal(rust.Signal s) {
    if (_closed) return;
    Object? c;
    try {
      c = jsonDecode(s.contentJson);
    } on FormatException {
      return;
    }
    if (c is! Map || c['d'] != docId) return;
    final key = '${s.senderId}|${s.senderDevice}';
    if (c['bye'] == true) {
      if (_peerMap.remove(key) != null) _publish();
      return;
    }
    if (!_names.containsKey(s.senderId) && DateTime.now().difference(_namesAt) > const Duration(seconds: 10)) unawaited(_loadNames());
    final mark = _readMark(c['c']);
    final old = _peerMap[key]?.$1;
    final moved = old == null || old.cursor != mark;
    _peerMap[key] = (
      LivePeer(
        key: key,
        userId: s.senderId,
        name: _names[s.senderId] ?? nameFor(s.senderId, null),
        color: Color(colorFor(s.senderId)),
        cursor: mark,
        movedAt: moved && mark != null ? DateTime.now() : (old?.movedAt ?? DateTime.fromMillisecondsSinceEpoch(0)),
      ),
      DateTime.now(),
    );
    _publish();
    // Someone just opened it: tell them where I am, once, soon.
    if (c['hi'] == true) {
      _reply?.cancel();
      _reply = Timer(const Duration(milliseconds: 300), _sendHere);
    }
  }

  void _expire() {
    final now = DateTime.now();
    final before = _peerMap.length;
    _peerMap.removeWhere((_, v) => now.difference(v.$2) > goneAfter);
    if (_peerMap.length != before) _publish();
  }

  void _publish() {
    if (_closed) return;
    final list = [
      for (final (p, _) in _peerMap.values)
        LivePeer(key: p.key, userId: p.userId, name: _names[p.userId] ?? p.name, color: p.color, cursor: p.cursor, movedAt: p.movedAt),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _peers.value = List.unmodifiable(list);
  }

  @override
  ValueListenable<List<LivePeer>> get peers => _peers;

  @override
  Map<String, dynamic>? get start => _start0;

  @override
  void local(Map<String, dynamic> json) {
    if (_closed || !_loaded) return;
    final bytes = _doc.local(json: jsonEncode(json));
    if (bytes != null && bytes.isNotEmpty) _send(bytes);
  }

  @override
  bool get idsAdded => _loaded && _doc.idsAdded();

  @override
  Map<String, dynamic> get document => jsonDecode(_doc.document()) as Map<String, dynamic>;

  @override
  Stream<LiveChange> get remote => _remote.stream;

  @override
  set beforeRemote(void Function()? f) => _beforeRemote = f;

  @override
  ValueListenable<bool> get sending => _sending;

  @override
  Future<void> close() async {
    if (_closed) return;
    // What is still waiting gets one last try.
    if (_queue.isNotEmpty) await _flush().timeout(const Duration(seconds: 5), onTimeout: () {});
    // Tell the others I left, so my cursor goes at once.
    if (_loaded) _sendHere(bye: true);
    _closed = true;
    _retry?.cancel();
    for (final t in [_cursorTimer, _beat, _sweep, _reply]) {
      t?.cancel();
    }
    unawaited(_signals?.cancel());
    unawaited(_sub?.cancel());
    await _remote.close();
    if (_loaded) _doc.dispose();
  }
}
