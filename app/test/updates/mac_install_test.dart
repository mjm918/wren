// The real Mac swap, on a real signed release. Skipped unless you point it
// at a release's Mac zip:
//
//   gh release download <tag> -p 'Wren-*-mac.zip' -D /tmp/wren-zip
//   WREN_E2E_ZIP=/tmp/wren-zip/Wren-0.1.0-mac.zip WREN_E2E_BUILD=<build> \
//     flutter test test/updates/mac_install_test.dart
//
// Uses a copy of Wren in a temporary folder, never /Applications, and never
// opens it.
@TestOn('mac-os')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/updates/installer.dart';
import 'package:wren/updates/release.dart';

final _zip = Platform.environment['WREN_E2E_ZIP'];
final _build = int.tryParse(Platform.environment['WREN_E2E_BUILD'] ?? '');

Future<String> _unzip(String zip, String into) async {
  await Directory(into).create(recursive: true);
  final r = await Process.run('ditto', ['-x', '-k', zip, into]);
  expect(r.exitCode, 0, reason: '${r.stderr}');
  return '$into/Wren.app';
}

void main() {
  final skip = (_zip == null || _build == null) ? 'Set WREN_E2E_ZIP and WREN_E2E_BUILD to run' : null;
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('wren-mac-update-'));
  tearDown(() async => tmp.delete(recursive: true));

  Release release() => Release(version: '0', build: _build!, page: '', files: const {});

  test('a signed copy replaces itself once Wren has quit', () async {
    final running = await _unzip(_zip!, '${tmp.path}/Applications');
    final marker = File('$running/Contents/old-copy');
    await marker.writeAsString('old');
    // Stands in for the running Wren: the swap waits for it to end.
    final wren = await Process.start('sleep', ['2']);
    var quit = false;
    final installer = MacInstaller(appPath: running, pid: wren.pid, relaunch: false, quit: () => quit = true);

    expect(await installer.whyNotSelf(), isNull);
    final dir = Directory('${tmp.path}/updates/$_build')..createSync(recursive: true);
    final download = File(_zip!).copySync('${dir.path}/Wren.zip');
    final next = await installer.prepare(download, dir, release());
    await installer.installAndQuit(next);
    expect(quit, isTrue);
    expect(marker.existsSync(), isTrue, reason: 'nothing may change while Wren still runs');

    await wren.exitCode;
    // Done when the old copy (with the marker) is gone and the new one is in.
    bool swapped() => !marker.existsSync() && !Directory('$running.old').existsSync() && Directory(running).existsSync();
    for (var i = 0; i < 100 && !swapped(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(marker.existsSync(), isFalse, reason: 'the new app should be in place');
    expect(Directory('$running.old').existsSync(), isFalse);
    expect(Directory(next).existsSync(), isFalse);
    final check = await Process.run('codesign', ['--verify', '--deep', '--strict', running]);
    expect(check.exitCode, 0, reason: '${check.stderr}');
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('an unsigned copy says it cannot update itself', () async {
    final running = await _unzip(_zip!, '${tmp.path}/Applications');
    await Process.run('codesign', ['--force', '--deep', '--sign', '-', running]);
    final why = await MacInstaller(appPath: running, relaunch: false, quit: () {}).whyNotSelf();
    expect(why, contains('not signed with the Wren certificate'));
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('a new app signed by someone else is refused', () async {
    final running = await _unzip(_zip!, '${tmp.path}/Applications');
    final dir = Directory('${tmp.path}/updates/$_build')..createSync(recursive: true);
    // Re-sign a copy ad hoc and zip it, as someone else's build would be.
    final other = await _unzip(_zip!, '${tmp.path}/other');
    await Process.run('codesign', ['--force', '--deep', '--sign', '-', other]);
    final zip = '${dir.path}/Wren.zip';
    await Process.run('ditto', ['-c', '-k', '--keepParent', other, zip]);
    final installer = MacInstaller(appPath: running, relaunch: false, quit: () {});
    await expectLater(installer.prepare(File(zip), dir, release()), throwsA(isA<UpdateError>()));
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));
}
