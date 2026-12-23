import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Somebody at the door of a meeting, or in it, without a Wren account.
@immutable
class Guest {
  const Guest({required this.id, required this.name});
  final String id;

  /// What the guest typed. Anybody can type any name, so the app always says
  /// next to it that this is a guest.
  final String name;

  /// How the call server names guests. (GUEST_PREFIX in server/guests.)
  static const prefix = 'guest:';

  @override
  bool operator ==(Object other) => other is Guest && other.id == id && other.name == name;
  @override
  int get hashCode => Object.hash(id, name);
}

/// How things stand at the door of one guest link.
@immutable
class DoorView {
  const DoorView({required this.rev, required this.hasKey, this.waiting = const []});

  factory DoorView.fromJson(Map<String, dynamic> j) => DoorView(
    rev: (j['rev'] as num).toInt(),
    hasKey: j['has_key'] == true,
    waiting: [for (final g in (j['waiting'] as List? ?? const []).cast<Map<String, dynamic>>()) Guest(id: g['id'] as String, name: g['name'] as String)],
  );

  /// Goes up with each change.
  final int rev;

  /// The server has the locked key to hand to guests who are let in.
  final bool hasKey;
  final List<Guest> waiting;
}

enum DoorTrouble {
  /// The team's server is older than guest links.
  notThere,

  /// The server does not know this door (any more), or this guest.
  unknown,

  /// Anything else: no connection, a busy server.
  other,
}

class DoorProblem implements Exception {
  const DoorProblem(this.trouble);
  final DoorTrouble trouble;
  @override
  String toString() => 'DoorProblem(${trouble.name})';
}

/// The team server's guest link service, for one meeting (server/guests).
abstract class GuestDoor {
  /// What the call server calls this meeting's room. Links are made for it.
  Future<String> room();

  /// What to send to guests, without the secret.
  String address(String linkId);

  /// Makes the door, or opens or closes it.
  Future<DoorView> put(String linkId, {required bool open});

  /// How things stand, as soon as that is not [rev] any more.
  Future<DoorView> watch(String linkId, int rev);

  Future<void> setKey(String linkId, {required String locked, required int madeAt});
  Future<void> letIn(String linkId, String guestId);

  /// Says no to a guest who waits, or takes out one who is in. True when they
  /// were in: then they know the call's key.
  Future<bool> sendAway(String linkId, String guestId);

  /// Nobody of the team is left: the meeting is over for the guests.
  Future<void> end(String linkId);
  void close();
}

class HttpGuestDoor implements GuestDoor {
  HttpGuestDoor({required String base, required Future<String> Function() pass, http.Client? client, DateTime Function()? now})
    : _base = base.replaceFirst(RegExp(r'/+$'), ''),
      _getPass = pass,
      _http = client ?? http.Client(),
      _now = now ?? DateTime.now;

  final String _base;

  /// This device's pass for the meeting's call. It proves that the person is
  /// in the meeting.
  final Future<String> Function() _getPass;
  final http.Client _http;
  final DateTime Function() _now;
  Future<String>? _pass;
  Future<void>? _ending;

  /// A pass works for about an hour. A new one is taken in good time.
  Future<String> _fresh() async {
    final had = _pass;
    if (had != null) {
      try {
        final pass = await had;
        final ends = passEnds(pass);
        if (ends == null || ends.difference(_now()) > const Duration(minutes: 5)) return pass;
      } on Object {
        // Try again below.
      }
    }
    return _pass = _getPass();
  }

  @override
  Future<String> room() async {
    try {
      return passRoom(await _fresh())!;
    } on Object {
      throw const DoorProblem(DoorTrouble.other);
    }
  }

  @override
  String address(String linkId) => '$_base/$linkId';

  Future<Map<String, dynamic>> _ask(String method, String path, {Object? body, Duration limit = const Duration(seconds: 15)}) async {
    try {
      final request = http.Request(method, Uri.parse('$_base/api/host/$path'));
      request.headers['Authorization'] = 'Bearer ${await _fresh()}';
      // A pass must never follow a redirect to another server.
      request.followRedirects = false;
      if (body != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      final reply = await http.Response.fromStream(await _http.send(request).timeout(limit)).timeout(limit);
      final said = _json(reply);
      if (reply.statusCode == 200 && said != null) return said;
      if (reply.statusCode == 401) _pass = null;
      // A server without guest links answers with a page or its own error.
      if (said == null && reply.statusCode < 500) throw const DoorProblem(DoorTrouble.notThere);
      throw DoorProblem(reply.statusCode == 404 ? DoorTrouble.unknown : DoorTrouble.other);
    } on DoorProblem {
      rethrow;
    } on Object {
      throw const DoorProblem(DoorTrouble.other);
    }
  }

  static Map<String, dynamic>? _json(http.Response reply) {
    if (!(reply.headers['content-type'] ?? '').startsWith('application/json')) return null;
    try {
      final said = jsonDecode(utf8.decode(reply.bodyBytes));
      return said is Map<String, dynamic> ? said : null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<DoorView> put(String linkId, {required bool open}) async => DoorView.fromJson(await _ask('PUT', linkId, body: {'open': open}));

  // The server holds the question open for 25 seconds.
  @override
  Future<DoorView> watch(String linkId, int rev) async => DoorView.fromJson(await _ask('GET', '$linkId?rev=$rev', limit: const Duration(seconds: 40)));

  @override
  Future<void> setKey(String linkId, {required String locked, required int madeAt}) => _ask('PUT', '$linkId/key', body: {'locked': locked, 'made': madeAt});

  @override
  Future<void> letIn(String linkId, String guestId) => _ask('POST', '$linkId/let-in/$guestId');

  @override
  Future<bool> sendAway(String linkId, String guestId) async => (await _ask('POST', '$linkId/send-away/$guestId'))['was_in'] != false;

  @override
  Future<void> end(String linkId) => _ending = _ask('POST', '$linkId/end', limit: const Duration(seconds: 5));

  // Hanging up closes the door. The word that the meeting is over still goes out.
  @override
  void close() => unawaited((_ending ?? Future<void>.value()).then((_) => _http.close(), onError: (Object _) => _http.close()));
}

/// When a pass stops working: the "exp" written in it.
DateTime? passEnds(String pass) => switch (_inside(pass)) {
  {'exp': final num exp} => DateTime.fromMillisecondsSinceEpoch(exp.toInt() * 1000),
  _ => null,
};

/// The room a pass is for.
String? passRoom(String pass) => switch (_inside(pass)) {
  {'video': {'room': final String room}} when room.isNotEmpty => room,
  _ => null,
};

Object? _inside(String pass) {
  final parts = pass.split('.');
  if (parts.length != 3) return null;
  try {
    return jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
  } on Object {
    return null;
  }
}
