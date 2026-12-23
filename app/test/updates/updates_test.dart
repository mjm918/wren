// The updater: the signed update file, the download check, and the steps
// from "is there a newer build?" to "restart to update".
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';
import 'package:wren/updates/installer.dart';
import 'package:wren/updates/release.dart';
import 'package:wren/updates/updates.dart';

/// A signing key of the tests' own.
final _key = () {
  final seed = Uint8List.fromList(List.generate(32, (_) => Random.secure().nextInt(256)));
  final rnd = FortunaRandom()..seed(KeyParameter(seed));
  final gen = RSAKeyGenerator()
    ..init(ParametersWithRandom(RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64), rnd));
  final pair = gen.generateKeyPair();
  return (pair.publicKey, pair.privateKey);
}();

String get _modulus => _key.$1.modulus!.toRadixString(16);

String _signed(Map<String, dynamic> release, {RSAPrivateKey? key}) {
  final payload = jsonEncode(release);
  final signer = RSASigner(SHA256Digest(), '0609608648016503040201')
    ..init(true, PrivateKeyParameter<RSAPrivateKey>(key ?? _key.$2));
  final sig = signer.generateSignature(Uint8List.fromList(utf8.encode(payload)));
  return jsonEncode({'payload': payload, 'signature': base64Encode(sig.bytes)});
}

/// A small web server for update files and downloads.
class _Server {
  _Server._(this._http);
  final HttpServer _http;
  final Map<String, List<int>> files = {};
  final Map<String, int> status = {};
  final Map<String, int> hits = {};

  static Future<_Server> start() async {
    final s = _Server._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    s._http.listen((req) async {
      final path = req.uri.path;
      s.hits[path] = (s.hits[path] ?? 0) + 1;
      final code = s.status[path] ?? (s.files.containsKey(path) ? 200 : 404);
      req.response.statusCode = code;
      if (code == 200) req.response.add(s.files[path]!);
      await req.response.close();
    });
    return s;
  }

  String url(String path) => 'http://127.0.0.1:${_http.port}$path';
  Future<void> close() => _http.close(force: true);
}

Map<String, dynamic> _release({required int build, required String url, required List<int> bytes, String version = '0.1.0'}) => {
      'version': version,
      'build': build,
      'page': 'https://github.com/mjm918/wren/releases/tag/v$version-build.$build',
      'files': {
        'macos': {'url': url, 'size': bytes.length, 'sha256': crypto.sha256.convert(bytes).toString()},
      },
    };

class _FakeInstaller implements UpdateInstaller {
  _FakeInstaller({this.why, this.refuse});
  final String? why;

  /// What [prepare] throws, if anything.
  final String? refuse;
  String? installed;
  Release? preparedFor;

  @override
  Future<String?> whyNotSelf() async => why;
  @override
  Future<String> prepare(File file, Directory dir, Release release) async {
    if (refuse != null) throw UpdateError(refuse!);
    preparedFor = release;
    return file.path;
  }

  @override
  Future<void> installAndQuit(String prepared) async => installed = prepared;
}

