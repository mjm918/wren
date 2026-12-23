// The call itself: LiveKit's own web kit, with sound and picture locked in
// this browser before they leave it.
import { ExternalE2EEKeyProvider, type LocalTrack, type Participant, Room, RoomEvent, isE2EESupported } from 'livekit-client';
import E2EEWorker from 'livekit-client/e2ee-worker?worker';
import { CallNotes, isGuest } from './notes';
import { CallWire } from './wire';

// Small notes between the devices in the call, the same ones the app uses
// (app/lib/features/meetings/livekit_call.dart). They are encrypted too.
const HAND = 'wren.hand';
const WHO = 'wren.who';
const NAME = 'wren.name';

/** Everything newer goes under this one topic, locked by wire.ts. */
const WIRE = 'wren.wire';

/**
 * LiveKit's number for "encrypted with AES-GCM". The app marks its notes with
 * it. (This web kit encrypts its notes too, but does not mark them.)
 */
const GCM = 1;

/** Without this the call could not be encrypted, so there is no call. */
export const canCall = () => window.isSecureContext && 'mediaDevices' in navigator && isE2EESupported();

export interface Extras {
  /**
   * Names of teammates, and of guests who wrote something. The call server
   * only knows the teammates' devices by a code.
   */
  names: ReadonlyMap<string, string>;
  hands: ReadonlySet<string>;
}

export class GuestCall {
  readonly room: Room;
  /** The chat, the captions and the notices. */
  readonly notes = new CallNotes();
  private wire?: CallWire;
  /** Who has been sent the lines I wrote before they came. */
  private readonly told = new Set<string>();
  /** Pieces from somebody the call server has not told me about yet. */
  private strays: { piece: Uint8Array; at: number }[] = [];
  private readonly keys = new ExternalE2EEKeyProvider();
  private readonly worker = new E2EEWorker();
  private extras: Extras = { names: new Map(), hands: new Set() };
  private readonly listeners = new Set<() => void>();
  private asking?: ReturnType<typeof setInterval>;
  private myHand = false;

  constructor() {
    this.room = new Room({
      adaptiveStream: true,
      dynacast: true,
      encryption: { keyProvider: this.keys, worker: this.worker },
    });
    this.room
      .on(RoomEvent.DataReceived, (data, from, _kind, topic, encrypted) => {
        if (topic === WIRE) {
          if (from) void this.take(from, data);
          else this.strays = [...this.strays.filter((s) => s.at > Date.now() - 10_000), { piece: data, at: Date.now() }].slice(-64);
        } else if (from) this.heard(from.identity, topic, data, encrypted === GCM);
      })
      .on(RoomEvent.ParticipantActive, (p) => this.welcome(p))
      .on(RoomEvent.ParticipantConnected, (p) => {
        if (p.isActive) this.welcome(p);
        // What they said before I knew them. It opens only for who wrote it.
        for (const { piece } of this.strays) void this.take(p, piece);
        this.askNames();
        // Somebody new does not know that my hand is up.
        if (this.myHand) void this.say(HAND, { up: true });
      })
      .on(RoomEvent.ParticipantDisconnected, (p) => {
        this.told.delete(p.identity);
        this.notes.left(p.identity);
        // Their name stays: it stands in the chat.
        this.change((_, hands) => hands.delete(p.identity));
      })
      .on(RoomEvent.Reconnected, () => this.askNames());
  }

  setKey(key: string): Promise<void> {
    if (this.wire) this.wire.newSecret(key);
    else this.wire = new CallWire(key);
    // A text key is turned into the real one the same way in the app.
    return this.keys.setKey(key);
  }

  async join(url: string, token: string, tracks: LocalTrack[]): Promise<void> {
    await this.room.setE2EEEnabled(true);
    await this.room.connect(url, token);
    this.askNames();
    for (const track of tracks) await this.room.localParticipant.publishTrack(track).catch(() => track.stop());
  }

