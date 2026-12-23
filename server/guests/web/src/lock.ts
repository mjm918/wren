// The key of the call arrives locked. The secret that opens it is the part of
// the link after the "#", which the browser never sends to the server. The
// app locks it in app/lib/features/meetings/guest_lock.dart.
//
// AES-128-GCM. `locked` is base64url of: 12 random bytes, then the locked
// text with its 16 byte tag. The link's id is bound in, so a lock made for
// one link cannot be passed off as another's.

export interface CallSecret {
  key: string;
  title: string;
}

function bytes(base64url: string): Uint8Array<ArrayBuffer> {
  const raw = atob(base64url.replace(/-/g, '+').replace(/_/g, '/'));
  return Uint8Array.from(raw, (c) => c.charCodeAt(0));
}

/** True when the part after the "#" can be a secret (16 bytes). */
export function goodSecret(secret: string): boolean {
  return /^[A-Za-z0-9_-]{22}$/.test(secret);
}

export async function unlock(link: string, secret: string, locked: string): Promise<CallSecret> {
  const box = bytes(locked);
  const aes = await crypto.subtle.importKey('raw', bytes(secret), 'AES-GCM', false, ['decrypt']);
  const bound = new TextEncoder().encode(`wren-guest-key:1:${link}`);
  const open = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: box.slice(0, 12), additionalData: bound }, aes, box.slice(12));
  const said = JSON.parse(new TextDecoder().decode(open)) as { k?: unknown; t?: unknown };
  if (typeof said.k !== 'string' || said.k.length < 32) throw new Error('no key inside');
  return { key: said.k, title: typeof said.t === 'string' ? said.t : '' };
}
