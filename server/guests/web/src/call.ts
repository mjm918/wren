// The call itself: LiveKit's own web kit, with sound and picture locked in
// this browser before they leave it.
import { ExternalE2EEKeyProvider, type LocalTrack, Room, RoomEvent, isE2EESupported } from 'livekit-client';
import E2EEWorker from 'livekit-client/e2ee-worker?worker';

export const GUEST_PREFIX = 'guest:';
export const isGuest = (identity: string) => identity.startsWith(GUEST_PREFIX);

// Small notes between the devices in the call, the same ones the app uses
// (app/lib/features/meetings/livekit_call.dart). They are encrypted too.
const HAND = 'wren.hand';
const WHO = 'wren.who';
const NAME = 'wren.name';

/**
 * LiveKit's number for "encrypted with AES-GCM". The app marks its notes with
 * it. (This web kit encrypts its notes too, but does not mark them.)
 */
const GCM = 1;

/** Without this the call could not be encrypted, so there is no call. */
export const canCall = () => window.isSecureContext && 'mediaDevices' in navigator && isE2EESupported();

export interface Extras {
  /** Names of teammates. The call server only knows their devices by a code. */
  names: ReadonlyMap<string, string>;
  hands: ReadonlySet<string>;
}

export class GuestCall {
  readonly room: Room;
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
        if (from) this.heard(from.identity, topic, data, encrypted === GCM);
      })
      .on(RoomEvent.ParticipantConnected, () => {
        this.askNames();
        // Somebody new does not know that my hand is up.
        if (this.myHand) void this.say(HAND, { up: true });
      })
      .on(RoomEvent.ParticipantDisconnected, (p) => {
        this.change((names, hands) => {
          names.delete(p.identity);
          hands.delete(p.identity);
        });
      })
      .on(RoomEvent.Reconnected, () => this.askNames());
  }

  setKey(key: string): Promise<void> {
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
    await this.room.disconnect().catch(() => {});
    this.worker.terminate();
  }

  async setHand(up: boolean): Promise<void> {
    await this.say(HAND, { up });
    this.myHand = up;
    this.change((_, hands) => (up ? hands.add(this.room.localParticipant.identity) : hands.delete(this.room.localParticipant.identity)));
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
