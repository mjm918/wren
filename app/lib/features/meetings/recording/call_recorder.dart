import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../widgets/avatar.dart';
import '../call_models.dart';

/// A problem with a recording, in words a person can read.
class RecordingProblem implements Exception {
  const RecordingProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// What the recorder needs from a call: the names this computer knows the
/// tracks by. Null when there is no such track right now.
abstract interface class RecordableCall {
  String? micTrackOf(String participantId);
  String? cameraTrackOf(String participantId);
  String? screenTrackOf(String screenId);

  /// Calls stop sending videos that this window does not show. While [on],
  /// all of them keep coming in full size, so the recording has them too.
  void keepVideos(bool on);
}

/// How long a recording is, and how big.
@immutable
class RecordingFacts {
  const RecordingFacts({required this.ms, required this.bytes, this.width = 0, this.height = 0});
  final int ms, bytes, width, height;

  static RecordingFacts? from(Object? m) {
    if (m is! Map) return null;
    int of(String key) => (m[key] as num?)?.toInt() ?? 0;
    return RecordingFacts(ms: of('ms'), bytes: of('bytes'), width: of('width'), height: of('height'));
  }
}

/// Makes the video of a call on this computer, from the call's own picture
/// and sound. [scene] is made by [recordingScene].
abstract class CallRecorder {
  Future<void> start(String path, Map<String, Object?> scene);
  Future<void> show(Map<String, Object?> scene);

  /// Finishes the file.
  Future<RecordingFacts> stop();

  /// Length and size of a file. Null when it cannot be played.
  Future<RecordingFacts?> look(String path);

  /// Cuts a file into videos of at most [most] bytes that each play alone.
  Future<List<String>> split(String path, String folder, int most);

  /// Says it when recording broke down by itself, with the reason.
  Stream<String> get problems;
}

/// Plays a recording in a window of its own, while its parts still come in.
abstract class RecordingPlayer {
  /// [fetch] gives the file a part is in. [closed] is called when the window
  /// is gone and the parts are not needed any more.
  Future<void> open({
    required String id,
    required String title,
    required int bytes,
    required int partBytes,
    required Future<String> Function(int part) fetch,
    required void Function() closed,
  });

  /// Closes the window, if it is open.
  Future<void> close(String id);
}

/// How many people get a tile. The rest are counted, but always heard.
const _mostPeople = 16, _mostNextToScreen = 5;

/// What the recording shows right now: the screens, and the people. Who
/// talked last comes first when there are more people than tiles.
Map<String, Object?> recordingScene(CallSnapshot snap, RecordableCall? tracks, {Map<String, int> spoke = const {}}) {
  final people = [...snap.participants];
  if (people.length > (snap.screens.isEmpty ? _mostPeople : _mostNextToScreen)) {
    final place = {for (final (i, p) in people.indexed) p.id: i};
    people.sort((a, b) {
      final by = (spoke[b.id] ?? 0).compareTo(spoke[a.id] ?? 0);
      return by != 0 ? by : place[a.id]!.compareTo(place[b.id]!);
    });
  }
  return {
    'people': [
      for (final p in people)
        {
          'id': p.id,
          'name': p.guest ? '${p.name} (guest)' : p.name,
          'initials': initialsOf(p.name),
          'color': avatarColorFor(p.name).toARGB32(),
          'video': p.cameraOn ? tracks?.cameraTrackOf(p.id) : null,
          'mic': tracks?.micTrackOf(p.id),
          'micOn': p.micOn,
          'speaking': p.speaking,
        },
    ],
    'screens': [
      for (final s in snap.screens)
        if (tracks?.screenTrackOf(s.id) case final track?)
          // "Your screen" would be wrong for everybody else who watches.
          {'track': track, 'label': '${s.ownerName.split(' ').first}\'s ${s.whole ? 'screen' : 'window'}${s.number > 0 ? ' ${s.number}' : ''}'},
    ],
  };
}

/// The recorder and the player of the Mac app (`macos/Runner/RecordingChannel.swift`).
class MacRecording implements CallRecorder, RecordingPlayer {
  MacRecording([MethodChannel? channel]) : _channel = channel ?? const MethodChannel('wren/recording') {
    _channel.setMethodCallHandler(_asked);
  }

  final MethodChannel _channel;
  final _problems = StreamController<String>.broadcast();
  final _open = <String, ({Future<String> Function(int) fetch, void Function() closed})>{};

  Future<Object?> _asked(MethodCall call) async {
    final args = call.arguments;
    switch (call.method) {
      case 'problem':
        _problems.add(args as String? ?? 'The recording stopped by itself.');
      case 'part':
        final m = args as Map;
        try {
          return await _open[m['id']]?.fetch(m['number'] as int);
        } on Object {
          return null; // The player says that it cannot go on.
        }
      case 'closed':
        _open.remove((args as Map)['id'])?.closed();
    }
    return null;
  }

  Future<T?> _call<T>(String method, Map<String, Object?> args) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw RecordingProblem(e.message ?? 'The recording did not work.');
    } on MissingPluginException {
      throw const RecordingProblem(noRecorderHere);
    }
  }

  @override
  Stream<String> get problems => _problems.stream;

  @override
  Future<void> start(String path, Map<String, Object?> scene) => _call<void>('start', {'path': path, 'scene': scene});

  @override
  Future<void> show(Map<String, Object?> scene) => _call<void>('scene', {'scene': scene});

  @override
  Future<RecordingFacts> stop() async => RecordingFacts.from(await _call<Object>('stop', const {})) ?? (throw const RecordingProblem('The recording could not be finished.'));

  @override
  Future<RecordingFacts?> look(String path) async => RecordingFacts.from(await _call<Object>('look', {'path': path}));

  @override
  Future<List<String>> split(String path, String folder, int most) async => (await _call<List<Object?>>('split', {'path': path, 'folder': folder, 'most': most}) ?? const []).cast<String>();

  @override
  Future<void> open({
    required String id,
    required String title,
    required int bytes,
    required int partBytes,
    required Future<String> Function(int part) fetch,
    required void Function() closed,
  }) async {
    // Already open: the window only comes to the front.
    _open.putIfAbsent(id, () => (fetch: fetch, closed: closed));
    await _call<void>('play', {'id': id, 'title': title, 'bytes': bytes, 'part': partBytes});
  }

  @override
  Future<void> close(String id) => _call<void>('close', {'id': id});
}

const noRecorderHere = 'Recording needs a Mac for now.';
