// Plays a teammate's app in a call: says and hears the locked messages, and
// shows made-up screens. together.mjs puts this into a browser page.
import { ExternalE2EEKeyProvider, Room, RoomEvent } from 'livekit-client';
import E2EEWorker from 'livekit-client/e2ee-worker?worker&inline';
import { CallWire } from '../src/wire';

const json = (o) => new TextEncoder().encode(JSON.stringify(o));

/** A picture of a page with some text, which changes all the time. */
function drawn(title, colour) {
  const c = Object.assign(document.createElement('canvas'), { width: 1280, height: 800 });
  const g = c.getContext('2d');
  let n = 0;
  setInterval(() => {
    g.fillStyle = '#ffffff';
    g.fillRect(0, 0, 1280, 800);
    g.fillStyle = colour;
    g.fillRect(0, 0, 1280, 72);
    g.fillStyle = '#ffffff';
    g.font = '600 32px system-ui';
    g.fillText(title, 40, 47);
    g.fillStyle = '#d9dbe1';
    for (let i = 0; i < 11; i++) g.fillRect(40, 120 + i * 56, 500 + ((i * 337) % 640), 22);
    g.fillStyle = colour;
    g.fillRect(40, 752, (n += 8) % 1200, 10);
  }, 100);
  return c.captureStream(10).getVideoTracks()[0];
}

window.mate = {
  heard: [],
  async join({ url, token, key, name, tellOn, first }) {
    const keys = new ExternalE2EEKeyProvider();
    const wire = new CallWire(key);
    const room = new Room({ encryption: { keyProvider: keys, worker: new E2EEWorker() } });
    const me = room.localParticipant;
    this.say = async (topic, data, to) => {
      for (const piece of await wire.lock(me.identity, topic, data)) await me.publishData(piece, { reliable: true, topic: 'wren.wire', destinationIdentities: to && [to] });
    };
    this.setKey = (next) => (wire.newSecret(next), keys.setKey(next));
    this.show = (title, colour, track) => me.publishTrack(drawn(title, colour), { source: 'screen_share', name: track });
    this.stopShowing = async (track) => me.unpublishTrack([...me.trackPublications.values()].find((p) => p.trackName === track).track);
    this.unlocked = (topic, data) => me.publishData(json({ t: topic, d: data }), { reliable: true, topic: 'wren.wire' });
    this.leave = () => room.disconnect();
    /** What somebody new is told. The app does it when they connect, the page when they can hear. */
    this.before = [];
    room
      .on(tellOn, async (p) => {
        for (const [topic, data] of this.before) await this.say(topic, data, p.identity);
      })
      .on(RoomEvent.DataReceived, async (data, from, _kind, topic) => {
        if (!from) return;
        if (topic === 'wren.who') await me.publishData(json({ name }), { reliable: true, topic: 'wren.name', destinationIdentities: [from.identity] });
        if (topic !== 'wren.wire') return;
        const m = await wire.open(from.identity, data);
        if (m) this.heard.push({ from: from.identity, ...m });
      });
    await keys.setKey(key);
    await room.setE2EEEnabled(true);
    await room.connect(url, token);
    // A device can speak before the others know that it came in.
    if (first) await this.say(...first);
  },
};
