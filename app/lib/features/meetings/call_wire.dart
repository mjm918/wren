import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Small messages between the devices in a call: chat, captions, the board,
/// remote control.
///
/// They are locked here, with a key made from the call's own secret. The call
/// server passes them on but cannot read them, and cannot make one up: what
/// does not open with the call's secret, or says it is from someone else, is
/// dropped. (The call library alone would also take unlocked messages.)
///
/// The guest page does the same in `server/guests/web/src/wire.ts`; the two
/// must stay alike.
///
/// Lock: AES-256-GCM. Key: HKDF-SHA256 of the call's secret, salt
/// "wren.call.wire". The sender's id is bound to it. A locked message is cut
/// into pieces the call server takes: `1 | id (8) | piece (2) | count (2) | part`.
class CallWire {
  CallWire(String secret) : _keys = [_keyFrom(secret)];

  static const maxPiece = 12000;

  /// One message may not be larger than this, so nobody can fill the memory.
  static const maxMessage = 4 * 1024 * 1024;
  static const _head = 13;

  /// The key now, and the one before it: a message can cross a key change.
  final List<Uint8List> _keys;
  final _random = Random.secure();
  final _parts = <String, _Parts>{};
  final _seen = <String>{};

  void newSecret(String secret) {
    final key = _keyFrom(secret);
    if (_same(key, _keys.first)) return;
    _keys.insert(0, key);
    if (_keys.length > 2) _keys.removeLast();
  }

  static bool _same(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Uint8List _keyFrom(String secret) {
    final h = HKDFKeyDerivator(SHA256Digest())..init(HkdfParameters(utf8.encode(secret), 32, utf8.encode('wren.call.wire'), Uint8List(0)));
    final out = Uint8List(32);
    h.deriveKey(null, 0, out, 0);
    return out;
  }

  Uint8List _bytes(int n) => Uint8List.fromList([for (var i = 0; i < n; i++) _random.nextInt(256)]);

  static GCMBlockCipher _cipher(bool lock, Uint8List key, Uint8List nonce, String from) =>
      GCMBlockCipher(AESEngine())..init(lock, AEADParameters(KeyParameter(key), 128, nonce, utf8.encode(from)));

  /// Locks a message from me ([from]) and cuts it into pieces to send.
  List<Uint8List> lock(String from, String topic, Map<String, dynamic> data) {
    final nonce = _bytes(12);
    final plain = utf8.encode(jsonEncode({'t': topic, 'd': data}));
    final locked = _cipher(true, _keys.first, nonce, from).process(plain);
    final whole = (BytesBuilder(copy: false)..add(nonce)..add(locked)).takeBytes();
    if (whole.length > maxMessage) throw const FormatException('This is too large to send in a call.');
    final id = _bytes(8);
    final count = (whole.length / maxPiece).ceil();
    return [
      for (var i = 0; i < count; i++)
        (BytesBuilder(copy: false)
              ..addByte(1)
              ..add(id)
              ..add([i >> 8, i & 255, count >> 8, count & 255])
              ..add(Uint8List.sublistView(whole, i * maxPiece, min(whole.length, (i + 1) * maxPiece))))
            .takeBytes(),
    ];
  }

  /// Takes one piece from [from]. Returns the message when it is complete and
  /// really from them, else null.
  (String topic, Map<String, dynamic> data)? open(String from, List<int> piece) {
    if (piece.length <= _head || piece[0] != 1) return null;
    final id = '$from/${base64Encode(piece.sublist(1, 9))}';
    final i = piece[9] << 8 | piece[10], count = piece[11] << 8 | piece[12];
    if (count == 0 || i >= count || count * maxPiece > maxMessage + maxPiece || _seen.contains(id)) return null;
    final Uint8List whole;
    if (count == 1) {
      whole = Uint8List.fromList(piece.sublist(_head));
    } else {
      final p = _parts.putIfAbsent(id, () => _Parts(count));
      if (p.count != count) return null;
      p.got[i] = piece.sublist(_head);
      if (p.got.length < count) {
        // Half messages that never got finished do not pile up.
        while (_parts.length > 64) {
          _parts.remove(_parts.keys.first);
        }
        return null;
      }
      _parts.remove(id);
      whole = Uint8List.fromList([for (var n = 0; n < count; n++) ...p.got[n]!]);
    }
    if (whole.length < 12 + 16) return null;
    for (final key in _keys) {
      try {
        final plain = _cipher(false, key, Uint8List.sublistView(whole, 0, 12), from).process(Uint8List.sublistView(whole, 12));
        final m = jsonDecode(utf8.decode(plain));
        if (m is! Map || m['t'] is! String || m['d'] is! Map<String, dynamic>) return null;
        // Each message counts once, also when the server sends it again.
        _seen.add(id);
        if (_seen.length > 20000) _seen.remove(_seen.first);
        return (m['t'] as String, m['d'] as Map<String, dynamic>);
      } on InvalidCipherTextException {
        continue;
      } on Object {
        return null;
      }
    }
    return null;
  }
}

class _Parts {
  _Parts(this.count);
  final int count;
  final got = <int, List<int>>{};
}

/// Locks messages with a secret that not everybody in the call has. The call
/// server hands every message to everyone, also one that is meant for a
/// single person, and guests have the call's own key.
class SealedBox {
  SealedBox(List<int> secret, String use) : _key = _derive(secret, use);

