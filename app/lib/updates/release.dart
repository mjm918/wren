import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';

import 'update_key.dart';

/// Where the newest release's update file is. GitHub sends this address to
/// the file of whichever release is marked "latest".
const defaultUpdateUrl = 'https://github.com/mjm918/wren/releases/latest/download/wren-update.json';

/// Something went wrong while looking for or getting an update. [message]
/// is shown to people as is.
class UpdateError implements Exception {
  const UpdateError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One file of a release: the installer or app for one kind of computer.
class ReleaseFile {
  const ReleaseFile({required this.url, required this.size, required this.sha256});
  final String url;
  final int size;
  final String sha256;

  /// The file's own name, from the end of its address.
  String get name => Uri.parse(url).pathSegments.last;
}

/// A Wren release, as the signed update file describes it.
class Release {
  const Release({required this.version, required this.build, required this.page, required this.files});

  final String version;
  final int build;

  /// The release's web page, for people who download by hand.
  final String page;

  /// Keyed by [platformKey].
  final Map<String, ReleaseFile> files;

  String get label => '$version (build $build)';

  bool isNewerThan(String otherVersion, int otherBuild) {
    final byVersion = compareVersions(version, otherVersion);
    return byVersion > 0 || (byVersion == 0 && build > otherBuild);
  }
}

/// Compares versions like 1.2.3 part by part. Missing parts count as 0.
int compareVersions(String a, String b) {
  List<int> parts(String v) => v.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < 3; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d.sign;
  }
  return 0;
}

/// Which file of a release this computer needs, or null if none fits.
String? platformKey([Abi? abi]) {
  final a = abi ?? Abi.current();
  // The app signed with Apple's certificate. Up to 0.2.0 it was "macos".
  if (a == Abi.macosArm64 || a == Abi.macosX64) return 'macos-apple';
  // Windows on Arm runs the x64 build.
  if (a == Abi.windowsX64 || a == Abi.windowsArm64) return 'windows-x64';
  if (a == Abi.linuxX64) return 'linux-x64';
  if (a == Abi.linuxArm64) return 'linux-arm64';
  return null;
}

/// Reads a signed update file. Throws [UpdateError] unless it was signed
/// with the Wren key ([modulusHex], [exponent]) and reads as a release.
///
/// The file is `{"payload": "<release as JSON text>", "signature": "<base64>"}`;
/// the signature is RSA (PKCS #1 v1.5) over SHA-256 of the payload's bytes.
Release readSignedRelease(
  String body, {
  String modulusHex = wrenUpdateKeyModulus,
  int exponent = wrenUpdateKeyExponent,
}) {
  final String payload;
  final Uint8List signature;
  try {
    final outer = jsonDecode(body) as Map<String, dynamic>;
    payload = outer['payload'] as String;
    signature = base64Decode(outer['signature'] as String);
  } on Object {
    throw const UpdateError('The update file could not be read.');
  }
  final key = RSAPublicKey(BigInt.parse(modulusHex, radix: 16), BigInt.from(exponent));
  if (!_verify(utf8.encode(payload), signature, key)) {
    throw const UpdateError('The update file is not signed by Wren. Nothing was downloaded.');
  }
  try {
    final r = jsonDecode(payload) as Map<String, dynamic>;
    final files = <String, ReleaseFile>{};
    (r['files'] as Map<String, dynamic>).forEach((k, v) {
      final f = v as Map<String, dynamic>;
      final url = f['url'] as String;
      final sha = (f['sha256'] as String).toLowerCase();
      if (!url.startsWith('https://') && !url.startsWith('http://127.0.0.1')) return;
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) return;
      files[k] = ReleaseFile(url: url, size: f['size'] as int, sha256: sha);
    });
    return Release(
      version: r['version'] as String,
      build: r['build'] as int,
      page: r['page'] as String,
      files: files,
    );
  } on Object {
    throw const UpdateError('The update file could not be read.');
  }
}

bool _verify(Uint8List data, Uint8List signature, RSAPublicKey key) {
  final signer = RSASigner(SHA256Digest(), '0609608648016503040201')
    ..init(false, PublicKeyParameter<RSAPublicKey>(key));
  try {
    return signer.verifySignature(data, RSASignature(signature));
  } on Object {
    return false;
  }
}

/// Gets the update file at [url]. Null when there is none (no release has
/// one yet). Throws [UpdateError] when it cannot be reached or is not signed.
Future<Release?> fetchRelease(
  http.Client client,
  Uri url, {
  String modulusHex = wrenUpdateKeyModulus,
  int exponent = wrenUpdateKeyExponent,
}) async {
  final http.Response res;
  try {
    res = await client.get(url, headers: {'Accept': 'application/json'}).timeout(const Duration(seconds: 30));
  } on Object {
    throw const UpdateError('Could not reach GitHub to look for updates.');
  }
  if (res.statusCode == 404) return null;
  if (res.statusCode != 200) throw UpdateError('GitHub answered ${res.statusCode} when asked for updates.');
  return readSignedRelease(res.body, modulusHex: modulusHex, exponent: exponent);
}

/// Downloads [file] to [dest], reporting progress from 0 to 1. The file only
/// lands at [dest] when its size and SHA-256 match the signed update file.
Future<void> downloadFile(
  http.Client client,
  ReleaseFile file,
  File dest, {
  void Function(double progress)? onProgress,
}) async {
  final part = File('${dest.path}.part');
  final http.StreamedResponse res;
  try {
    res = await client.send(http.Request('GET', Uri.parse(file.url))).timeout(const Duration(seconds: 30));
  } on Object {
    throw const UpdateError('Could not reach GitHub to download the update.');
  }
  if (res.statusCode != 200) throw UpdateError('GitHub answered ${res.statusCode} when asked for the update.');

  final digest = _DigestCatcher();
  final hasher = crypto.sha256.startChunkedConversion(digest);
  final sink = part.openWrite();
  var got = 0;
  try {
    await for (final chunk in res.stream.timeout(const Duration(seconds: 60))) {
      got += chunk.length;
      if (got > file.size) throw const UpdateError('The download is bigger than it should be. It was thrown away.');
      sink.add(chunk);
      hasher.add(chunk);
      onProgress?.call(got / file.size);
    }
    hasher.close();
    await sink.close();
  } on Object catch (e) {
    await sink.close().catchError((_) {});
    if (await part.exists()) await part.delete();
    if (e is UpdateError) rethrow;
    throw const UpdateError('The download stopped part way. It will be tried again later.');
  }
  if (got != file.size || digest.value.toString() != file.sha256) {
    await part.delete();
    throw const UpdateError('The download does not match the signed update file. It was thrown away.');
  }
  await part.rename(dest.path);
}

/// SHA-256 of a file on disk, in hex.
Future<String> sha256OfFile(File file) async => (await crypto.sha256.bind(file.openRead()).first).toString();

class _DigestCatcher implements Sink<crypto.Digest> {
  late crypto.Digest value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}
