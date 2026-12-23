import { MicrophoneIcon, MicrophoneSlashIcon, VideoCameraIcon, VideoCameraSlashIcon } from '@phosphor-icons/react';
import { DisconnectReason, type LocalTrack, type LocalVideoTrack, RoomEvent, createLocalAudioTrack, createLocalVideoTrack } from 'livekit-client';
import { type FormEvent, type ReactNode, type Ref, useCallback, useEffect, useRef, useState } from 'react';
import { ApiProblem, type GuestView, type Seat, isOpen, knock, leave, pass, watch } from './api';
import { GuestCall, canCall } from './call';
import { CallScreen } from './CallScreen';
import { goodSecret, unlock } from './lock';

const bird = `${import.meta.env.BASE_URL}signin/logo.svg`;

/** /meet/<link>#<secret> */
function readLink(): { link: string; secret: string } | null {
  const link = location.pathname.split('/')[2] ?? '';
  const secret = location.hash.slice(1);
  return /^[A-Za-z0-9_-]{16,64}$/.test(link) && goodSecret(secret) ? { link, secret } : null;
}

const NAME_KEY = 'wren.guest.name';
const seatKey = (link: string) => `wren.guest.seat.${link}`;

// Some browsers refuse storage in private windows. The page works without.
const store = {
  get(area: 'localStorage' | 'sessionStorage', key: string): string | null {
    try {
      return window[area].getItem(key);
    } catch {
      return null;
    }
  },
  set(area: 'localStorage' | 'sessionStorage', key: string, value: string | null) {
    try {
      if (value === null) window[area].removeItem(key);
      else window[area].setItem(key, value);
    } catch {
      /* not kept */
    }
  },
};

type Phase =
  | { at: 'looking' }
  | { at: 'closed' }
  | { at: 'ask'; note?: string }
  | { at: 'waiting'; seat: Seat }
  | { at: 'joining'; seat: Seat }
  | { at: 'in'; seat: Seat; call: GuestCall; title: string }
  | { at: 'end'; title: string; text: string; again: boolean };

export function App() {
  const [address, setAddress] = useState(readLink);
  useEffect(() => {
    const changed = () => setAddress(readLink());
    // The browser's Back button can bring this page back with a dead call.
    const shown = (e: PageTransitionEvent) => e.persisted && location.reload();
    window.addEventListener('hashchange', changed);
    window.addEventListener('pageshow', shown);
    return () => {
      window.removeEventListener('hashchange', changed);
      window.removeEventListener('pageshow', shown);
    };
  }, []);

  if (!address) {
    return (
      <Sheet title="This link is not complete">
        <p>Ask for the link again, and open or copy all of it.</p>
      </Sheet>
    );
  }
  if (!canCall()) {
    return (
      <Sheet title="This browser can't join">
        <p>Wren meetings are encrypted, and this browser can't do that. Open the link in a new version of Chrome, Edge, Safari or Firefox.</p>
      </Sheet>
    );
  }
  return <Meeting key={address.link + address.secret} {...address} />;
}

