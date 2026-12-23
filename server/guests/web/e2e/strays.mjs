// A guest with a page of their own making, who does not go when told to. The
// call server alone would let them stay or come back with an old pass, so the
// guest service has to keep taking them out.
//
//   ../../local-up.sh, then: node e2e/strays.mjs
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { Host, callSecret, newKey } from './host.mjs';

const base = process.env.WREN_GUESTS ?? 'http://localhost:8020';
const calls = callSecret(new URL('../../../.local/livekit.yaml', import.meta.url));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const b64 = (v) => Buffer.from(v).toString('base64url');

/** Who is in the call, asked from the call server itself. */
async function inCall(room) {
  const now = Math.floor(Date.now() / 1000);
  const body = `${b64('{"alg":"HS256","typ":"JWT"}')}.${b64(JSON.stringify({ iss: calls.key, sub: 'test', nbf: now - 5, exp: now + 60, video: { roomAdmin: true, room } }))}`;
  const token = `${body}.${createHmac('sha256', calls.secret).update(body).digest('base64url')}`;
  const r = await fetch('http://localhost:7880/twirp/livekit.RoomService/ListParticipants', {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ room }),
  });
  return ((await r.json()).participants ?? []).length;
}
const post = async (path, secret, body) =>
  (await fetch(`${base}/meet/api${path}`, { method: 'POST', headers: { ...(secret && { Authorization: `Bearer ${secret}` }), ...(body && { 'Content-Type': 'application/json' }) }, body: body && JSON.stringify(body) })).json();

/** Lets a guest in and connects them straight to the call server. */
async function guest(name) {
  const host = new Host(base, calls);
  await host.open();
  await host.setKey(newKey());
  const seat = await post(`/links/${host.link}/knock`, null, { name });
  await host.ask('POST', `/let-in/${seat.guest}`);
  const { token } = await post(`/guests/${seat.guest}/pass`, seat.secret);
  const connect = () => new Promise((done) => {
    const socket = new WebSocket(`ws://localhost:7880/rtc?access_token=${token}&protocol=15&auto_subscribe=1&sdk=js`);
    socket.onopen = socket.onerror = done;
  });
  await connect();
  await sleep(500);
  assert.equal(await inCall(host.room), 1, `${name} is in`);
  return { host, seat, connect };
}

/** Out within two rounds of the service, also after coming back. */
async function staysOut(what, { host, connect }) {
  await sleep(7000);
  assert.equal(await inCall(host.room), 0, `${what}: is out`);
  await connect();
  await sleep(7000);
  assert.equal(await inCall(host.room), 0, `${what}: is out again after coming back`);
  console.log(`ok  ${what}`);
}

const [taken, left, ended, fine] = await Promise.all(['Ann', 'Bob', 'Cy', 'Dee'].map(guest));
await sleep(3500);
assert.equal(await inCall(fine.host.room), 1);
await Promise.all([
  taken.host.ask('POST', `/send-away/${taken.seat.guest}`).then((r) => assert.equal(r.was_in, true)).then(() => staysOut('taken out', taken)),
  post(`/guests/${left.seat.guest}/leave`, left.seat.secret).then(() => staysOut('said "I left" and did not go', left)),
  ended.host.ask('POST', '/end').then(() => staysOut('the meeting is over', ended)),
]);
assert.equal(await inCall(fine.host.room), 1, 'who is let in is left alone');
console.log('ok  who is let in is left alone');
const other = await fetch(`${base}/meet/api/host/${fine.host.link}`, { method: 'PUT', headers: { Authorization: `Bearer ${taken.host.pass}`, 'Content-Type': 'application/json' }, body: '{"open":true}' });
assert.equal(other.status, 422, 'a link cannot be used for another call');
console.log('ok  a link cannot be used for another call');
process.exit(0);
