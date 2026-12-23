import { expect, test } from 'vitest';
import { CallWire, MAX_MESSAGE, MAX_PIECE } from './wire';
import samples from './wire.samples.json';

// The samples were made once by the real code on each side and then kept.
// app/test/call_wire_test.dart opens the page's; here the app's are opened.
const { secret, fromApp, fromPage } = samples;
const bytes = (b64: string) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
const me = 'guest:Sam-1';

/** What comes out after all pieces, in this order. */
async function take(wire: CallWire, from: string, pieces: Uint8Array[]) {
  const got = await Promise.all(pieces.map((p) => wire.open(from, p)));
  return got.filter((m) => m !== null);
}

test('opens what the app locked, in one piece and in more', async () => {
  expect(fromApp.map((s) => s.pieces.length)).toEqual([1, 2]);
  for (const s of fromApp) expect(await take(new CallWire(secret), s.from, s.pieces.map(bytes))).toEqual([{ topic: s.topic, data: s.data }]);
});

test('opens its own, with the pieces in any order', async () => {
  for (const s of fromPage) expect(await take(new CallWire(secret), s.from, s.pieces.map(bytes).reverse())).toEqual([{ topic: s.topic, data: s.data }]);
  const pieces = await new CallWire(secret).lock(me, 'chat', { text: 'x'.repeat(3 * MAX_PIECE) });
  expect(pieces.map((p) => p.length)).toEqual([MAX_PIECE + 13, MAX_PIECE + 13, MAX_PIECE + 13, pieces[3].length]);
  expect((await take(new CallWire(secret), me, pieces)).length).toBe(1);
});

test('drops what is not from the call or not from them', async () => {
  const [one] = fromApp;
  const piece = bytes(one.pieces[0]);
  const changed = piece.slice();
  changed[40] ^= 1;
  const wire = new CallWire(secret);
  expect(await new CallWire('another secret').open(one.from, piece)).toBeNull();
  expect(await wire.open('@tom:wren.test:PHONE', piece)).toBeNull();
  expect(await wire.open(one.from, changed)).toBeNull();
  for (const bad of [new Uint8Array(), piece.slice(0, 13), piece.slice(0, 30), Uint8Array.of(2, ...piece.slice(1))]) expect(await wire.open(one.from, bad)).toBeNull();
  // None of that spoils the real one, which counts once.
  expect(await take(wire, one.from, [piece, piece])).toHaveLength(1);
});

test('drops a message that says it has too many pieces', async () => {
  const wire = new CallWire(secret);
  const head = (i: number, count: number) => Uint8Array.of(1, 1, 2, 3, 4, 5, 6, 7, 8, i >> 8, i & 255, count >> 8, count & 255, 9);
  for (const [i, count] of [[0, 0], [2, 2], [0, 351], [0, 65535]]) expect(await wire.open(me, head(i, count))).toBeNull();
  await expect(wire.lock(me, 'board', { text: 'x'.repeat(MAX_MESSAGE) })).rejects.toThrow('too large');
});

test('a message can cross a key change, but not two', async () => {
  const wire = new CallWire(secret);
  const old = await Promise.all([1, 2].map((n) => new CallWire(secret).lock(me, 'chat', { n })));
  wire.newSecret('second');
  wire.newSecret('second');
  expect(await take(wire, me, old[0])).toEqual([{ topic: 'chat', data: { n: 1 } }]);
  expect(await take(new CallWire('second'), me, await wire.lock(me, 'chat', { n: 3 }))).toHaveLength(1);
  wire.newSecret('third');
  expect(await take(wire, me, old[1])).toEqual([]);
});

test('half messages do not pile up', async () => {
  const wire = new CallWire(secret);
  const first = await wire.lock(me, 'board', { text: 'x'.repeat(MAX_PIECE) });
  await wire.open(me, first[0]);
  for (let n = 0; n < 64; n++) await wire.open(me, (await wire.lock(me, 'board', { text: 'x'.repeat(MAX_PIECE) }))[0]);
  // The oldest was forgotten, so its second half does not complete it.
  expect(await wire.open(me, first[1])).toBeNull();
});