function Meeting({ link, secret }: { link: string; secret: string }) {
  const [phase, setPhase] = useState<Phase>({ at: 'looking' });
  const [name, setName] = useState(() => store.get('localStorage', NAME_KEY) ?? '');
  const media = useMedia();
  const mediaRef = useRef(media);
  mediaRef.current = media;
  const call = useRef<GuestCall | null>(null);
  const stop = useRef<AbortController | null>(null);

  const finish = useCallback(
    (next: Phase) => {
      stop.current?.abort();
      stop.current = null;
      const live = call.current;
      call.current = null;
      void live?.close();
      mediaRef.current.stop();
      store.set('sessionStorage', seatKey(link), null);
      setPhase(next);
    },
    [link],
  );

  /** Follows what the meeting decides about me, from the knock to the end. */
  const follow = useCallback(
    (seat: Seat) => {
      stop.current?.abort();
      const control = new AbortController();
      stop.current = control;
      store.set('sessionStorage', seatKey(link), JSON.stringify(seat));

      const enter = async (view: GuestView) => {
        if (!view.key) return;
        const open = await unlock(link, secret, view.key.locked).catch(() => null);
        if (control.signal.aborted) return;
        if (!open) return finish(ended.badLink);
        if (call.current) {
          // The call has a new key: somebody was taken out.
          await call.current.setKey(open.key);
          return;
        }
        const live = new GuestCall();
        call.current = live;
        live.room.on(RoomEvent.Disconnected, (reason) => {
          if (call.current !== live) return;
          // When I was taken out or it ended, the guest service says so. And
          // when this page is closing or reloading, the seat stays mine.
          const told = reason === DisconnectReason.PARTICIPANT_REMOVED || reason === DisconnectReason.ROOM_DELETED || reason === DisconnectReason.CLIENT_INITIATED;
          if (!told) lost(seat);
        });
        try {
          await live.setKey(open.key);
          const { url, token } = await pass(seat);
          await live.join(url, token, mediaRef.current.take());
          if (call.current === live) setPhase({ at: 'in', seat, call: live, title: open.title || 'Meeting' });
        } catch {
          if (call.current === live) lost(seat);
        }
      };

      const lost = (seat: Seat) => {
        void leave(seat);
        finish(ended.lost);
      };

      let doing = Promise.resolve();
      void watch(
        seat,
        (view) => {
          if (!view) return finish({ at: 'ask', note: 'You were gone for a while. Ask to join again.' });
          if (view.state === 'waiting') return setPhase({ at: 'waiting', seat });
          if (view.state !== 'in') return finish(ended[view.state]);
          setPhase((now) => (now.at === 'in' ? now : { at: 'joining', seat }));
          // One after the other, so a new key never overtakes the joining.
          doing = doing.then(() => enter(view));
        },
        control.signal,
      );
    },
    [finish, link, secret],
  );

  // First look: come back to my seat after a reload, else see if it is on.
  useEffect(() => {
    const saved = store.get('sessionStorage', seatKey(link));
    if (saved) follow(JSON.parse(saved) as Seat);
    else setPhase({ at: 'closed' });
    return () => stop.current?.abort();
  }, [follow, link]);

  // While it is not on, look again every few seconds.
  const looking = phase.at === 'closed' || phase.at === 'ask';
  useEffect(() => {
    if (!looking) return;
    const control = new AbortController();
    const look = async () => {
      const open = await isOpen(link, control.signal).catch(() => null);
      if (control.signal.aborted || open === null) return;
      setPhase((now) => (open && now.at === 'closed' ? { at: 'ask' } : !open && now.at === 'ask' ? { at: 'closed' } : now));
    };
    void look();
    const timer = setInterval(look, 4000);
    return () => {
      control.abort();
      clearInterval(timer);
    };
  }, [link, looking]);

  const [asking, setAsking] = useState(false);
  const ask = async (e: FormEvent) => {
    e.preventDefault();
    if (asking || !name.trim()) return;
    setAsking(true);
    store.set('localStorage', NAME_KEY, name.trim());
    // The browser asks about the microphone now, not in the middle of joining.
    await media.ready();
    try {
      const seat = await knock(link, name.trim());
      setPhase({ at: 'waiting', seat });
      follow(seat);
    } catch (problem) {
      const status = problem instanceof ApiProblem ? problem.status : 0;
      if (status === 404) setPhase({ at: 'closed' });
      else setPhase({ at: 'ask', note: status === 429 ? 'Too many people are asking right now. Try again in a minute.' : status === 422 ? 'Type a name people can read.' : 'Could not ask. Check your connection.' });
    } finally {
      setAsking(false);
    }
  };

  const giveUp = (seat: Seat, next: Phase) => {
    void leave(seat);
    finish(next);
  };

  switch (phase.at) {
    case 'looking':
      return <Sheet busy title="One moment…" />;
    case 'closed':
      return (
        <Sheet busy title="Nobody is here yet">
          <p>The meeting has not started, or the link was turned off. Keep this page open. It checks by itself.</p>
        </Sheet>
      );
    case 'ask':
      return (
        <Sheet title="Join the meeting" wide>
          <form onSubmit={ask}>
            <Preview name={name} media={media} />
            <label htmlFor="name">Your name</label>
            <input id="name" value={name} onChange={(e) => setName(e.target.value)} maxLength={40} autoComplete="name" autoFocus placeholder="So people know who you are" />
            {(phase.note ?? media.problem) && (
              <p className="note" role="status">
                {phase.note ?? media.problem}
              </p>
            )}
            <button className="primary" disabled={!name.trim() || asking}>
              {asking ? 'Asking…' : 'Ask to join'}
            </button>
          </form>
          <p className="small">Encrypted end to end. Only people in the call can see and hear it.</p>
        </Sheet>
      );
    case 'waiting':
      return (
        <Sheet busy title="Waiting to be let in" wide>
          <Preview name={name} media={media} />
          <p>Someone in the meeting has to let you in. Keep this page open.</p>
          <button onClick={() => giveUp(phase.seat, { at: 'ask' })}>Stop waiting</button>
        </Sheet>
      );
    case 'joining':
      return <Sheet busy title="Joining…" />;
    case 'in':
      return <CallScreen call={phase.call} title={phase.title} onLeave={() => giveUp(phase.seat, ended.left)} />;
    case 'end':
      return (
        <Sheet title={phase.title}>
          <p>{phase.text}</p>
          {phase.again && (
            <button className="primary" onClick={() => setPhase({ at: 'closed' })}>
              Ask to join again
            </button>
          )}
        </Sheet>
      );
  }
}