  async close(): Promise<void> {
    clearInterval(this.asking);
    this.notes.close();
    await this.room.disconnect().catch(() => {});
    this.worker.terminate();
  }

  async setHand(up: boolean): Promise<void> {
    await this.say(HAND, { up });
    this.myHand = up;
    this.change((_, hands) => (up ? hands.add(this.room.localParticipant.identity) : hands.delete(this.room.localParticipant.identity)));
  }

  /** Writes a line in the meeting's chat. */
  async write(text: string): Promise<void> {
    const line = { id: crypto.randomUUID(), text, at: Date.now() };
    await this.tell('chat', line);
    this.notes.wrote({ ...line, from: this.room.localParticipant.identity, mine: true });
  }

  // For React's useSyncExternalStore.
  readonly subscribe = (listener: () => void) => {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  };
  readonly snapshot = () => this.extras;

  private change(edit: (names: Map<string, string>, hands: Set<string>) => void) {
    const next = { names: new Map(this.extras.names), hands: new Set(this.extras.hands) };
    edit(next.names, next.hands);
    this.extras = next;
    this.listeners.forEach((l) => l());
  }

  private say(topic: string, note: object): Promise<void> {
    return this.room.localParticipant.publishData(new TextEncoder().encode(JSON.stringify(note)), { reliable: true, topic });
  }

  /**
   * Sends a locked message to everyone in the call, or for one device. (The
   * call library hides the address of an encrypted message too, so everyone
   * gets that one as well. Who has a line already takes it only once.)
   */
  private async tell(topic: string, body: Record<string, unknown>, to?: string): Promise<void> {
    const me = this.room.localParticipant;
    const data = to ? { ...body, to } : body;
    for (const piece of await this.wire!.lock(me.identity, topic, data)) {
      await me.publishData(piece, { reliable: true, topic: WIRE, destinationIdentities: to ? [to] : undefined });
    }
  }

  private async take(from: Participant, piece: Uint8Array) {
    const message = await this.wire?.open(from.identity, piece);
    // Locked messages reach everyone, so each device looks who one is for.
    const to = message?.data.to;
    if (!message || (to !== undefined && to !== this.room.localParticipant.identity)) return;
    // A guest's name comes from the server. It is kept for when they leave.
    const { identity, name } = from;
    if (isGuest(identity) && name && this.extras.names.get(identity) !== name) this.change((names) => names.set(identity, name));
    this.notes.heard(from.identity, message);
  }

  /** Sends somebody who just came in what I wrote before. The others do too. */
  private welcome(p: Participant) {
    if (p.isLocal || this.told.has(p.identity)) return;
    this.told.add(p.identity);
    void (async () => {
      for (const { id, text, at } of this.notes.mine()) await this.tell('chat', { id, text, at }, p.identity);
    })().catch(() => {});
  }

  private heard(from: string, topic: string | undefined, data: Uint8Array, marked: boolean) {
    let note: { up?: unknown; name?: unknown };
    try {
      note = JSON.parse(new TextDecoder().decode(data));
    } catch {
      return;
    }
    if (topic === HAND) this.change((_, hands) => (note.up === true ? hands.add(from) : hands.delete(from)));
    // Another guest's name comes from the server, not from the guest. A
    // teammate's name must come encrypted: only the call's own devices can.
    const name = note.name;
    if (topic === NAME && marked && typeof name === 'string' && name.trim() && !isGuest(from)) {
      this.change((names) => names.set(from, name.trim().slice(0, 60)));
    }
  }

  /** Asks the teammates' apps for their names until all have answered. */
  private askNames() {
    clearInterval(this.asking);
    let tries = 0;
    const ask = () => {
      const missing = [...this.room.remoteParticipants.keys()].some((id) => !isGuest(id) && !this.extras.names.has(id));
      if (!missing || ++tries > 10) clearInterval(this.asking);
      else void this.say(WHO, {}).catch(() => {});
    };
    this.asking = setInterval(ask, 1500);
    ask();
  }
}
