// Smooth shared screens.
//
// Watching: a Mac sends a whole screen through its video chip (H.264), 60 or
// 120 pictures a second, but only while every other device in the call said
// it can read that, and 120 only for a watcher whose screen redraws that
// fast. So this page says both. The same rules, for the app:
// app/lib/features/meetings/screen_smoothness.dart.
//
// Showing: this page sends its screen in the format everyone reads, up to 60
// pictures a second. A browser that cannot keep up sends fewer and keeps
// them sharp.

/**
 * The locked call message in which a device says what it can show. An app
 * that sends it with `ask` wants to hear the same back.
 */
export const SCREEN = 'screen';

/** Whether this browser reads the video chip's format (H.264) in a call. */
export const readsChipFormat = (): boolean =>
  (globalThis.RTCRtpReceiver?.getCapabilities?.('video')?.codecs ?? []).some((codec) => codec.mimeType.toLowerCase() === 'video/h264');

/**
 * A screen shown from this page. Chrome on an M1 MacBook sent a moving
 * picture of 2560 dots across at 59 a second this way (2026-12-24); the
 * usual size is kept, so a slower computer has room.
 */
export const shownScreen = {
  capture: { width: 1920, height: 1080, frameRate: 60 },
  encoding: { maxBitrate: 6_000_000, maxFramerate: 60 },
};

/**
 * How often a screen redraws in a second, from the times of its redraws in
 * milliseconds. A busy page misses redraws but never gets one early, so the
 * short gaps tell the truth: the tenth shortest of a hundred counts.
 * 0 when there are too few to tell.
 */
export function rateOf(times: number[]): number {
  if (times.length < 10) return 0;
  const gaps = times
    .slice(1)
    .map((t, i) => t - times[i])
    .sort((a, b) => a - b);
  const short = gaps[Math.floor(gaps.length / 10)];
  return short > 0 ? Math.round(1000 / short) : 0;
}

/**
 * What to say about the screen after a new look at it. A faster screen is
 * said at once. A slower one only when two looks in a row saw it: one slow
 * look is a busy page more often than another screen.
 */
export class ScreenRate {
  private said = 0;
  private slower = 0;

  /** The rate to say now, or undefined when nothing new is to be said. */
  looked(hz: number): number | undefined {
    // A hidden page sees nothing, and one or two more or less is the same.
    if (hz <= 0 || Math.abs(hz - this.said) < 5) {
      this.slower = 0;
      return undefined;
    }
    if (hz < this.said && Math.abs(hz - this.slower) >= 5) {
      this.slower = hz;
      return undefined;
    }
    this.slower = 0;
    return (this.said = hz);
  }
}

/**
 * Watches this page being redrawn for a second. 0 while the page is hidden:
 * a browser does not redraw it then.
 */
export function measureScreen(): Promise<number> {
  return new Promise((done) => {
    if (document.hidden) return done(0);
    const times: number[] = [];
    const tick = (t: number) => {
      times.push(t);
      if (t - times[0] < 1000) requestAnimationFrame(tick);
      else done(rateOf(times));
    };
    requestAnimationFrame(tick);
    // Hidden in the middle of it: no more redraws come.
    setTimeout(() => done(rateOf(times)), 2500);
  });
}
