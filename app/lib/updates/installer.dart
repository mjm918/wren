import 'dart:io';

import 'release.dart';

/// Puts a downloaded release in place of the running copy of Wren.
abstract class UpdateInstaller {
  /// Why this copy cannot replace itself (shown to people), or null if it can.
  Future<String?> whyNotSelf();

  /// Gets the downloaded [file] ready to be swapped in, inside [dir], and
  /// checks it. Returns what [installAndQuit] needs.
  Future<String> prepare(File file, Directory dir, Release release);

  /// Starts the swap, which waits until Wren has quit, and quits Wren.
  Future<void> installAndQuit(String prepared);

  /// The installer for this computer.
  static UpdateInstaller forThisComputer() {
    if (Platform.isMacOS) return MacInstaller();
    if (Platform.isWindows) return WindowsInstaller();
    if (Platform.isLinux) return LinuxAppImageInstaller();
    return const NoInstaller('This computer cannot update Wren by itself.');
  }
}

/// For copies that cannot replace themselves: people download by hand.
class NoInstaller implements UpdateInstaller {
  const NoInstaller(this.reason);
  final String reason;
  @override
  Future<String?> whyNotSelf() async => reason;
  @override
  Future<String> prepare(File file, Directory dir, Release release) => throw UpdateError(reason);
  @override
  Future<void> installAndQuit(String prepared) => throw UpdateError(reason);
}

/// Quits right away. Wren keeps nothing in memory that is not saved already.
void _quit() => exit(0);

Future<bool> _canWriteIn(Directory dir) async {
  final probe = File('${dir.path}/.wren-update-${DateTime.now().microsecondsSinceEpoch}');
  try {
    await probe.writeAsString('');
    await probe.delete();
    return true;
  } on Object {
    return false;
  }
}

/// Mac: unzips the new Wren.app, checks it is signed with the same
/// certificate as the running one (so the Keychain, microphone and camera
/// still trust it), then swaps the two app folders once Wren has quit.
class MacInstaller implements UpdateInstaller {
  MacInstaller({String? appPath, int? pid, this.relaunch = true, void Function()? quit})
      : appPath = appPath ?? _runningApp(),
        pid = pid ?? 0,
        _onQuit = quit ?? _quit;

  /// The running Wren.app, or null when Wren does not run from one.
  final String? appPath;
  final int pid;
  final bool relaunch;
  final void Function() _onQuit;

  static String? _runningApp() {
    // …/Wren.app/Contents/MacOS/Wren
    final exe = File(Platform.resolvedExecutable);
    final app = exe.parent.parent.parent.path;
    return app.endsWith('.app') ? app : null;
  }

  int get _pid => pid == 0 ? _ownPid : pid;

  /// The running app's designated requirement: Wren, from the same Apple
  /// developer team. For example `identifier "com.wren.desktop" and anchor
  /// apple generic and … certificate leaf[subject.OU] = …`.
  Future<String?> _requirement(String app) async {
    final r = await Process.run('codesign', ['-d', '-r-', app]);
    final out = '${r.stdout}\n${r.stderr}';
    final m = RegExp(r'designated => (.+)').firstMatch(out);
    return m?.group(1)?.trim();
  }

  @override
  Future<String?> whyNotSelf() async {
    final app = appPath;
    if (app == null) return 'Wren is not running from an app, so it cannot replace itself.';
    if (app.contains('/AppTranslocation/') || app.startsWith('/Volumes/')) {
      return 'Move Wren to the Applications folder first. Then it can update itself.';
    }
    if (!await _canWriteIn(Directory(app).parent)) {
      return 'Wren cannot write in ${Directory(app).parent.path}, so it cannot replace itself.';
    }
    final req = await _requirement(app);
    if (req == null || !req.contains('certificate leaf')) {
      return 'This copy is not signed with the Wren certificate, so it cannot update itself.';
    }
    return null;
  }

  @override
  Future<String> prepare(File file, Directory dir, Release release) async {
    final out = Directory('${dir.path}/unpacked');
    if (await out.exists()) await out.delete(recursive: true);
    await out.create(recursive: true);
    final unzip = await Process.run('ditto', ['-x', '-k', file.path, out.path]);
    if (unzip.exitCode != 0) throw const UpdateError('The new version could not be unpacked.');
    final apps = out.listSync().whereType<Directory>().where((d) => d.path.endsWith('.app')).toList();
    if (apps.length != 1) throw const UpdateError('The download has no Wren app in it.');
    final next = apps.single.path;

    final whole = await Process.run('codesign', ['--verify', '--deep', '--strict', next]);
    if (whole.exitCode != 0) throw const UpdateError('The new version is damaged: its signature does not check out.');
    final req = await _requirement(appPath!);
    if (req == null) throw const UpdateError('The running copy has no signature to compare with.');
    final same = await Process.run('codesign', ['--verify', '-R', '=$req', next]);
    if (same.exitCode != 0) {
      throw const UpdateError('The new version is signed by someone else, so it was not installed.');
    }
    final build = await Process.run('plutil', ['-extract', 'CFBundleVersion', 'raw', '$next/Contents/Info.plist']);
    if ('${build.stdout}'.trim() != '${release.build}') {
      throw const UpdateError('The new app is not the build the update file names.');
    }
    return next;
  }

