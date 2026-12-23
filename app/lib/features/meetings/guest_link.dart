import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart';

String _code(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
Uint8List _bytes(String code) => base64Url.decode(base64Url.normalize(code));
Uint8List _random(Random? random, int n) {
  final r = random ?? Random.secure();
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}

/// The link that lets people without Wren ask to join one meeting.
///
/// `https://team.example.com/meet/<id>#<secret>`. The [secret] opens the key
/// of the call. Browsers do not send the part after the "#" to a server, so
/// the team's server cannot open the call's key, even though it hands it on.
@immutable
class GuestLink {
  const GuestLink({required this.id, required this.secret, this.on = true});

  /// A new link for the call that the call server knows as [room].
  factory GuestLink.fresh(String room, [Random? random]) => GuestLink(id: idFor(_random(random, 16), room), secret: _code(_random(random, 16)));

  /// The id says which call it is for: 16 random bytes, then 8 bytes of a hash
  /// of those and the room. The team can read each other's links. This way the
  /// server can refuse a link that somebody uses for another call of their
  /// own. (link_id in server/guests/src/doors.rs.)
  @visibleForTesting
  static String idFor(List<int> random, String room) => _code([
    ...random,
    ...sha256.convert([...utf8.encode('wren-guest-door:1:'), ...random, ...utf8.encode(room)]).bytes.take(8),
  ]);

  static GuestLink? fromData(Object? data) => switch (data) {
    {'id': final String id, 'secret': final String secret, 'on': final bool on} when id.isNotEmpty && secret.isNotEmpty => GuestLink(id: id, secret: secret, on: on),
    _ => null,
  };

  final String id, secret;

  /// False when somebody turned the link off: nobody new can ask to join.
  final bool on;

  Map<String, Object?> toData() => {'id': id, 'secret': secret, 'on': on};

  GuestLink turned({required bool on}) => GuestLink(id: id, secret: secret, on: on);

  /// The id in a pasted guest link. Null when [typed] is not one.
  static String? idIn(String typed) => RegExp(r'/meet/([A-Za-z0-9_-]{16,64})(?:#|$)').firstMatch(typed.trim())?.group(1);

  @override
  bool operator ==(Object other) => other is GuestLink && other.id == id && other.secret == secret && other.on == on;
  @override
  int get hashCode => Object.hash(id, secret, on);

  /// Not the secret: this can end up in a log.
  @override
  String toString() => 'GuestLink($id, ${on ? 'on' : 'off'})';
}

/// Locks the call's key and the meeting's name with the secret of [link].
/// The guest's browser opens it in server/guests/web/src/lock.ts.
///
/// AES-128-GCM: 12 random bytes, then the locked text with its 16 byte tag,
/// as base64url. The link's id is bound in, so a lock made for one link
/// cannot be passed off as another's.
String lockForGuests(GuestLink link, {required String key, required String title, Random? random}) {
  final iv = _random(random, 12);
  final open = Uint8List.fromList(utf8.encode(jsonEncode({'k': key, 't': title})));
  return _code([...iv, ..._gcm(link, iv, lock: true).process(open)]);
}

/// Opens what [lockForGuests] locked. Throws when it was not made for [link].
({String key, String title}) unlockForGuests(GuestLink link, String locked) {
  final box = _bytes(locked);
  final open = _gcm(link, box.sublist(0, 12), lock: false).process(box.sublist(12));
  final said = jsonDecode(utf8.decode(open)) as Map<String, dynamic>;
  return (key: said['k'] as String, title: said['t'] as String);
}

GCMBlockCipher _gcm(GuestLink link, Uint8List iv, {required bool lock}) =>
    GCMBlockCipher(AESEngine())..init(lock, AEADParameters(KeyParameter(_bytes(link.secret)), 128, iv, Uint8List.fromList(utf8.encode('wren-guest-key:1:${link.id}'))));
