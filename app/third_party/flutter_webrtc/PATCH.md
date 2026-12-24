# flutter_webrtc 1.7.0, with one fix for fast video

This is the published `flutter_webrtc` 1.7.0 (MIT, see LICENSE and NOTICE)
without its example, tests and documentation, and with one change in
`FlutterRTCVideoRenderer.m`. The file is there three times and all three are
changed alike:

- `macos/flutter_webrtc/Sources/flutter_webrtc/` (what the Mac app builds)
- `ios/flutter_webrtc/Sources/flutter_webrtc/`
- `common/darwin/Classes/`

`livekit_client` 2.15.0 asks for exactly this version.

## Why

Wren sends a shared screen at 60 pictures a second, and at 120 between two
fast screens (see `lib/features/meetings/screen_smoothness.dart`). In 1.7.0
the part that hands video to Flutter keeps one picture. A new picture that
arrives before Flutter took the last one is thrown away, and each picture is
converted on the decoder's own thread (2 to 4 ms for a 2560x1600 screen).

Measured on an M1, a 2560x1600 screen that moved all the time, watched on a
120 Hz screen (2026-12-24):

|             | arrive a second | drawn a second |
| ----------- | --------------- | -------------- |
| 1.7.0, 120  | 105-109         | 77-92          |
| this, 120   | 106-109         | 104-108        |
| 1.7.0, 60   | 56-57           | 52-56          |
| this, 60    | 57-60           | 54-60          |

## The change

Two pictures instead of one: the one Flutter holds and the one being made.
A picture that arrives while one is still waiting is kept, and replaces an
older one that waits. It is converted on a queue of its own, off the decoder's
thread, as soon as Flutter has taken the one before. A screen that is not
turned skips one copy.

Nothing else is changed: other platforms, sound, capture and the Dart side are
as published.

## When to delete this folder

When a newer `flutter_webrtc` no longer drops a frame that arrives before the
last one was drawn (look at `renderFrame:` in `FlutterRTCVideoRenderer.m`: it
must not return early while a picture waits), or draws without that copy.
Then delete this folder and the `flutter_webrtc` entry under
`dependency_overrides` in `pubspec.yaml`, and share a 120 Hz screen with
someone on a 120 Hz screen to see that it is still smooth.
