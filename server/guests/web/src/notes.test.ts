import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { CAPTION_STAYS, CallNotes, marked, partsOf } from './notes';

const mei = '@mei:wren.test:MAC';
const tom = '@tom:wren.test:PHONE';
const ann = 'guest:Ann-2';
const now = 1_766_480_000_000;

let notes: CallNotes;
const say = (from: string, topic: string, data: Record<string, unknown>) => notes.heard(from, { topic, data });
beforeEach(() => {
  vi.useFakeTimers({ now });
  notes = new CallNotes();
});
afterEach(() => vi.useRealTimers());

test('chat lines stand in the order of their times, each once', () => {
  say(mei, 'chat', { id: '2', text: ' second ', at: now - 1000 });
  say(ann, 'chat', { id: '1', text: 'first', at: now - 2000 });
  say(ann, 'chat', { id: '1', text: 'first', at: now - 2000 });
  // The same id from someone else is another line. Their clock runs ahead.
  say(mei, 'chat', { id: '1', text: 'third', at: now + 60_000 });
  notes.wrote({ id: 'x', from: 'guest:me', mine: true, text: 'mine', at: now });
  expect(notes.snapshot().lines.map((l) => l.text)).toEqual(['first', 'second', 'third', 'mine']);
  expect(notes.snapshot().lines[2].at).toBe(now);
  expect(notes.mine().map((l) => l.text)).toEqual(['mine']);
  for (const bad of [{ id: '9' }, { id: 9, text: 'a' }, { id: '9', text: '  ' }, { id: '9', text: ['a'] }]) say(mei, 'chat', bad);
  expect(notes.snapshot().lines).toHaveLength(4);
});

test('lines count as new only while the chat is closed', () => {
  say(mei, 'chat', { id: '1', text: 'a', at: now });
  notes.wrote({ id: '2', from: 'guest:me', mine: true, text: 'b', at: now });
  expect(notes.snapshot().unread).toBe(1);
  notes.read(true);
  say(mei, 'chat', { id: '3', text: 'c', at: now });
  expect(notes.snapshot().unread).toBe(0);
  notes.read(false);
  say(mei, 'chat', { id: '4', text: 'd', at: now });
  expect(notes.snapshot().unread).toBe(1);
});

test('only the team says that the meeting is recorded, until the last one stops or leaves', () => {
  say(ann, 'rec', { on: true });
  expect(notes.snapshot().recording).toBe(false);
  say(mei, 'rec', { on: true });
  say(tom, 'rec', { on: true });
  say(mei, 'rec', { on: false });
  expect(notes.snapshot().recording).toBe(true);
  notes.left(tom);
  expect(notes.snapshot().recording).toBe(false);
});

test('captions are on when a teammate can write them and anyone wants them', () => {
  say(ann, 'captions', { can: true, want: true });
  expect(notes.snapshot().captioning).toBe(false);
  say(mei, 'captions', { can: true, want: false });
  expect(notes.snapshot().captioning).toBe(true);
  notes.left(ann);
  expect(notes.snapshot().captioning).toBe(false);
  say(tom, 'captions', { can: false, want: true });
  expect(notes.snapshot().captioning).toBe(true);
  say(mei, 'captions', { can: false, want: false });
  expect(notes.snapshot().captioning).toBe(false);
});

test('a caption grows, belongs to who spoke, and goes away', () => {
  say(mei, 'caption', { id: '1', text: 'Good', done: false, at: now, who: ann });
  vi.advanceTimersByTime(CAPTION_STAYS - 1);
  say(mei, 'caption', { id: '1', text: 'Good morning.', done: true, at: now, who: ann });
  say(ann, 'caption', { id: '2', text: 'made up', done: true, at: now, who: mei });
  vi.advanceTimersByTime(CAPTION_STAYS - 1);
  say(tom, 'caption', { id: '1', text: 'Hi.', done: true, at: now });
  expect(notes.snapshot().captions.map((c) => [c.who, c.text])).toEqual([[ann, 'Good morning.'], [tom, 'Hi.']]);
  vi.advanceTimersByTime(1);
  expect(notes.snapshot().captions.map((c) => c.who)).toEqual([tom]);
});

test('what the team works on is closed by who opened it, or when they leave', () => {
  say(ann, 'together', { kind: 'doc', id: 'd', title: 'Plan', open: true });
  expect(notes.snapshot().together).toBeNull();
  say(mei, 'together', { kind: 'doc', id: 'd', title: 'Plan', open: true });
  say(tom, 'together', { kind: 'doc', id: 'd', title: 'Plan', open: false });
  expect(notes.snapshot().together).toBe('doc');
  say(mei, 'together', { kind: 'doc', id: 'd', title: 'Plan', open: false });
  expect(notes.snapshot().together).toBeNull();
  say(tom, 'together', { kind: 'board', id: 'b', title: 'Map', open: true });
  expect(notes.snapshot().together).toBe('board');
  notes.left(tom);
  expect(notes.snapshot().together).toBeNull();
});

test('finds web addresses, and nothing else becomes a link', () => {
  const links = (text: string) => partsOf(text).filter((p) => p.href).map((p) => [p.text, p.href]);
  expect(partsOf('See https://wren.test/a?b=1, then (http://x.test/y_(z)).')).toEqual([
    { text: 'See ' },
    { text: 'https://wren.test/a?b=1', href: 'https://wren.test/a?b=1' },
    { text: ', then (' },
    { text: 'http://x.test/y_(z)', href: 'http://x.test/y_(z)' },
    { text: ').' },
  ]);
  for (const text of ['javascript:alert(1)', 'data:text/html,x', '<img src=x onerror=alert(1)>', 'https://', 'wren.test', '']) expect(links(text)).toEqual([]);
  expect(links('<a href="https://x.test">x</a>')).toEqual([['https://x.test', 'https://x.test/']]);
  for (const text of ['a https://x.test b', 'https://', 'plain', 'https://x.test)']) expect(partsOf(text).map((p) => p.text).join('')).toBe(text);
});

test('a guest is marked wherever their words show, whatever name they picked', () => {
  expect(marked(ann, 'Ann')).toBe('Ann (guest)');
  // A guest who takes the name of someone in the team does not pass for them.
  expect(marked('guest:Mei Tanaka-7', 'Mei Tanaka')).toBe('Mei Tanaka (guest)');
  expect(marked(mei, 'Mei Tanaka')).toBe('Mei Tanaka');
  expect(marked(tom, 'Tom')).toBe('Tom');
});
