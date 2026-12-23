// Plays the Wren app of somebody who is in a meeting: opens the door of a
// guest link, sees who knocks and answers. Used by the tests in this folder.
import { createHash, createHmac, randomBytes, webcrypto } from 'node:crypto';
import { readFileSync } from 'node:fs';

const b64 = (v) => Buffer.from(v).toString('base64url');

/** The call server's key and secret, from its config file. Never printed. */
export function callSecret(file) {
  const m = readFileSync(file, 'utf8').match(/keys:\s*\n\s+(\S+):\s*(\S+)/);
  if (!m) throw new Error(`no key in ${file}`);
  return { key: m[1], secret: m[2] };
}

export function makePass({ key, secret }, identity, room) {
  const now = Math.floor(Date.now() / 1000);
  const body = `${b64(JSON.stringify({ alg: 'HS256', typ: 'JWT' }))}.${b64(JSON.stringify({ iss: key, sub: identity, nbf: now - 5, exp: now + 600, video: { roomJoin: true, room } }))}`;
  return `${body}.${createHmac('sha256', secret).update(body).digest('base64url')}`;
}

export async function lock(link, secret, key, title) {
  const aes = await webcrypto.subtle.importKey('raw', Buffer.from(secret, 'base64url'), 'AES-GCM', false, ['encrypt']);
  const iv = randomBytes(12);
  const box = await webcrypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: Buffer.from(`wren-guest-key:1:${link}`) }, aes, Buffer.from(JSON.stringify({ k: key, t: title })));
  return b64(Buffer.concat([iv, Buffer.from(box)]));
}

/** The id of a link says which room it is for (link_id in src/doors.rs). */
export function linkFor(room) {
  const random = randomBytes(16);
  return b64(Buffer.concat([random, createHash('sha256').update('wren-guest-door:1:').update(random).update(room).digest().subarray(0, 8)]));
}

export class Host {
  constructor(base, calls, room = `test-${randomBytes(6).toString('hex')}`) {
    this.base = base;
    this.room = room;
    this.link = linkFor(room);
    this.secret = randomBytes(16).toString('base64url');
    this.pass = makePass(calls, 'host-device', room);
    this.rev = 0;
  }
  get url() {
    return `${this.base}/meet/${this.link}#${this.secret}`;
  }
  async ask(method, path = '', body) {
    const r = await fetch(`${this.base}/meet/api/host/${this.link}${path}`, {
      method,
      headers: { Authorization: `Bearer ${this.pass}`, ...(body ? { 'Content-Type': 'application/json' } : {}) },
      body: body && JSON.stringify(body),
    });
    if (!r.ok) throw new Error(`${method} ${path}: ${r.status}`);
    return r.json();
  }
  open(open = true) {
    return this.ask('PUT', '', { open });
  }
  async setKey(key, title = 'Launch plan') {
    await this.ask('PUT', '/key', { locked: await lock(this.link, this.secret, key, title), made: Date.now() });
  }
  /** Waits until the door looks right. */
  async until(ok, why, seconds = 15) {
    const end = Date.now() + seconds * 1000;
    let view = await this.ask('GET');
    while (!ok(view)) {
      if (Date.now() > end) throw new Error(`waited ${seconds} s for ${why}: ${JSON.stringify(view)}`);
      view = await this.ask('GET', `?rev=${view.rev}`);
    }
    return view;
  }
}

export const newKey = () => randomBytes(32).toString('base64url');
