// Where shared screens go on the stage, as in the app
// (app/lib/features/meetings/call_stage.dart).

/** A shown screen is about this wide for its height. */
const SHAPE = 16 / 10;

/** At most this many screens share the large place. With more, every picture gets too small to read. */
export const MOST_SAME_SIZE = 4;

/** Which screens are in the large place, and which are small tiles beside it. */
export type Arranged = {
  large: string[];
  small: string[];
  /** The one that was made large, when there are others to go back to. */
  enlarged?: string;
};

/**
 * Normal size: all screens share the large place at the same size. When one
 * was picked, it has the place alone and the others are small tiles. A new
 * screen never pushes a picked one away, and when the picked one ends
 * everything is back at its normal size.
 */
export function arrange(ids: readonly string[], picked?: string): Arranged {
  if (picked !== undefined && ids.length > 1 && ids.includes(picked)) return { large: [picked], small: ids.filter((id) => id !== picked), enlarged: picked };
  return { large: ids.slice(0, MOST_SAME_SIZE), small: ids.slice(MOST_SAME_SIZE) };
}

/**
 * How many columns show `count` screens of the same size largest in a place
 * of this size. Every number is tried; the one with the widest 16:10 picture
 * wins. So two screens are stacked or stand side by side, and three or four
 * make two rows of two (one row or one column in a very wide or tall place).
 */
export function columnsFor(width: number, height: number, count: number, gap: number): number {
  let best = 1;
  let bestWidth = -1;
  for (let cols = 1; cols <= count; cols++) {
    const rows = Math.ceil(count / cols);
    const w = (width - gap * (cols - 1)) / cols;
    const h = (height - gap * (rows - 1)) / rows;
    const picture = Math.min(w, h * SHAPE);
    if (picture > bestWidth + 0.01) [best, bestWidth] = [cols, picture];
  }
  return best;
}

/**
 * The grid has two tracks for each column, and every tile takes two. So a
 * last row that is not full can sit in the middle: this is the track where
 * tile `index` of `count` starts, or undefined when it just follows on.
 */
export function startOf(index: number, count: number, cols: number): number | undefined {
  const inLastRow = count % cols;
  return inLastRow !== 0 && index === count - inLastRow ? cols - inLastRow + 1 : undefined;
}
