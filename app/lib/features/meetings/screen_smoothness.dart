/// How smoothly a shown screen is sent.
///
/// A Mac sends a whole screen through its video chip (H.264): 60 pictures a
/// second, and 120 when the shown screen and the screen of somebody watching
/// both redraw that fast. Everything else goes as before, 15 a second: a
/// single window (its capture gives no more), and Windows and Linux (no video
/// chip in the call library there).
///
/// The fast way is only taken while every other device in the call said it
/// can read that format: a Wren app, or the guests' page in a browser
/// (server/guests/web/src/smooth.ts). With anyone else there (an older Wren,
/// an older page) the screen goes as before, which everyone reads.
/// The call library could send a second copy in the old format for them, but
/// it sends that copy without encryption, so it is switched off.
///
/// The numbers were measured on an M1 MacBook, 2026-12-24, with a 2560x1600
/// screen that moved all the time:
///
///   as before (VP8, 15 asked)   13-15 arrive, 3 Mbps, 50-98 % of a core
///   video chip, 60 asked        57-60 arrive, 5-6 Mbps, 40-50 %
///   video chip, 120 asked       74-109 arrive, 7-11 Mbps, 65-75 %
library;

import 'dart:ui' show Rect;

/// A screen that redraws at least this often counts as a fast one. (They say
/// 100, 119.88, 120 or 144.)
const fastScreenHz = 100.0;

/// The call message in which an app or a guest's page says what it can show:
/// how often its own screen redraws (`hz`) and whether it reads the video
/// chip's format (`h264`). With `ask`, whoever hears it says theirs back.
const screenTopic = 'screen';

/// How one whole screen of a Mac is sent.
class FastShare {
  FastShare({required double screenHz, required int width, required int height})
    : captureRate = screenHz >= fastScreenHz ? 120 : 60,
      width = width > 0 ? width : 1920,
      height = height > 0 ? height : 1080;

  /// Pictures a second for everything that is not sent this way.
  static const plainRate = 15;

  /// Pictures a second taken from the screen. It stays as it is while the
  /// screen is shown: taking is cheap, so only the sending is held back.
  final int captureRate;

  /// The screen in real dots. 1920x1080 when it is not known.
  final int width, height;

  /// Pictures a second to send, for the screens of those [watching].
  int rate(Iterable<double> watching) => captureRate == 120 && watching.any((hz) => hz >= fastScreenHz) ? 120 : 60;

  /// The most bits a second. A still screen needs far less than this.
  int bitrate(int rate) {
    final at60 = (width * height * 2.5).clamp(3000000, 10000000).round();
    return rate > 60 ? at60 * 8 ~/ 5 : at60;
  }

  /// A small copy goes out too: for small tiles, for slow lines, and for the
  /// first seconds of everyone who starts to watch. Half as wide, so words
  /// stay readable. (A quarter left the video chip more room, 10 to 20 more
  /// a second when 120 were asked, but nobody could read that copy.)
  ///
  /// It has the rate of the large one, always. The encoder asks the screen
  /// for the fastest rate of the sizes that are sent just then, and each size
  /// keeps the rate it was started with: with two rates the large one got
  /// stuck at the slow one now and then.
  static const smallBy = 2;

  int smallBitrate(int rate) => bitrate(rate) ~/ 6;
}

/// What the other devices in a call said they can show.
class WatchingScreens {
  final _said = <String, ({double hz, bool reads})>{};

  /// How often each one's screen redraws.
  Iterable<double> get all => _said.values.map((s) => s.hz);

  /// Keeps what [from] said. True when that is news.
  bool heard(String from, Map<String, dynamic> data) {
    final said = data['hz'];
    final now = (hz: said is num && said.isFinite && said > 0 ? said.toDouble() : 0.0, reads: data['h264'] == true);
    if (_said[from] == now) return false;
    _said[from] = now;
    return true;
  }

  /// Whether [who] said anything yet.
  bool knows(String who) => _said.containsKey(who);

  /// Forgets what [who] said. True when there was something to forget.
  bool left(String who) => _said.remove(who) != null;

  /// Whether every one of [others] said it reads the video chip's format.
  /// True when nobody else is there.
  bool allRead(Iterable<String> others) => others.every((id) => _said[id]?.reads ?? false);

  /// Whether [who] said it cannot read it. (Saying nothing is not a no yet:
  /// who just came in says it a moment later.)
  bool saidNo(String who) => _said[who]?.reads == false;
}

/// The screen that holds most of [window], by its id. Null when the window is
/// on none of the [screens].
String? screenHolding(Rect window, Map<String, Rect> screens) {
  String? best;
  var most = 0.0;
  for (final MapEntry(key: id, value: place) in screens.entries) {
    final shared = window.intersect(place);
    final area = shared.width > 0 && shared.height > 0 ? shared.width * shared.height : 0.0;
    if (area > most) (best, most) = (id, area);
  }
  return best;
}