const ended = {
  left: { at: 'end', title: 'You left the meeting', text: 'You can close this page now.', again: true },
  refused: { at: 'end', title: 'You were not let in', text: 'If you think that was a mistake, tell the person who sent you the link.', again: true },
  removed: { at: 'end', title: 'You were taken out of the meeting', text: 'Someone in the meeting did this.', again: false },
  over: { at: 'end', title: 'The meeting is over', text: 'You can close this page now.', again: false },
  lost: { at: 'end', title: 'The call was lost', text: 'Check your connection and try again.', again: true },
  badLink: { at: 'end', title: 'This link does not fit the meeting', text: 'Ask for the link again, and open or copy all of it.', again: false },
} satisfies Record<string, Phase>;

// ---------------------------------------------------------------- parts

function Sheet({ title, children, busy = false, wide = false }: { title: string; children?: ReactNode; busy?: boolean; wide?: boolean }) {
  return (
    <main className="ground">
      <section className={wide ? 'sheet wide' : 'sheet'} aria-busy={busy}>
        <img className={busy ? 'bird busy' : 'bird'} src={bird} alt="" width={56} height={56} />
        <h1 aria-live="polite">{title}</h1>
        {children}
      </section>
    </main>
  );
}

function Preview({ name, media }: { name: string; media: Media }) {
  const video = useRef<HTMLVideoElement>(null);
  const camera = media.camera;
  useEffect(() => {
    const el = video.current;
    if (!camera || !el) return;
    camera.attach(el);
    return () => {
      camera.detach(el);
    };
  }, [camera]);
  return (
    <div className="preview">
      {camera ? <video ref={video} muted playsInline /> : <Face name={name || '?'} />}
      <div className="preview-buttons">
        <RoundButton on={media.micOn} label={media.micOn ? 'Turn microphone off' : 'Turn microphone on'} onClick={() => void media.setMic(!media.micOn)}>
          {media.micOn ? <MicrophoneIcon /> : <MicrophoneSlashIcon />}
        </RoundButton>
        <RoundButton on={!!camera} label={camera ? 'Turn camera off' : 'Turn camera on'} onClick={() => void media.setCamera(!camera)}>
          {camera ? <VideoCameraIcon /> : <VideoCameraSlashIcon />}
        </RoundButton>
      </div>
    </div>
  );
}