void main() {
  group('signed update file', () {
    // Made by scripts/make-update-manifest.sh for build 11 and signed with
    // the real "Wren Release" key, so this checks the release job and the
    // app agree on the format and the key.
    final real = File('test/updates/signed_build11.json').readAsStringSync();

    test('a file from the release job is believed', () {
      final r = readSignedRelease(real);
      expect(r.version, '0.1.0');
      expect(r.build, 11);
      expect(r.files.keys, containsAll(['macos', 'windows-x64', 'linux-x64', 'linux-arm64']));
      expect(r.files['macos']!.name, 'Wren-0.1.0-mac.zip');
      expect(r.files['macos']!.sha256, hasLength(64));
    });

    test('a changed file is not believed', () {
      final outer = jsonDecode(real) as Map<String, dynamic>;
      outer['payload'] = (outer['payload'] as String).replaceFirst('"build":11', '"build":99');
      expect(() => readSignedRelease(jsonEncode(outer)), throwsA(isA<UpdateError>()));
    });

    test('a file signed with another key is not believed', () {
      final other = _signed(_release(build: 99, url: 'https://example.com/a.zip', bytes: [1]));
      expect(() => readSignedRelease(other), throwsA(isA<UpdateError>()));
      expect(readSignedRelease(other, modulusHex: _modulus).build, 99);
    });

    test('rubbish is not believed', () {
      expect(() => readSignedRelease('not json'), throwsA(isA<UpdateError>()));
      expect(() => readSignedRelease('{"payload":"{}","signature":"AAAA"}'), throwsA(isA<UpdateError>()));
    });
  });

  test('versions compare part by part, then by build', () {
    expect(compareVersions('0.1.0', '0.1.0'), 0);
    expect(compareVersions('0.2.0', '0.1.9'), 1);
    expect(compareVersions('0.10.0', '0.9.0'), 1);
    expect(compareVersions('1.0', '1.0.1'), -1);
    const r = Release(version: '0.1.0', build: 12, page: '', files: {});
    expect(r.isNewerThan('0.1.0', 11), isTrue);
    expect(r.isNewerThan('0.1.0', 12), isFalse);
    expect(r.isNewerThan('0.0.9', 50), isTrue);
    expect(r.isNewerThan('0.2.0', 1), isFalse);
  });

  test('each computer picks its own file', () {
    // Copies up to 0.2.0 look for "macos". They cannot take this app.
    expect(platformKey(Abi.macosArm64), 'macos-apple');
    expect(platformKey(Abi.macosX64), 'macos-apple');
    expect(platformKey(Abi.windowsX64), 'windows-x64');
    expect(platformKey(Abi.windowsArm64), 'windows-x64');
    expect(platformKey(Abi.linuxX64), 'linux-x64');
    expect(platformKey(Abi.linuxArm64), 'linux-arm64');
    expect(platformKey(Abi.androidArm64), isNull);
  });

  group('download', () {
    late _Server server;
    late Directory dir;
    final client = http.Client();
    setUp(() async {
      server = await _Server.start();
      dir = await Directory.systemTemp.createTemp('wren-update-test-');
    });
    tearDown(() async {
      await server.close();
      await dir.delete(recursive: true);
    });

    test('lands only when size and SHA-256 match', () async {
      final bytes = List.generate(300000, (i) => i % 251);
      server.files['/a.zip'] = bytes;
      final good = ReleaseFile(url: server.url('/a.zip'), size: bytes.length, sha256: crypto.sha256.convert(bytes).toString());
      final dest = File('${dir.path}/a.zip');
      final seen = <double>[];
      await downloadFile(client, good, dest, onProgress: seen.add);
      expect(await dest.readAsBytes(), bytes);
      expect(seen.last, 1.0);

      final wrongHash = ReleaseFile(url: good.url, size: bytes.length, sha256: '0' * 64);
      final dest2 = File('${dir.path}/b.zip');
      await expectLater(downloadFile(client, wrongHash, dest2), throwsA(isA<UpdateError>()));
      expect(dest2.existsSync(), isFalse);
      expect(File('${dest2.path}.part').existsSync(), isFalse);

      final tooBig = ReleaseFile(url: good.url, size: 1000, sha256: good.sha256);
      await expectLater(downloadFile(client, tooBig, dest2), throwsA(isA<UpdateError>()));
      expect(dest2.existsSync(), isFalse);
    });

    test('a missing file is an error', () async {
      final f = ReleaseFile(url: server.url('/gone.zip'), size: 1, sha256: '0' * 64);
      await expectLater(downloadFile(client, f, File('${dir.path}/x')), throwsA(isA<UpdateError>()));
    });
  });

  test('the AppImage is swapped once Wren has quit', () async {
    final dir = await Directory.systemTemp.createTemp('wren-appimage-');
    addTearDown(() => dir.delete(recursive: true));
    final target = File('${dir.path}/Wren.AppImage')..writeAsStringSync('old');
    final staged = File('${dir.path}/updates/12/Wren-0.1.0-linux-x64.AppImage')
      ..createSync(recursive: true)
      ..writeAsStringSync('new');
    final wren = await Process.start('sleep', ['1']);
    var quit = false;
    final installer = LinuxAppImageInstaller(appImage: target.path, pid: wren.pid, relaunch: false, quit: () => quit = true);
    expect(await installer.whyNotSelf(), isNull);
    final ready = await installer.prepare(staged, staged.parent, const Release(version: '0.1.0', build: 12, page: '', files: {}));
    await installer.installAndQuit(ready);
    expect(quit, isTrue);
    expect(target.readAsStringSync(), 'old', reason: 'nothing may change while Wren still runs');
    await wren.exitCode;
    for (var i = 0; i < 50 && target.readAsStringSync() == 'old'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(target.readAsStringSync(), 'new');
    expect(target.statSync().mode & 0x40, isNonZero, reason: 'runnable by its owner');
    expect(await LinuxAppImageInstaller(appImage: null).whyNotSelf(), contains('Only the AppImage'));
  }, testOn: 'mac-os || linux');

  group('from check to restart', () {
    late _Server server;
    late Directory dir;
    final bytes = utf8.encode('the new Wren');

    setUp(() async {
      server = await _Server.start();
      dir = await Directory.systemTemp.createTemp('wren-update-flow-');
      server.files['/Wren-0.1.0-mac.zip'] = bytes;
    });
    tearDown(() async {
      await server.close();
      await dir.delete(recursive: true);
    });

    ProviderContainer container(_FakeInstaller installer, {int build = 11}) {
      final env = UpdateEnv(
        enabled: true,
        url: Uri.parse(server.url('/wren-update.json')),
        client: http.Client(),
        installer: installer,
        folder: () async => Directory('${dir.path}/updates'),
        current: () async => ('0.1.0', build),
        platform: 'macos',
        keyModulus: _modulus,
        firstCheckAfter: const Duration(hours: 1),
      );
      final c = ProviderContainer(overrides: [updateEnvProvider.overrideWithValue(env)]);
      addTearDown(c.dispose);
      c.listen(updateProvider, (_, _) {});
      return c;
    }

    void publish(int build) => server.files['/wren-update.json'] =
        utf8.encode(_signed(_release(build: build, url: server.url('/Wren-0.1.0-mac.zip'), bytes: bytes)));

    test('a newer build is downloaded, checked, and swapped in on restart', () async {
      publish(12);
      final installer = _FakeInstaller();
      final c = container(installer);
      await c.read(updateProvider.notifier).check();
      final s = c.read(updateProvider);
      expect(s.stage, UpdateStage.ready, reason: s.note);
      expect(s.release!.build, 12);
      expect(installer.preparedFor!.build, 12);
      final file = File('${dir.path}/updates/12/Wren-0.1.0-mac.zip');
      expect(await file.readAsBytes(), bytes);

      await c.read(updateProvider.notifier).restartToUpdate();
      expect(installer.installed, file.path);
      expect(c.read(updateProvider).stage, UpdateStage.installing);
    });

    test('the same or an older build changes nothing', () async {
      publish(11);
      final c = container(_FakeInstaller());
      await c.read(updateProvider.notifier).check();
      expect(c.read(updateProvider).stage, UpdateStage.upToDate);
      expect(Directory('${dir.path}/updates/11').existsSync(), isFalse);
    });

    test('no update file yet means up to date', () async {
      final c = container(_FakeInstaller());
      await c.read(updateProvider.notifier).check();
      expect(c.read(updateProvider).stage, UpdateStage.upToDate);
    });

    test('a copy that cannot replace itself points to the download page', () async {
      publish(12);
      final c = container(_FakeInstaller(why: 'Only the AppImage updates itself.'));
      await c.read(updateProvider.notifier).check();
      final s = c.read(updateProvider);
      expect(s.stage, UpdateStage.manual);
      expect(s.note, 'Only the AppImage updates itself.');
      expect(Directory('${dir.path}/updates/12').existsSync(), isFalse);
    });

    test('with automatic downloads off it waits to be asked', () async {
      publish(12);
      final c = container(_FakeInstaller());
      await c.read(updateProvider.notifier).setAuto(false);
      await c.read(updateProvider.notifier).check();
      expect(c.read(updateProvider).stage, UpdateStage.available);
      await c.read(updateProvider.notifier).download();
      expect(c.read(updateProvider).stage, UpdateStage.ready);
      // The choice is kept for the next start.
      final saved = jsonDecode(File('${dir.path}/updates/settings.json').readAsStringSync());
      expect(saved, {'auto': false});
    });

    test('an update file with a wrong signature downloads nothing', () async {
      final otherKey = RSAKeyGenerator()
        ..init(ParametersWithRandom(
          RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
          FortunaRandom()..seed(KeyParameter(Uint8List(32))),
        ));
      final wrong = otherKey.generateKeyPair().privateKey;
      server.files['/wren-update.json'] =
          utf8.encode(_signed(_release(build: 12, url: server.url('/Wren-0.1.0-mac.zip'), bytes: bytes), key: wrong));
      final c = container(_FakeInstaller());
      await c.read(updateProvider.notifier).check();
      final s = c.read(updateProvider);
      expect(s.stage, UpdateStage.failed);
      expect(s.note, contains('not signed by Wren'));
      expect(Directory('${dir.path}/updates/12').existsSync(), isFalse);
    });

    test('a download that does not check out is not fetched again', () async {
      publish(12);
      final c = container(_FakeInstaller(refuse: 'The new version is signed by someone else, so it was not installed.'));
      await c.read(updateProvider.notifier).check();
      expect(c.read(updateProvider).stage, UpdateStage.manual);
      expect(c.read(updateProvider).note, contains('signed by someone else'));
      await c.read(updateProvider.notifier).check();
      expect(c.read(updateProvider).stage, UpdateStage.manual);
      expect(server.hits['/Wren-0.1.0-mac.zip'], 1);
    });

    test('a swap that did not happen is not tried again by itself', () async {
      publish(12);
      final installer = _FakeInstaller();
      final c = container(installer);
      await c.read(updateProvider.notifier).check();
      await c.read(updateProvider.notifier).restartToUpdate();
      expect(installer.installed, isNotNull);
      c.dispose();
      // Wren starts again, still build 11: the swap failed.
      final again = container(_FakeInstaller());
      await again.read(updateProvider.notifier).check();
      final s = again.read(updateProvider);
      expect(s.stage, UpdateStage.manual);
      expect(s.note, contains('could not put it in place'));
    });

    test('after an update the old download is removed', () async {
      publish(12);
      final c = container(_FakeInstaller());
      await c.read(updateProvider.notifier).check();
      await c.read(updateProvider.notifier).restartToUpdate();
      c.dispose();
      expect(Directory('${dir.path}/updates/12').existsSync(), isTrue);
      // Wren starts again on build 12: it worked.
      final again = container(_FakeInstaller(), build: 12);
      await again.read(updateProvider.notifier).check();
      expect(again.read(updateProvider).stage, UpdateStage.upToDate);
      expect(Directory('${dir.path}/updates/12').existsSync(), isFalse);
    });

    test('a finished download is used again after a restart without updating', () async {
      publish(12);
      final c = container(_FakeInstaller());
      await c.read(updateProvider.notifier).check();
      c.dispose();
      final again = container(_FakeInstaller());
      await again.read(updateProvider.notifier).check();
      expect(again.read(updateProvider).stage, UpdateStage.ready);
      expect(server.hits['/Wren-0.1.0-mac.zip'], 1);
    });

    test('a download changed on disk is thrown away, not installed', () async {
      publish(12);
      final installer = _FakeInstaller();
      final c = container(installer);
      await c.read(updateProvider.notifier).check();
      File('${dir.path}/updates/12/Wren-0.1.0-mac.zip').writeAsStringSync('swapped by someone');
      await c.read(updateProvider.notifier).restartToUpdate();
      expect(installer.installed, isNull);
      expect(c.read(updateProvider).stage, UpdateStage.failed);
      expect(Directory('${dir.path}/updates/12').existsSync(), isFalse);
    });

    test('a download that does not match fails and is tried again later', () async {
      server.files['/wren-update.json'] = utf8.encode(_signed(
          _release(build: 12, url: server.url('/Wren-0.1.0-mac.zip'), bytes: utf8.encode('something else'))));
      final c = container(_FakeInstaller());
      await c.read(updateProvider.notifier).check();
      expect(c.read(updateProvider).stage, UpdateStage.failed);
      publish(12);
      await c.read(updateProvider.notifier).check();
      expect(c.read(updateProvider).stage, UpdateStage.ready);
    });
  });
}
