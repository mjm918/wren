import 'dart:async';
import 'dart:convert';

import 'package:wren/features/board/board_link.dart';

/// A call in memory: what one sends, the others get.
class FakeBoardCall {
  final _links = <FakeBoardLink>[];
  FakeBoardLink join(String id, String name) {
    final link = FakeBoardLink._(this, id, name);
    _links.add(link);
    return link;
  }
}

class FakeBoardLink implements BoardLink {
  FakeBoardLink._(this.call, this.id, this.name);
  final FakeBoardCall call;
  final String id, name;
  final _in = StreamController<BoardMessage>.broadcast(sync: true);

  /// Everything this one sent.
  final sent = <({Map<String, dynamic> data, bool fast})>[];

  /// Quick messages get lost while this is true, like on a bad line.
  bool loseFast = false;

  @override
  Stream<BoardMessage> get messages => _in.stream;

  @override
  Future<void> send(Map<String, dynamic> data, {bool fast = false}) async {
    // Through JSON, as on the real line.
    final copy = jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
    sent.add((data: copy, fast: fast));
    if (fast && loseFast) return;
    for (final l in call._links) {
      if (l != this) l.hear(id, name, jsonDecode(jsonEncode(copy)) as Map<String, dynamic>);
    }
  }

  void hear(String from, String name, Map<String, dynamic> data) => _in.add((from: from, name: name, data: data));
}