export function RoundButton({ on = true, active = false, end = false, label, onClick, children, ref }: { on?: boolean; active?: boolean; end?: boolean; label: string; onClick: () => void; children: ReactNode; ref?: Ref<HTMLButtonElement> }) {
  const look = end ? 'end' : active ? 'active' : on ? '' : 'off';
  return (
    <button type="button" ref={ref} className={`round ${look}`} aria-label={label} title={label} onClick={onClick}>
      {children}
    </button>
  );
}

const faceColors = ['#5b7fd6', '#c9695c', '#4f9a78', '#a06bc2', '#c28a3e', '#4b95ad'];

export function Face({ name }: { name: string }) {
  const words = name.trim().split(/\s+/);
  const first = (w: string | undefined) => (w ? ([...w][0] ?? '') : '');
  const letters = (first(words[0]) + (words.length > 1 ? first(words.at(-1)) : '')).toUpperCase();
  const pick = [...name].reduce((n, c) => (n * 31 + c.codePointAt(0)!) >>> 0, 7) % faceColors.length;
  return (
    <span className="face" style={{ background: faceColors[pick] }} aria-hidden>
      {letters}
    </span>
  );
}

// -------------------------------------------------- microphone and camera

interface Media {
  micOn: boolean;
  camera: LocalVideoTrack | null;
  problem?: string;
  setMic: (on: boolean) => Promise<void>;
  setCamera: (on: boolean) => Promise<void>;
  /** Asks the browser for the microphone, if it is wanted. */
  ready: () => Promise<void>;
  /** Hands the tracks over to the call. */
  take: () => LocalTrack[];
  stop: () => void;
}

/** The microphone and camera before the call. After joining, the call has them. */
function useMedia(): Media {
  const [micOn, setMicOn] = useState(true);
  const [camera, setCameraTrack] = useState<LocalVideoTrack | null>(null);
  const [problem, setProblem] = useState<string>();
  const mic = useRef<LocalTrack | null>(null);
  const cam = useRef<LocalVideoTrack | null>(null);

  const openMic = async () => {
    if (mic.current) return true;
    try {
      mic.current = await createLocalAudioTrack({ echoCancellation: true, noiseSuppression: true, autoGainControl: true });
      setProblem(undefined);
      return true;
    } catch {
      setMicOn(false);
      setProblem('Your browser did not give the microphone. You can join and listen, or allow it and turn it on.');
      return false;
    }
  };
  const drop = () => {
    mic.current?.stop();
    cam.current?.stop();
    mic.current = null;
    cam.current = null;
    setCameraTrack(null);
  };

  return {
    micOn,
    camera,
    problem,
    async setMic(on) {
      if (on && !(await openMic())) return;
      if (!on) {
        mic.current?.stop();
        mic.current = null;
      }
      setMicOn(on);
    },
    async setCamera(on) {
      if (!on) {
        cam.current?.stop();
        cam.current = null;
        setCameraTrack(null);
        return;
      }
      try {
        cam.current = await createLocalVideoTrack({ facingMode: 'user' });
        setCameraTrack(cam.current);
        setProblem(undefined);
      } catch {
        setProblem('Your browser did not give the camera. Allow it for this page and try again.');
      }
    },
    async ready() {
      if (micOn) await openMic();
    },
    take() {
      const tracks = [mic.current, cam.current].filter((t): t is LocalTrack => t !== null);
      mic.current = null;
      cam.current = null;
      setCameraTrack(null);
      return tracks;
    },
    stop: drop,
  };
}
