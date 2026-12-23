import { expect, test } from 'vitest';
import { arrange, columnsFor, startOf } from './screens';

test('one screen is large and has nothing to go back to', () => {
  expect(arrange(['a'])).toEqual({ large: ['a'], small: [] });
  expect(arrange(['a'], 'a')).toEqual({ large: ['a'], small: [] });
  expect(arrange([])).toEqual({ large: [], small: [] });
});

test('several screens share the large place at the same size', () => {
  expect(arrange(['a', 'b'])).toEqual({ large: ['a', 'b'], small: [] });
  expect(arrange(['a', 'b', 'c', 'd'])).toEqual({ large: ['a', 'b', 'c', 'd'], small: [] });
});

test('more than four: the first four are large, the rest are small tiles', () => {
  expect(arrange(['a', 'b', 'c', 'd', 'e', 'f'])).toEqual({ large: ['a', 'b', 'c', 'd'], small: ['e', 'f'] });
});

test('an enlarged screen has the place alone; the others keep their order', () => {
  expect(arrange(['a', 'b', 'c'], 'b')).toEqual({ large: ['b'], small: ['a', 'c'], enlarged: 'b' });
});

test('a new screen does not push an enlarged one away', () => {
  expect(arrange(['a', 'b', 'new'], 'a')).toEqual({ large: ['a'], small: ['b', 'new'], enlarged: 'a' });
});

test('when the enlarged screen ends, all are back at their normal size', () => {
  expect(arrange(['a', 'c'], 'b')).toEqual({ large: ['a', 'c'], small: [] });
});

test('two screens are stacked in a place like a page, side by side in a wide one', () => {
  expect(columnsFor(760, 600, 2, 10)).toBe(1);
  expect(columnsFor(1400, 500, 2, 10)).toBe(2);
  expect(columnsFor(390, 600, 2, 10)).toBe(1);
});

test('three and four screens make two rows of two', () => {
  expect(columnsFor(960, 600, 3, 10)).toBe(2);
  expect(columnsFor(960, 600, 4, 10)).toBe(2);
});

test('a very wide place gets one row, a very tall one gets one column', () => {
  expect(columnsFor(2400, 300, 4, 10)).toBe(4);
  expect(columnsFor(300, 1200, 3, 10)).toBe(1);
});

test('one screen, or a place that is not measured yet, gets one column', () => {
  expect(columnsFor(960, 600, 1, 10)).toBe(1);
  expect(columnsFor(0, 0, 3, 10)).toBe(1);
});

test('a last row that is not full sits in the middle', () => {
  // Three in two columns: four tracks, the third tile takes tracks 2 and 3.
  expect([0, 1, 2].map((i) => startOf(i, 3, 2))).toEqual([undefined, undefined, 2]);
  // Four in three columns: six tracks, the fourth tile takes tracks 3 and 4.
  expect(startOf(3, 4, 3)).toBe(3);
  // Five in three columns: the last two start at track 2.
  expect([3, 4].map((i) => startOf(i, 5, 3))).toEqual([2, undefined]);
  // A full last row, and one column, need nothing.
  expect([0, 1, 2, 3].map((i) => startOf(i, 4, 2))).toEqual([undefined, undefined, undefined, undefined]);
  expect([0, 1, 2].map((i) => startOf(i, 3, 1))).toEqual([undefined, undefined, undefined]);
});