  @override
  Future<void> installAndQuit(String prepared) async {
    // Check again: the unpacked app sat on disk since it was checked.
    final req = await _requirement(appPath!);
    final same = await Process.run('codesign', ['--verify', '--deep', '--strict', '-R', '=$req', prepared]);
    if (req == null || same.exitCode != 0) throw const UpdateError('The new version changed on disk, so it was not installed.');
    final script = File('${File(prepared).parent.parent.path}/install.sh');
    await script.writeAsString(_swapScript);
    await Process.start(
      '/bin/sh',
      [script.path, '$_pid', appPath!, prepared, relaunch ? '1' : '0'],
      mode: ProcessStartMode.detached,
    );
    _onQuit();
  }

  static const _swapScript = r'''#!/bin/sh
# Made by Wren. Waits for Wren to quit, puts the new app in place of the
# old one (putting the old one back if that fails), then opens Wren again.
pid="$1"; target="$2"; next="$3"; relaunch="$4"
i=0
while kill -0 "$pid" 2>/dev/null; do
  i=$((i + 1)); [ "$i" -gt 600 ] && exit 1
  sleep 0.2
done
old="$target.old"
rm -rf "$old"
# Never move the app into a left-over folder of that name.
if [ -e "$old" ]; then
  :
elif mv "$target" "$old"; then
  if mv "$next" "$target"; then
    rm -rf "$old"
  else
    mv "$old" "$target"
  fi
fi
[ "$relaunch" = 1 ] && open "$target"
exit 0
''';
}

/// Windows: runs the downloaded installer quietly. It replaces the files,
/// keeps the place Wren was installed to, and opens Wren again.
class WindowsInstaller implements UpdateInstaller {
  WindowsInstaller({String? exePath, void Function()? quit})
      : exePath = exePath ?? Platform.resolvedExecutable,
        _onQuit = quit ?? _quit;

  final String exePath;
  final void Function() _onQuit;

  @override
  Future<String?> whyNotSelf() async {
    // The installer leaves its uninstaller next to wren.exe. A copy from the
    // zip has none, and replacing it is up to whoever unpacked it.
    final installed = File('${File(exePath).parent.path}\\unins000.exe');
    if (!await installed.exists()) return 'This copy was not installed with the Wren installer, so it cannot update itself.';
    // Installed for all users (Program Files): the installer would need an
    // administrator after Wren has quit. Leave that to a person.
    if (!await _canWriteIn(File(exePath).parent)) {
      return 'Wren is installed for everyone on this PC, so it cannot update itself.';
    }
    return null;
  }

  @override
  Future<String> prepare(File file, Directory dir, Release release) async => file.path;

  @override
  Future<void> installAndQuit(String prepared) async {
    // /relaunch=1 is read by packaging/windows/wren.iss: open Wren when done.
    await Process.start(
      prepared,
      ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/relaunch=1'],
      mode: ProcessStartMode.detached,
    );
    _onQuit();
  }
}

/// Linux: only the AppImage replaces itself (a .deb belongs to the system's
/// package manager, a .tar.gz to whoever unpacked it).
class LinuxAppImageInstaller implements UpdateInstaller {
  LinuxAppImageInstaller({String? appImage, int? pid, this.relaunch = true, void Function()? quit})
      : appImage = appImage ?? Platform.environment['APPIMAGE'],
        pid = pid ?? 0,
        _onQuit = quit ?? _quit;

  final String? appImage;
  final int pid;
  final bool relaunch;
  final void Function() _onQuit;

  int get _pid => pid == 0 ? _ownPid : pid;

  @override
  Future<String?> whyNotSelf() async {
    final path = appImage;
    if (path == null || path.isEmpty || !await File(path).exists()) {
      return 'Only the AppImage updates itself. Get the new version from the download page.';
    }
    if (!await _canWriteIn(File(path).parent)) return 'Wren cannot write in ${File(path).parent.path}, so it cannot replace itself.';
    return null;
  }

  @override
  Future<String> prepare(File file, Directory dir, Release release) async {
    final r = await Process.run('chmod', ['755', file.path]);
    if (r.exitCode != 0) throw const UpdateError('The new version could not be made runnable.');
    return file.path;
  }

  @override
  Future<void> installAndQuit(String prepared) async {
    final script = File('${File(prepared).parent.path}/install.sh');
    await script.writeAsString(_swapScript);
    await Process.start(
      '/bin/sh',
      [script.path, '$_pid', appImage!, prepared, relaunch ? '1' : '0'],
      mode: ProcessStartMode.detached,
    );
    _onQuit();
  }

  static const _swapScript = r'''#!/bin/sh
# Made by Wren. Waits for Wren to quit, puts the new AppImage in place of
# the old one, then opens Wren again.
pid="$1"; target="$2"; next="$3"; relaunch="$4"
i=0
while kill -0 "$pid" 2>/dev/null; do
  i=$((i + 1)); [ "$i" -gt 600 ] && exit 1
  sleep 0.2
done
# Copy next to the old one first, so the last step is one rename: a full
# disk or a stop half way never leaves a cut-off AppImage.
new="$target.new"
if cp "$next" "$new" && chmod 755 "$new" && mv -f "$new" "$target"; then
  rm -f "$next"
else
  rm -f "$new"
fi
[ "$relaunch" = 1 ] && nohup "$target" >/dev/null 2>&1 &
exit 0
''';
}

final int _ownPid = pid;
