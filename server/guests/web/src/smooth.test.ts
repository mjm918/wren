import { afterEach, describe, expect, it, vi } from 'vitest';
import { ScreenRate, rateOf, readsChipFormat } from './smooth';

/** Redraw times for a screen of that rate, one of them late now and then. */
const redraws = (hz: number, late: number[] = []) => {
  const times = [0];
  for (let i = 1; i <= hz; i++) times.push(times[i - 1] + (late.includes(i) ? 3000 / hz : 1000 / hz));
  return times;
};

describe('how often the screen redraws', () => {
  it('is told from the gap between redraws', () => {
    expect(rateOf(redraws(60))).toBe(60);
    expect(rateOf(redraws(120))).toBe(120);
    expect(rateOf(redraws(144))).toBe(144);
  });

  it('is not thrown off by late redraws, not even by many', () => {
    expect(rateOf(redraws(120, [5, 40, 41, 90]))).toBe(120);
    // A busy page that misses two redraws of every three.
    expect(rateOf(redraws(120, Array.from({ length: 80 }, (_, i) => i + 1 + Math.floor(i / 2))))).toBe(120);
    expect(rateOf(redraws(60, [2, 3, 4, 5, 6, 7, 8, 9, 10, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30]))).toBe(60);
  });

  it('is not known from too few redraws', () => {
    expect(rateOf([])).toBe(0);
    expect(rateOf([0, 8, 16])).toBe(0);
    expect(rateOf(new Array(20).fill(5))).toBe(0);
  });
});

describe('what is said about the screen', () => {
  it('goes up at once', () => {
    const rate = new ScreenRate();
    expect(rate.looked(60)).toBe(60);
    expect(rate.looked(120)).toBe(120);
  });

  it('goes down only after two looks in a row', () => {
    const rate = new ScreenRate();
    rate.looked(120);
    expect(rate.looked(60)).toBeUndefined();
    expect(rate.looked(120)).toBeUndefined();
    expect(rate.looked(60)).toBeUndefined();
    expect(rate.looked(61)).toBe(61);
    // A busy page that sees another slow rate every time is not believed.
    rate.looked(120);
    expect(rate.looked(60)).toBeUndefined();
    expect(rate.looked(30)).toBeUndefined();
    expect(rate.looked(31)).toBe(31);
  });

  it('says nothing new for a hidden page or nearly the same rate', () => {
    const rate = new ScreenRate();
    expect(rate.looked(0)).toBeUndefined();
    expect(rate.looked(120)).toBe(120);
    expect(rate.looked(119)).toBeUndefined();
    expect(rate.looked(0)).toBeUndefined();
    expect(rate.looked(122)).toBeUndefined();
  });
});

describe('reading the video chip format', () => {
  afterEach(() => vi.unstubAllGlobals());

  it('is what the browser says about H.264', () => {
    vi.stubGlobal('RTCRtpReceiver', { getCapabilities: () => ({ codecs: [{ mimeType: 'video/VP8' }, { mimeType: 'video/H264' }] }) });
    expect(readsChipFormat()).toBe(true);
    vi.stubGlobal('RTCRtpReceiver', { getCapabilities: () => ({ codecs: [{ mimeType: 'video/VP8' }, { mimeType: 'video/AV1' }] }) });
    expect(readsChipFormat()).toBe(false);
  });

  it('is no where the browser cannot say', () => {
    vi.stubGlobal('RTCRtpReceiver', { getCapabilities: () => null });
    expect(readsChipFormat()).toBe(false);
    vi.stubGlobal('RTCRtpReceiver', undefined);
    expect(readsChipFormat()).toBe(false);
  });
});