  final Uint8List _key;
  final _random = Random.secure();

  static Uint8List _derive(List<int> secret, String use) {
    final h = HKDFKeyDerivator(SHA256Digest())..init(HkdfParameters(Uint8List.fromList(secret), 32, utf8.encode('wren.call.sealed'), utf8.encode(use)));
    final out = Uint8List(32);
    h.deriveKey(null, 0, out, 0);
    return out;
  }

  String lock(String from, Map<String, dynamic> data) {
    final nonce = Uint8List.fromList([for (var i = 0; i < 12; i++) _random.nextInt(256)]);
    final locked = CallWire._cipher(true, _key, nonce, from).process(utf8.encode(jsonEncode(data)));
    return base64Encode((BytesBuilder(copy: false)..add(nonce)..add(locked)).takeBytes());
  }

  /// Null when it was not locked with this secret by [from].
  Map<String, dynamic>? open(String from, Object? sealed) {
    if (sealed is! String) return null;
    try {
      final all = base64Decode(sealed);
      if (all.length < 12 + 16) return null;
      final m = jsonDecode(utf8.decode(CallWire._cipher(false, _key, Uint8List.sublistView(all, 0, 12), from).process(Uint8List.sublistView(all, 12))));
      return m is Map<String, dynamic> ? m : null;
    } on Object {
      return null;
    }
  }
}

/// Lets two devices agree on a secret only they know, over messages that
/// everyone can read (Diffie-Hellman on the curve P-256). Used once each.
class PairKey {
  PairKey() {
    final bytes = Random.secure();
    final random = FortunaRandom()..seed(KeyParameter(Uint8List.fromList([for (var i = 0; i < 32; i++) bytes.nextInt(256)])));
    final pair = (ECKeyGenerator()..init(ParametersWithRandom(ECKeyGeneratorParameters(_curve), random))).generateKeyPair();
    _mine = pair.privateKey;
    public = base64Encode(pair.publicKey.Q!.getEncoded(false));
  }

  static final _curve = ECCurve_secp256r1();
  late final ECPrivateKey _mine;

  /// To send to the other device.
  late final String public;

  /// The box both sides get. Null when [other] is no proper key.
  SealedBox? agree(Object? other, String use) {
    if (other is! String) return null;
    try {
      final q = _curve.curve.decodePoint(base64Decode(other));
      if (q == null || q.isInfinity || !_onCurve(q)) return null;
      final shared = (ECDHBasicAgreement()..init(_mine)).calculateAgreement(ECPublicKey(q, _curve));
      final hex = shared.toRadixString(16).padLeft(64, '0');
      final secret = [for (var i = 0; i < 64; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
      final keys = [public, other]..sort();
      return SealedBox(secret, '$use/${keys.join('/')}');
    } on Object {
      return null;
    }
  }

  static bool _onCurve(ECPoint q) {
    final x = q.x!, y = q.y!;
    return y.square() == x.square() * x + _curve.curve.a! * x + _curve.curve.b!;
  }
}
