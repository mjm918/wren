// How fast a shown screen is sent: 60 a second from a Mac, 120 when both
// screens can show it.
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/meetings/screen_smoothness.dart';

void main() {
  FastShare share(double hz, [int width = 2560, int height = 1600]) => FastShare(screenHz: hz, width: width, height: height);

  test('a usual screen is sent at 60, whoever watches', () {
    final s = share(60);
    expect(s.captureRate, 60);
    expect(s.rate([]), 60);
    expect(s.rate([120, 144]), 60);
  });

  test('a fast screen goes to 120 only when someone watching has a fast screen too', () {
    final s = share(120);
    expect(s.captureRate, 120);
    expect(s.rate([]), 60);
    expect(s.rate([60, 75]), 60);
    expect(s.rate([60, 120]), 120);
    expect(s.rate([144]), 120);
    // Screens that say 119.88, and a screen that says nothing.
    expect(share(119.88).rate([119.88]), 120);
    expect(share(0).rate([120]), 60);
    expect(share(0).captureRate, 60);
  });

  test('more pictures get more data, inside fixed bounds', () {
    final s = share(120);
    expect(s.bitrate(60), 10000000);
    expect(s.bitrate(120), 16000000);
    final small = share(60, 1280, 720);
    expect(small.bitrate(60), 3000000);
    final full = share(60, 1920, 1080);
    expect(full.bitrate(60), 5184000);
    final huge = share(60, 5120, 2880);
    expect(huge.bitrate(60), 10000000);
  });

  test('the small copy is half as wide, with a sixth of the data', () {
    expect(FastShare.smallBy, 2);
    final usual = share(60);
    expect(usual.smallBitrate(60), usual.bitrate(60) ~/ 6);
    final fast = share(120);
    expect(fast.smallBitrate(120), fast.bitrate(120) ~/ 6);
    expect(fast.smallBitrate(60), lessThan(fast.smallBitrate(120)));
  });

  test('a screen of unknown size is counted as 1920x1080', () {
    final s = FastShare(screenHz: 60, width: 0, height: 0);
    expect((s.width, s.height), (1920, 1080));
  });

  test('what the others said about their screens is kept until they leave', () {
    final w = WatchingScreens();
    expect(w.heard('ana', {'hz': 120, 'h264': true}), isTrue);
    expect(w.heard('ana', {'hz': 120, 'h264': true}), isFalse, reason: 'nothing new');
    expect(w.heard('ben', {'hz': 59.95, 'h264': true}), isTrue);
    expect(w.all, unorderedEquals([120.0, 59.95]));
    expect(share(120).rate(w.all), 120);

    // Moved to a slower screen.
    expect(w.heard('ana', {'hz': 60, 'h264': true}), isTrue);
    expect(share(120).rate(w.all), 60);

    expect(w.heard('ana', {'hz': 144, 'h264': true}), isTrue);
    expect(share(120).rate(w.all), 120);
    expect(w.left('cy'), isFalse, reason: 'never said anything');
    expect(w.left('ana'), isTrue);
    expect(share(120).rate(w.all), 60);
  });

  test('a broken note about a screen counts as a slow screen', () {
    final w = WatchingScreens();
    for (final bad in <Object?>['120', null, -5, double.nan, double.infinity, true]) {
      w.heard('ana', {'hz': bad});
      expect(w.all, [0.0], reason: '$bad');
    }
    w.heard('ben', {});
    expect(share(120).rate(w.all), 60);
  });

  test('the fast way needs a yes from every other app in the call', () {
    final w = WatchingScreens();
    expect(w.allRead([]), isTrue, reason: 'alone in the call');
    expect(w.allRead(['ana']), isFalse, reason: 'ana said nothing yet');
    expect(w.knows('ana'), isFalse);
    expect(w.saidNo('ana'), isFalse, reason: 'nothing is not a no');

    w.heard('ana', {'hz': 60, 'h264': true, 'ask': true});
    expect(w.knows('ana'), isTrue);
    expect(w.allRead(['ana']), isTrue);
    expect(w.allRead(['ana', 'guest:1']), isFalse, reason: 'the guest said nothing yet');
    w.heard('guest:1', {'hz': 120, 'h264': true});
    expect(w.allRead(['ana', 'guest:1']), isTrue, reason: 'a guest page says it like an app');
    expect(share(120).rate(w.all), 120);

    w.heard('ben', {'hz': 144, 'h264': false});
    expect(w.allRead(['ana', 'ben']), isFalse);
    expect(w.saidNo('ben'), isTrue);
    // Anything but a plain yes is a no.
    w.heard('cy', {'hz': 60, 'h264': 'yes'});
    expect(w.allRead(['cy']), isFalse);
    w.heard('cy', {'hz': 60});
    expect(w.saidNo('cy'), isTrue);

    w.left('ben');
    expect(w.allRead(['ana']), isTrue);
    expect(w.allRead(['ana', 'ben']), isFalse, reason: 'back in the call, ben has to say it again');
  });

  test('the window is on the screen that holds most of it', () {
    // A laptop screen with a second screen to its left, as the system counts them.
    final screens = {'1': const Rect.fromLTWH(0, 30, 1440, 870), '2': const Rect.fromLTWH(-1920, 30, 1920, 1050)};
    expect(screenHolding(const Rect.fromLTWH(100, 100, 1280, 800), screens), '1');
    expect(screenHolding(const Rect.fromLTWH(-1800, 60, 1280, 800), screens), '2');
    // Dragged across the edge: where the bigger part is.
    expect(screenHolding(const Rect.fromLTWH(-900, 100, 1280, 800), screens), '2');
    expect(screenHolding(const Rect.fromLTWH(-300, 100, 1280, 800), screens), '1');
    expect(screenHolding(const Rect.fromLTWH(5000, 5000, 1280, 800), screens), isNull);
    expect(screenHolding(const Rect.fromLTWH(0, 0, 100, 100), {}), isNull);
  });
}
