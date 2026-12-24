// What the devices in a call tell each other, as this page shows it: the chat,
// the captions and the notices. The messages come from wire.ts, already
// opened. What each one holds is written down at the top of
// app/lib/features/meetings/call_together.dart.
import type { Message } from './wire';

export const GUEST_PREFIX = 'guest:';
export const isGuest = (identity: string) => identity.startsWith(GUEST_PREFIX);

/**
 * A name where words of that person are shown (chat, captions). A guest picks their own name, so it
 * always carries "(guest)", as on the video tiles and in the app: nobody can pass for a teammate.
 */
export const marked = (identity: string, name: string) => (isGuest(identity) ? `${name} (guest)` : name);

export interface Line {
  id: string;
  /** The device that wrote it. */
  from: string;
  mine: boolean;
  text: string;
  at: number;
}

export interface Caption {
  id: string;
  /** Whose words these are. */
  who: string;
  text: string;
}

export interface Notes {
  lines: readonly Line[];
  /** How many lines came while the chat was closed. */
  unread: number;
  recording: boolean;
  /** Speech is being turned into text by a service. */
  captioning: boolean;
  captions: readonly Caption[];
  /** What the team works on together. Guests cannot open it. */
  together: 'doc' | 'board' | null;
}

const MOST_LINES = 2000;
const LONGEST_LINE = 10_000;
const MOST_CAPTIONS = 3;
/** A caption goes away this long after its last word. */
export const CAPTION_STAYS = 7000;

const isId = (v: unknown): v is string => typeof v === 'string' && v.length > 0 && v.length <= 200;

export class CallNotes {
  private notes: Notes = { lines: [], unread: 0, recording: false, captioning: false, captions: [], together: null };
  private readonly listeners = new Set<() => void>();
  private reading = false;
  private readonly recorders = new Set<string>();
  private readonly canCaption = new Set<string>();
  private readonly wantCaptions = new Set<string>();
  private readonly fading = new Map<string, ReturnType<typeof setTimeout>>();
  private opened: { by: string; id: string } | null = null;

  // For React's useSyncExternalStore.
  readonly subscribe = (listener: () => void) => {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  };
  readonly snapshot = () => this.notes;

  /** A message from another device in the call. */
  heard(from: string, { topic, data }: Message) {
    if (topic === 'chat') return this.line(from, data);
    if (topic === 'captions') {
      // Only the team has the service. Who wants captions is anyone's choice.
      this.mark(this.canCaption, from, data.can === true && !isGuest(from));
      this.mark(this.wantCaptions, from, data.want === true);
      return this.settle();
    }
    // The rest is for the team to say, not for other guests.
    if (isGuest(from)) return;
    if (topic === 'rec') {
      this.mark(this.recorders, from, data.on === true);
      this.settle();
    } else if (topic === 'caption') this.caption(from, data);
    else if (topic === 'together') this.together(from, data);
  }

  /** Somebody is not in the call any more. */
  left(who: string) {
    for (const those of [this.recorders, this.canCaption, this.wantCaptions]) those.delete(who);
    if (this.opened?.by === who) {
      this.opened = null;
      this.change({ together: null });
    }
    this.settle();
  }

  /** A line of my own that went out. */
  wrote(line: Line) {
    this.add(line);
  }

  mine(): Line[] {
    return this.notes.lines.filter((l) => l.mine);
  }

  /** The chat is on the screen now, or not any more. */
  read(open: boolean) {
    this.reading = open;
    if (open && this.notes.unread) this.change({ unread: 0 });
  }

  close() {
    this.fading.forEach((timer) => clearTimeout(timer));
    this.fading.clear();
  }

  private change(some: Partial<Notes>) {
    this.notes = { ...this.notes, ...some };
    this.listeners.forEach((l) => l());
  }

  private mark(those: Set<string>, who: string, yes: boolean) {
    if (yes) those.add(who);
    else those.delete(who);
  }

  private settle() {
    const recording = this.recorders.size > 0;
    const captioning = this.canCaption.size > 0 && this.wantCaptions.size > 0;
    if (recording !== this.notes.recording || captioning !== this.notes.captioning) this.change({ recording, captioning });
  }

  private line(from: string, { id, text, at }: Record<string, unknown>) {
    if (!isId(id) || typeof text !== 'string' || !text.trim()) return;
    // A clock that runs ahead must not keep a line at the end for ever.
    const now = Date.now();
    this.add({ id, from, mine: false, text: text.trim().slice(0, LONGEST_LINE), at: typeof at === 'number' && at > 0 ? Math.min(at, now) : now });
  }

  private add(line: Line) {
    const { lines, unread } = this.notes;
    // Somebody who knows I am new sends me lines that I may have already.
    if (lines.some((l) => l.id === line.id && l.from === line.from)) return;
    let after = lines.length;
    while (after > 0 && lines[after - 1].at > line.at) after--;
    this.change({
      lines: [...lines.slice(0, after), line, ...lines.slice(after)].slice(-MOST_LINES),
      unread: line.mine || this.reading ? unread : unread + 1,
    });
  }

  private caption(from: string, { id, text, who }: Record<string, unknown>) {
    if (!isId(id) || typeof text !== 'string') return;
    const key = `${from}/${id}`;
    const said: Caption = { id: key, who: isId(who) ? who : from, text: text.trim().slice(0, 1000) };
    const { captions } = this.notes;
    const known = captions.some((c) => c.id === key);
    clearTimeout(this.fading.get(key));
    this.fading.set(key, setTimeout(() => this.fade(key), CAPTION_STAYS));
    this.change({ captions: known ? captions.map((c) => (c.id === key ? said : c)) : [...captions, said].slice(-MOST_CAPTIONS) });
  }

  private fade(key: string) {
    this.fading.delete(key);
    this.change({ captions: this.notes.captions.filter((c) => c.id !== key) });
  }

  private together(from: string, { kind, id, open }: Record<string, unknown>) {
    if ((kind !== 'doc' && kind !== 'board') || !isId(id)) return;
    if (open === true) {
      if (this.opened?.id === id) return;
      this.opened = { by: from, id };
      this.change({ together: kind });
    } else if (this.opened?.id === id && this.opened.by === from) {
      // Only who opened it closes it for everyone.
      this.opened = null;
      this.change({ together: null });
    }
  }
}

/** A piece of a chat line: plain words, or a web address that can be clicked. */
export type Part = { text: string; href?: string };

function address(text: string): string | null {
  try {
    const url = new URL(text);
    return url.protocol === 'https:' || url.protocol === 'http:' ? url.href : null;
  } catch {
    return null;
  }
}

/** Finds the web addresses in a line. Only http and https become links. */
export function partsOf(text: string): Part[] {
  const parts: Part[] = [];
  let from = 0;
  for (const found of text.matchAll(/\bhttps?:\/\/[^\s<>"]+/gi)) {
    // A full stop or a bracket after an address is not part of it.
    let shown = found[0].replace(/[.,;:!?'’”*]+$/, '');
    while (shown.endsWith(')') && shown.split(')').length > shown.split('(').length) shown = shown.slice(0, -1).replace(/[.,;:!?'’”*]+$/, '');
    const href = address(shown);
    if (!href) continue;
    if (found.index > from) parts.push({ text: text.slice(from, found.index) });
    parts.push({ text: shown, href });
    from = found.index + shown.length;
  }
  if (from < text.length) parts.push({ text: text.slice(from) });
  return parts;
}
