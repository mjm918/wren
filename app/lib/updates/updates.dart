import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'installer.dart';
import 'release.dart';
import 'update_key.dart';

/// Everything the updater talks to. Tests put fakes here.
class UpdateEnv {
  UpdateEnv({
    required this.enabled,
    required this.url,
    required this.client,
    required this.installer,
    required this.folder,
    required this.current,
    this.platform,
    this.keyModulus = wrenUpdateKeyModulus,
    this.keyExponent = wrenUpdateKeyExponent,
    this.firstCheckAfter = const Duration(seconds: 20),
    this.checkEvery = const Duration(hours: 6),
  });

  /// Release builds look for updates. Builds made on a developer's computer
  /// do not, unless `--dart-define=WREN_UPDATE_URL=…` points somewhere.
  factory UpdateEnv.real() {
    const override = String.fromEnvironment('WREN_UPDATE_URL');
    const demo = bool.fromEnvironment('WREN_DEMO');
    return UpdateEnv(
      enabled: override.isNotEmpty || (kReleaseMode && !demo),
      url: Uri.parse(override.isNotEmpty ? override : defaultUpdateUrl),
      client: http.Client(),
      installer: UpdateInstaller.forThisComputer(),
      folder: () async => Directory('${(await getApplicationSupportDirectory()).path}/updates'),
      current: () async {
        final info = await PackageInfo.fromPlatform();
        return (info.version, int.tryParse(info.buildNumber) ?? 0);
      },
    );
  }

  final bool enabled;
  final Uri url;
  final http.Client client;
  final UpdateInstaller installer;

  /// Where downloads and the "get updates by themselves" choice are kept.
  final Future<Directory> Function() folder;

  /// The running version and build number.
  final Future<(String, int)> Function() current;

  /// Overrides [platformKey] (tests).
  final String? platform;

  /// The key update files must be signed with (tests use their own).
  final String keyModulus;
  final int keyExponent;
  final Duration firstCheckAfter;
  final Duration checkEvery;
}

final updateEnvProvider = Provider<UpdateEnv>((ref) => UpdateEnv.real());

enum UpdateStage {
  /// This build does not look for updates.
  off,
  idle,
  checking,
  upToDate,

  /// A newer build is out and will be downloaded when asked.
  available,
  downloading,

  /// Downloaded and checked: restart to use it.
  ready,

  /// A newer build is out, but this copy cannot replace itself.
  manual,
  installing,
  failed,
}

@immutable
class UpdateState {
  const UpdateState({
    this.stage = UpdateStage.idle,
    this.current = '',
    this.release,
    this.progress = 0,
    this.note,
    this.auto = true,
    this.checkedAt,
  });

  final UpdateStage stage;

  /// The running version, like "0.1.0 (build 11)".
  final String current;

  /// The newer release, once one is found.
  final Release? release;
  final double progress;

  /// Why a step failed, or why this copy cannot update itself.
  final String? note;

  /// Download new builds without asking.
  final bool auto;
  final DateTime? checkedAt;

  UpdateState copyWith({
    UpdateStage? stage,
    String? current,
    Release? release,
    double? progress,
    String? note,
    bool clearNote = false,
    bool? auto,
    DateTime? checkedAt,
  }) =>
      UpdateState(
        stage: stage ?? this.stage,
        current: current ?? this.current,
        release: release ?? this.release,
        progress: progress ?? this.progress,
        note: clearNote ? null : (note ?? this.note),
        auto: auto ?? this.auto,
        checkedAt: checkedAt ?? this.checkedAt,
      );
}

final updateProvider = NotifierProvider<UpdateController, UpdateState>(UpdateController.new);

/// Looks for a newer Wren now and then, downloads and checks it, and swaps
/// it in when asked ("Restart to update").
class UpdateController extends Notifier<UpdateState> {
  late UpdateEnv _env;
  Timer? _first, _every;
  (String, int)? _running;
  String? _prepared;
  bool _busy = false;
  Future<void>? _loaded;
  File? _download;

  /// A build that could not be put in place: it is not tried again by
  /// itself, people get the download page for it instead.
  int? _failedBuild;

  @override
  UpdateState build() {
    _env = ref.watch(updateEnvProvider);
    ref.onDispose(() {
      _first?.cancel();
      _every?.cancel();
    });
    if (!_env.enabled) return const UpdateState(stage: UpdateStage.off);
    _first = Timer(_env.firstCheckAfter, check);
    _every = Timer.periodic(_env.checkEvery, (_) => check());
    _loaded = _load();
    return const UpdateState();
  }

  Future<void> _load() async {
    try {
      _running = await _env.current();
      final r = _running!;
      await _tidy(r.$2);
      final auto = await _readAuto();
      if (ref.mounted) state = state.copyWith(current: '${r.$1} (build ${r.$2})', auto: auto);
    } on Object {
      // Not knowing the version only means the label stays empty.
    }
  }

  /// Removes downloads of this build or older (an update that worked), and
  /// notes a newer one that failed: marked `failed` when it did not check
  /// out, or still `attempted` because the swap did not happen.
  Future<void> _tidy(int running) async {
    final root = await _env.folder();
    if (!await root.exists()) return;
    for (final dir in root.listSync().whereType<Directory>()) {
      final build = int.tryParse(dir.uri.pathSegments.where((s) => s.isNotEmpty).last);
      if (build == null) continue;
      if (build <= running) {
        await dir.delete(recursive: true);
      } else if (File('${dir.path}/failed').existsSync() || File('${dir.path}/attempted').existsSync()) {
        _failedBuild = build;
      }
    }
  }

