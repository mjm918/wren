// Talks to the guest service (server/guests).

export type GuestState = 'waiting' | 'in' | 'refused' | 'removed' | 'over';

export interface GuestView {
  rev: number;
  state: GuestState;
  key?: { locked: string; made: number };
}

/** What this tab proves itself with after knocking. */
export interface Seat {
  guest: string;
  secret: string;
}

export class ApiProblem extends Error {
  constructor(readonly status: number) {
    super(`the server answered ${status}`);
  }
}

async function ask<T>(path: string, init: RequestInit = {}, seat?: Seat): Promise<T> {
  const headers: Record<string, string> = {};
  if (init.body) headers['Content-Type'] = 'application/json';
  if (seat) headers['Authorization'] = `Bearer ${seat.secret}`;
  const reply = await fetch(`/meet/api${path}`, { ...init, headers, cache: 'no-store' });
  if (!reply.ok) throw new ApiProblem(reply.status);
  return (await reply.json()) as T;
}

export const isOpen = async (link: string, signal?: AbortSignal) => (await ask<{ open: boolean }>(`/links/${link}`, { signal })).open;

export const knock = (link: string, name: string) => ask<Seat>(`/links/${link}/knock`, { method: 'POST', body: JSON.stringify({ name }) });

export const pass = (seat: Seat) => ask<{ url: string; token: string }>(`/guests/${seat.guest}/pass`, { method: 'POST' }, seat);

export const leave = (seat: Seat) => ask(`/guests/${seat.guest}/leave`, { method: 'POST', keepalive: true }, seat).catch(() => {});

const wait = (ms: number, signal: AbortSignal) =>
  new Promise<void>((done) => {
    const timer = setTimeout(done, ms);
    signal.addEventListener('abort', () => (clearTimeout(timer), done()), { once: true });
  });

/**
 * Tells `news` how things stand, now and after every change, until `signal`
 * stops it. The server holds each question open until there is news. `null`
 * means the server does not know this guest any more.
 */
export async function watch(seat: Seat, news: (view: GuestView | null) => void, signal: AbortSignal): Promise<void> {
  let rev = 0;
  while (!signal.aborted) {
    try {
      const view = await ask<GuestView>(`/guests/${seat.guest}?rev=${rev}`, { signal }, seat);
      if (signal.aborted) return;
      if (view.rev !== rev) news(view);
      rev = view.rev;
      if (view.state !== 'waiting' && view.state !== 'in') return;
    } catch (e) {
      if (signal.aborted) return;
      if (e instanceof ApiProblem && (e.status === 404 || e.status === 401)) {
        news(null);
        return;
      }
      await wait(2000, signal);
    }
  }
}
