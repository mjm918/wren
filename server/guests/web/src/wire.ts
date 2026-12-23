// Small messages between the devices in a call: chat, captions, notices.
//
// They are locked here, with a key made from the call's own secret. The call
// server passes them on but cannot read them, and cannot make one up: what
// does not open with the call's secret, or says it is from someone else, is
// dropped. (The call library alone would also take unlocked messages.)
//
// The app does the same in app/lib/features/meetings/call_wire.dart; the two
// must stay alike. wire.samples.json holds messages made by both sides, and
// both sides' tests open the other's.
//
// Lock: AES-256-GCM. Key: HKDF-SHA256 of the call's secret, salt
// "wren.call.wire". The sender's id is bound to it. A locked message is cut
// into pieces the call server takes: `1 | id (8) | piece (2) | count (2) | part`.

type Bytes = Uint8Array<ArrayBuffer>;

export interface Message {
  topic: string;
  data: Record<string, unknown>;
}

export const MAX_PIECE = 12000;
/** One message may not be larger than this, so nobody can fill the memory. */
export const MAX_MESSAGE = 4 * 1024 * 1024;
const HEAD = 13;
const NONCE = 12;
const TAG = 16;

const utf8 = (text: string): Bytes => new TextEncoder().encode(text);

async function keyFrom(secret: string): Promise<CryptoKey> {
  const from = await crypto.subtle.importKey('raw', utf8(secret), 'HKDF', false, ['deriveKey']);
  return crypto.subtle.deriveKey({ name: 'HKDF', hash: 'SHA-256', salt: utf8('wren.call.wire'), info: new Uint8Array() }, from, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
}

function joined(parts: Uint8Array[]): Bytes {
  const whole = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    whole.set(p, at);
    at += p.length;
  }
  return whole;
}

const isObject = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v);

export class CallWire {
  /** The key now, and the one before it: a message can cross a key change. */
  private keys: { secret: string; key: Promise<CryptoKey> }[] = [];
  private readonly parts = new Map<string, { count: number; got: Map<number, Uint8Array> }>();
  private readonly seen = new Set<string>();
  private opening: Promise<unknown> = Promise.resolve();

  constructor(secret: string) {
    this.newSecret(secret);
  }

  newSecret(secret: string) {
    if (this.keys[0]?.secret === secret) return;
    this.keys = [{ secret, key: keyFrom(secret) }, ...this.keys].slice(0, 2);
  }

  /** Locks a message from me (`from`) and cuts it into pieces to send. */
  async lock(from: string, topic: string, data: Record<string, unknown>): Promise<Bytes[]> {
    const plain = utf8(JSON.stringify({ t: topic, d: data }));
    const size = NONCE + plain.length + TAG;
    if (size > MAX_MESSAGE) throw new RangeError('This is too large to send in a call.');
    const iv = crypto.getRandomValues(new Uint8Array(NONCE));
    const locked = await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: utf8(from) }, await this.keys[0].key, plain);
    const whole = joined([iv, new Uint8Array(locked)]);
    const id = crypto.getRandomValues(new Uint8Array(8));
    const count = Math.ceil(size / MAX_PIECE);
    return Array.from({ length: count }, (_, i) =>
      joined([new Uint8Array([1, ...id, i >> 8, i & 255, count >> 8, count & 255]), whole.subarray(i * MAX_PIECE, (i + 1) * MAX_PIECE)]),
    );
  }

  /**
   * Takes one piece from `from`. Gives the message when it is complete and
   * really from them, else null. Answers come in the order of the pieces.
   */
  open(from: string, piece: Uint8Array): Promise<Message | null> {
    const answer = this.opening.then(() => this.take(from, piece));
    this.opening = answer.catch(() => {});
    return answer;
  }

  private async take(from: string, piece: Uint8Array): Promise<Message | null> {
    if (piece.length <= HEAD || piece[0] !== 1) return null;
    const id = `${from}/${piece.subarray(1, 9).join('.')}`;
    const i = (piece[9] << 8) | piece[10];
    const count = (piece[11] << 8) | piece[12];
    if (count === 0 || i >= count || count * MAX_PIECE > MAX_MESSAGE + MAX_PIECE || this.seen.has(id)) return null;
    let whole: Bytes;
    if (count === 1) {
      whole = piece.slice(HEAD) as Bytes;
    } else {
      const p = this.parts.get(id) ?? { count, got: new Map<number, Uint8Array>() };
      if (p.count !== count) return null;
      this.parts.set(id, p);
      p.got.set(i, piece.slice(HEAD));
      if (p.got.size < count) {
        // Half messages that never got finished do not pile up.
        for (const old of this.parts.keys()) {
          if (this.parts.size <= 64) break;
          this.parts.delete(old);
        }
        return null;
      }
      this.parts.delete(id);
      whole = joined(Array.from({ length: count }, (_, n) => p.got.get(n)!));
    }
    if (whole.length < NONCE + TAG) return null;
    for (const { key } of this.keys) {
      let plain: ArrayBuffer;
      try {
        plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: whole.subarray(0, NONCE), additionalData: utf8(from) }, await key, whole.subarray(NONCE));
      } catch {
        continue;
      }
      let said: unknown;
      try {
        said = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(plain));
      } catch {
        return null;
      }
      if (!isObject(said) || typeof said.t !== 'string' || !isObject(said.d)) return null;
      // Each message counts once, also when the server sends it again.
      this.seen.add(id);
      if (this.seen.size > 20000) this.seen.delete(this.seen.values().next().value!);
      return { topic: said.t, data: said.d };
    }
    return null;
  }
}