  Future<File> _settingsFile() async => File('${(await _env.folder()).path}/settings.json');

  Future<bool> _readAuto() async {
    try {
      final j = jsonDecode(await (await _settingsFile()).readAsString()) as Map<String, dynamic>;
      return j['auto'] as bool? ?? true;
    } on Object {
      return true;
    }
  }

  /// Turns "get new versions by themselves" on or off.
  Future<void> setAuto(bool on) async {
    // Wait for the saved choice first, so it cannot undo this one.
    await _loaded;
    state = state.copyWith(auto: on);
    try {
      final f = await _settingsFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode({'auto': on}));
    } on Object {
      // Kept for this run only.
    }
    if (on && state.stage == UpdateStage.available) await download();
  }

  /// Looks for a newer build. Quiet on failure: the settings show why.
  Future<void> check() async {
    if (!_env.enabled || _busy) return;
    if (const {UpdateStage.downloading, UpdateStage.ready, UpdateStage.installing}.contains(state.stage)) return;
    _busy = true;
    state = state.copyWith(stage: UpdateStage.checking, clearNote: true);
    try {
      await _loaded;
      _running ??= await _env.current();
      final (version, build) = _running!;
      final release = await fetchRelease(_env.client, _env.url, modulusHex: _env.keyModulus, exponent: _env.keyExponent);
      final now = DateTime.now();
      if (release == null || !release.isNewerThan(version, build)) {
        state = state.copyWith(stage: UpdateStage.upToDate, checkedAt: now);
        return;
      }
      state = state.copyWith(release: release, checkedAt: now);
      final key = _env.platform ?? platformKey();
      final why = release.files[key] == null
          ? 'There is no file for this computer in the new release.'
          : release.build == _failedBuild
              ? 'Wren could not put it in place by itself. Get it from the download page.'
              : await _env.installer.whyNotSelf();
      if (why != null) {
        state = state.copyWith(stage: UpdateStage.manual, note: why);
      } else if (state.auto) {
        _busy = false;
        await download();
      } else {
        state = state.copyWith(stage: UpdateStage.available);
      }
    } on UpdateError catch (e) {
      state = state.copyWith(stage: UpdateStage.failed, note: e.message, checkedAt: DateTime.now());
    } on Object {
      state = state.copyWith(stage: UpdateStage.failed, note: 'Could not look for updates.', checkedAt: DateTime.now());
    } finally {
      _busy = false;
    }
  }

  /// Downloads the newer build, checks it and gets it ready to swap in.
  Future<void> download() async {
    final release = state.release;
    final file = release?.files[_env.platform ?? platformKey()];
    if (_busy || release == null || file == null) return;
    _busy = true;
    state = state.copyWith(stage: UpdateStage.downloading, progress: 0, clearNote: true);
    try {
      final root = await _env.folder();
      final dir = Directory('${root.path}/${release.build}');
      // Only the newest download is kept.
      if (await root.exists()) {
        for (final old in root.listSync().whereType<Directory>()) {
          if (old.path != dir.path) await old.delete(recursive: true);
        }
      }
      await dir.create(recursive: true);
      final dest = File('${dir.path}/${file.name}');
      // Downloaded before (Wren quit without restarting to update)?
      final have = await dest.exists() && await sha256OfFile(dest) == file.sha256;
      if (!have) {
        var shown = 0.0;
        await downloadFile(_env.client, file, dest, onProgress: (p) {
          if (p - shown >= .01 || p >= 1) {
            shown = p;
            if (ref.mounted) state = state.copyWith(progress: p);
          }
        });
      }
      _download = dest;
      try {
        _prepared = await _env.installer.prepare(dest, dir, release);
      } on UpdateError catch (e) {
        // It downloaded fine but does not check out: do not fetch it again.
        _failedBuild = release.build;
        await File('${dir.path}/failed').writeAsString(e.message);
        state = state.copyWith(stage: UpdateStage.manual, note: e.message);
        return;
      }
      state = state.copyWith(stage: UpdateStage.ready, progress: 1);
    } on UpdateError catch (e) {
      state = state.copyWith(stage: UpdateStage.failed, note: e.message);
    } on Object {
      state = state.copyWith(stage: UpdateStage.failed, note: 'The update could not be downloaded.');
    } finally {
      _busy = false;
    }
  }

  /// Swaps in the downloaded build and opens it. Wren quits.
  Future<void> restartToUpdate() async {
    final prepared = _prepared;
    if (state.stage != UpdateStage.ready || prepared == null) return;
    state = state.copyWith(stage: UpdateStage.installing);
    try {
      // The download sat on disk since it was checked: check it again.
      final release = state.release!;
      final download = _download!;
      final expected = release.files[_env.platform ?? platformKey()]!.sha256;
      if (await sha256OfFile(download) != expected) {
        await download.parent.delete(recursive: true);
        _prepared = null;
        state = state.copyWith(stage: UpdateStage.failed, note: 'The downloaded update changed on disk. It was thrown away.');
        return;
      }
      // If Wren starts again still on the old build, this marks it failed.
      await File('${download.parent.path}/attempted').writeAsString('');
      await _env.installer.installAndQuit(prepared);
    } on UpdateError catch (e) {
      state = state.copyWith(stage: UpdateStage.failed, note: e.message);
    } on Object {
      state = state.copyWith(stage: UpdateStage.failed, note: 'The update could not be started.');
    }
  }
}
