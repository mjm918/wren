import { GridLayout, RoomAudioRenderer, RoomContext, StartAudio, type TrackReference, type TrackReferenceOrPlaceholder, VideoTrack, isTrackReference, useConnectionState, useIsEncrypted, useIsSpeaking, useLocalParticipant, useMediaDeviceSelect, useParticipants, useTrackMutedIndicator, useTrackRefContext, useTracks } from '@livekit/components-react';
import { ArrowsInSimpleIcon, ArrowsOutSimpleIcon, ChatCircleTextIcon, CheckIcon, FileTextIcon, GearSixIcon, HandPalmIcon, LockSimpleIcon, MicrophoneIcon, MicrophoneSlashIcon, MonitorArrowUpIcon, PhoneIcon, RecordIcon, SubtitlesIcon, TreeStructureIcon, VideoCameraIcon, VideoCameraSlashIcon } from '@phosphor-icons/react';
import { ConnectionState, Track } from 'livekit-client';
import { type CSSProperties, type ReactNode, type Ref, useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore } from 'react';
import { Face, RoundButton } from './App';
import { Chat } from './Chat';
import { type Extras, type GuestCall } from './call';
import { type Notes, isGuest, marked } from './notes';
import { arrange, columnsFor, startOf } from './screens';

export function CallScreen({ call, title, onLeave }: { call: GuestCall; title: string; onLeave: () => void }) {
  const extras = useSyncExternalStore(call.subscribe, call.snapshot);
  const captioning = useNote(call, (n) => n.captioning);
  const [captions, setCaptions] = useState(true);
  const [chat, setChat] = useState(false);
  const [leaving, setLeaving] = useState(false);
  const chatButton = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    document.title = title;
  }, [title]);
  useEffect(() => call.notes.read(chat), [call, chat]);
  const closeChat = () => {
    setChat(false);
    chatButton.current?.focus();
  };
  return (
    <RoomContext.Provider value={call.room}>
      <main className="ground call">
        <Header title={title}>
          <Notices call={call} captions={captions} onCaptions={setCaptions} />
        </Header>
        <div className="middle">
          <Stage extras={extras} />
          {chat && <Chat call={call} extras={extras} onClose={closeChat} />}
        </div>
        {captioning && captions && <Captions call={call} extras={extras} />}
        <Controls call={call} extras={extras} onLeave={() => setLeaving(true)}>
          <ChatButton call={call} open={chat} onClick={() => setChat(!chat)} ref={chatButton} />
        </Controls>
        <RoomAudioRenderer />
        <StartAudio label="Turn on the sound" className="start-audio" />
        {leaving && <LeaveSheet onStay={() => setLeaving(false)} onLeave={onLeave} />}
      </main>
    </RoomContext.Provider>
  );
}

/** One part of the call's notes. The screen is drawn again only when it changes. */
function useNote<T>(call: GuestCall, part: (notes: Notes) => T): T {
  return useSyncExternalStore(call.notes.subscribe, () => part(call.notes.snapshot()));
}

/** The name of a device in the call, as far as it is known. */
export const nameOf = (id: string, extras: Extras) => extras.names.get(id) ?? (isGuest(id) ? 'Guest' : 'Someone');

function Header({ title, children }: { title: string; children: ReactNode }) {
  const people = useParticipants().length;
  const state = useConnectionState();
  const { localParticipant } = useLocalParticipant();
  const encrypted = useIsEncrypted(localParticipant);
  const away = state === ConnectionState.Reconnecting || state === ConnectionState.SignalReconnecting;
  return (
    <header>
      <div>
        <h1>{title}</h1>
        <p role="status">
          {encrypted && <LockSimpleIcon size={11} />}
          {away ? 'Reconnecting…' : `${people === 1 ? 'Only you' : `${people} people`}${encrypted ? ', encrypted' : ''}`}
        </p>
      </div>
      {children}
    </header>
  );
}

/** What everyone in the call should know, said once and calmly. */
function Notices({ call, captions, onCaptions }: { call: GuestCall; captions: boolean; onCaptions: (on: boolean) => void }) {
  const recording = useNote(call, (n) => n.recording);
  const captioning = useNote(call, (n) => n.captioning);
  const together = useNote(call, (n) => n.together);
  return (
    <ul className="notices" role="status">
      {recording && (
        <li>
          <RecordIcon size={15} className="recording" />
          <span>This meeting is being recorded.</span>
        </li>
      )}
      {captioning && (
        <li>
          <SubtitlesIcon size={15} />
          <span>{captions ? 'Captions are on. Speech goes to ElevenLabs to become text.' : 'Captions are hidden here. Speech still goes to ElevenLabs.'}</span>
          <button type="button" onClick={() => onCaptions(!captions)}>
            {captions ? 'Hide captions' : 'Show captions'}
          </button>
        </li>
      )}
      {together && (
        <li>
          {together === 'doc' ? <FileTextIcon size={15} /> : <TreeStructureIcon size={15} />}
          <span>The team has a {together === 'doc' ? 'doc' : 'mind map'} open. Guests can't open it.</span>
        </li>
      )}
    </ul>
  );
}

function Captions({ call, extras }: { call: GuestCall; extras: Extras }) {
  const said = useNote(call, (n) => n.captions);
  const { localParticipant: me } = useLocalParticipant();
  const people = useParticipants();
  const name = (id: string) => (id === me.identity ? 'You' : marked(id, (isGuest(id) && people.find((p) => p.identity === id)?.name) || nameOf(id, extras)));
  return (
    <section className="captions" aria-label="Captions">
      {said.map((c) => (
        <p key={c.id} dir="auto">
          <b>{name(c.who)}</b> {c.text}
        </p>
      ))}
    </section>
  );
}

type Shown = TrackReference;

const idOf = (screen: Shown) => screen.publication.trackSid;

/** A second click this soon after a first belongs to the same double-click. */
const DOUBLE_CLICK = 300;

/**
 * Several screens can be shown at once. They share the large place at the
 * same size, until somebody makes one large; Escape puts it back.
 */
function useScreens(screens: Shown[]) {
  const [picked, setPicked] = useState<string>();
  const last = useRef(0);
  const ids = screens.map(idOf);
  const { large, small, enlarged } = arrange(ids, picked);
  const gone = picked !== undefined && !ids.includes(picked);
  useEffect(() => {
    // What was made large ended: it must not come back by itself.
    if (gone) setPicked(undefined);
  }, [gone]);
  /** Makes one large. Nothing: all back to their normal size. */
  const pick = (id?: string) => {
    // The second click of a double-click must not undo the first.
    if (performance.now() - last.current < DOUBLE_CLICK) return;
    last.current = performance.now();
    setPicked(id);
  };
  useEffect(() => {
    if (!enlarged) return;
    const back = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || e.defaultPrevented || e.isComposing) return;
      // Escape first closes what is open on top: the chat, a menu, a question.
      if ((e.target as Element | null)?.closest?.('.chat, dialog') || document.querySelector('dialog[open], .devices .menu')) return;
      setPicked(undefined);
    };
    document.addEventListener('keydown', back);
    return () => document.removeEventListener('keydown', back);
  }, [enlarged]);
  // A screen that was here before only changes its place: it does not arrive again.
  const before = useRef<readonly string[]>([]);
  const known = before.current;
  useEffect(() => {
    before.current = ids;
  });
  const of = (ids: string[]) => ids.map((id) => screens.find((t) => idOf(t) === id)).filter((t) => t !== undefined);
  return { large: of(large), small: of(small), enlarged, pick, moved: (screen: Shown) => known.includes(idOf(screen)) };
}

/** How large an element is on the page, also after it changes. Give `place` to the element as its ref. */
function useSize() {
  const [el, place] = useState<HTMLElement | null>(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  useLayoutEffect(() => {
    if (!el) return;
    const see = () => setSize((was) => (was.width === el.clientWidth && was.height === el.clientHeight ? was : { width: el.clientWidth, height: el.clientHeight }));
    see();
    const watch = new ResizeObserver(see);
    watch.observe(el);
    return () => watch.disconnect();
  }, [el]);
  return [place, size] as const;
}

/** The space between two tiles (see .shared in style.css). */
const GAP = 10;

function Stage({ extras }: { extras: Extras }) {
  const all = useTracks([{ source: Track.Source.Camera, withPlaceholder: true }, { source: Track.Source.ScreenShare, withPlaceholder: false }], { onlySubscribed: false });
  // My own screen is not drawn here: it would show this page inside itself.
  const screens = all.filter((t): t is Shown => isTrackReference(t) && t.source === Track.Source.ScreenShare && !t.participant.isLocal);
  const { large, small, enlarged, pick, moved } = useScreens(screens);
  const [place, size] = useSize();
  const me = all.find((t) => t.participant.isLocal && t.source === Track.Source.Camera);
  const others = all.filter((t) => !t.participant.isLocal && t.source === Track.Source.Camera);
  const alone = others.length === 0;
  const showing = large.length > 0;
  /** 1, 2, 3... when somebody shows more than one, else 0. */
  const number = (screen: Shown) => {
    const theirs = screens.filter((t) => t.participant.identity === screen.participant.identity);
    return theirs.length > 1 ? theirs.indexOf(screen) + 1 : 0;
  };
  const cols = columnsFor(size.width, size.height, large.length, GAP);
  /** The button on a screen in the large place. A screen that is shown alone has none. */
  const resize = (screen: Shown) => (enlarged ? { enlarged: true, onClick: () => pick() } : large.length > 1 ? { enlarged: false, onClick: () => pick(idOf(screen)) } : undefined);

  return (
    <div className="stage">
      {showing ? (
        <div className="with-screen">
          <div className="shared" ref={place} style={{ '--tracks': cols * 2 } as CSSProperties}>
            {large.map((t, i) => (
              <Tile key={idOf(t)} track={t} number={number(t)} extras={extras} moved={moved(t)} resize={resize(t)} start={startOf(i, large.length, cols)} />
            ))}
          </div>
          {small.length + others.length > 0 && (
            <div className="strip">
              {small.map((t) => (
                <Tile key={idOf(t)} track={t} number={number(t)} extras={extras} moved={moved(t)} onPick={() => pick(idOf(t))} />
              ))}
              {others.slice(0, 6).map((t) => (
                <Tile key={t.participant.identity} track={t} extras={extras} />
              ))}
            </div>
          )}
        </div>
      ) : alone ? (
        me && <Tile track={me} extras={extras} note="No one else is here yet." />
      ) : (
        <GridLayout tracks={others}>
          <GridTile extras={extras} />
        </GridLayout>
      )}
      {me && !(alone && !showing) && (
        <div className="self">
          <Tile track={me} extras={extras} small />
        </div>
      )}
    </div>
  );
}

function GridTile({ extras }: { extras: Extras }) {
  return <Tile track={useTrackRefContext()} extras={extras} />;
}

/** What the button on a shown screen does: makes it large, or puts all back. */
type Resize = { enlarged: boolean; onClick: () => void };

function Tile({ track, extras, small = false, note, number = 0, onPick, resize, start, moved = false }: { track: TrackReferenceOrPlaceholder; extras: Extras; small?: boolean; note?: string; number?: number; onPick?: () => void; resize?: Resize; start?: number; moved?: boolean }) {
  const p = track.participant;
  const speaking = useIsSpeaking(p);
  const camera = useTrackMutedIndicator(track);
  const mic = useTrackMutedIndicator({ participant: p, source: Track.Source.Microphone });
  const screen = track.source === Track.Source.ScreenShare;
  const guest = isGuest(p.identity);
  const name = (guest && p.name) || nameOf(p.identity, extras);
  // "Mei's screen 2", "Tom's window (guest)", as in the app.
  const what = `${name.split(' ')[0]}'s ${track.publication?.trackName === 'window' ? 'window' : 'screen'}${number ? ` ${number}` : ''}`;
  const label = p.isLocal ? 'You' : `${screen ? what : name}${guest ? ' (guest)' : ''}`;
  const picture = isTrackReference(track) && !camera.isMuted;
  // Said once, when the tile is put on the page: it comes in softly only when it is new.
  const [still] = useState(moved);
  return (
    <figure className={`tile${speaking && !screen && !small ? ' speaking' : ''}${small ? ' small' : ''}${still ? ' moved' : ''}`} style={start ? { gridColumnStart: start } : undefined} onDoubleClick={resize?.onClick}>
      {picture ? <VideoTrack trackRef={track} className={screen ? 'fit' : p.isLocal ? 'mirror' : ''} /> : <Face name={name} />}
      {note && <p>{note}</p>}
      <figcaption>
        {screen ? <MonitorArrowUpIcon size={13} /> : mic.isMuted ? <MicrophoneSlashIcon size={13} className="muted" /> : <MicrophoneIcon size={13} />}
        <span>{label}</span>
      </figcaption>
      {!screen && extras.hands.has(p.identity) && (
        <span className="hand" role="img" aria-label="Hand is up">
          <HandPalmIcon size={14} />
        </span>
      )}
      {onPick && <button type="button" className="pick" aria-label={`Enlarge ${what}`} title="Enlarge" onClick={onPick} />}
      {resize && (
        <button type="button" className="resize" aria-label={resize.enlarged ? 'Back to normal size' : `Enlarge ${what}`} title={resize.enlarged ? 'Back to normal size' : 'Enlarge'} onClick={resize.onClick}>
          {resize.enlarged ? <ArrowsInSimpleIcon weight="bold" size={15} /> : <ArrowsOutSimpleIcon weight="bold" size={15} />}
        </button>
      )}
    </figure>
  );
}

function Controls({ call, extras, onLeave, children }: { call: GuestCall; extras: Extras; onLeave: () => void; children: ReactNode }) {
  const { localParticipant: me, isMicrophoneEnabled: mic, isCameraEnabled: cam, isScreenShareEnabled: sharing } = useLocalParticipant();
  const [problem, setProblem] = useState<string>();
  const hand = extras.hands.has(me.identity);
  const canShare = 'getDisplayMedia' in navigator.mediaDevices;

  const run = (doing: Promise<unknown>, ifItFails: string) => {
    setProblem(undefined);
    doing.catch((e: unknown) => {
      // Closing the browser's own "what to share" window is not a problem.
      if (!(e instanceof DOMException && e.name === 'NotAllowedError' && ifItFails === shareFailed)) setProblem(ifItFails);
    });
  };
  const shareFailed = 'Could not share your screen.';

  return (
    <footer>
      {problem && (
        <p className="note" role="alert">
          {problem}
        </p>
      )}
      <div className="controls">
        <RoundButton on={mic} label={mic ? 'Mute' : 'Unmute'} onClick={() => run(me.setMicrophoneEnabled(!mic), 'Your browser did not give the microphone. Allow it for this page and try again.')}>
          {mic ? <MicrophoneIcon /> : <MicrophoneSlashIcon />}
        </RoundButton>
        <RoundButton on={cam} label={cam ? 'Turn camera off' : 'Turn camera on'} onClick={() => run(me.setCameraEnabled(!cam), 'Your browser did not give the camera. Allow it for this page and try again.')}>
          {cam ? <VideoCameraIcon /> : <VideoCameraSlashIcon />}
        </RoundButton>
        {canShare && (
          <RoundButton active={sharing} label={sharing ? 'Stop sharing your screen' : 'Share your screen'} onClick={() => run(me.setScreenShareEnabled(!sharing, { audio: true }, { name: 'screen' }), shareFailed)}>
            <MonitorArrowUpIcon />
          </RoundButton>
        )}
        <RoundButton active={hand} label={hand ? 'Lower your hand' : 'Raise your hand'} onClick={() => run(call.setHand(!hand), 'Could not raise your hand.')}>
          <HandPalmIcon />
        </RoundButton>
        {children}
        <Devices />
        <i />
        <RoundButton end label="Leave the meeting" onClick={onLeave}>
          <PhoneIcon className="hang-up" />
        </RoundButton>
      </div>
    </footer>
  );
}

function ChatButton({ call, open, onClick, ref }: { call: GuestCall; open: boolean; onClick: () => void; ref: Ref<HTMLButtonElement> }) {
  const unread = useNote(call, (n) => n.unread);
  const label = open ? 'Close the chat' : unread ? `Open the chat, ${unread} new` : 'Open the chat';
  return (
    <RoundButton active={open} label={label} onClick={onClick} ref={ref}>
      <ChatCircleTextIcon />
      {unread > 0 && <span className="count">{unread > 99 ? '99+' : unread}</span>}
    </RoundButton>
  );
}

/** Asks before leaving. Escape, or a click beside it, means stay. */
function LeaveSheet({ onStay, onLeave }: { onStay: () => void; onLeave: () => void }) {
  const sheet = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const open = sheet.current;
    open?.showModal();
    return () => open?.close();
  }, []);
  return (
    <dialog ref={sheet} className="leave" aria-labelledby="leave" onCancel={(e) => (e.preventDefault(), onStay())} onClick={(e) => e.target === e.currentTarget && onStay()}>
      <div>
        <h2 id="leave">Leave the meeting?</h2>
        <p>The others stay in the call. To come back, someone has to let you in again.</p>
        <div className="answers">
          <button type="button" onClick={onStay} autoFocus>
            Stay
          </button>
          <button type="button" className="end" onClick={onLeave}>
            Leave
          </button>
        </div>
      </div>
    </dialog>
  );
}

function Devices() {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const away = (e: Event) => {
      if (e instanceof KeyboardEvent ? e.key === 'Escape' : !box.current?.contains(e.target as Node)) setOpen(false);
    };
    document.addEventListener('pointerdown', away);
    document.addEventListener('keydown', away);
    return () => {
      document.removeEventListener('pointerdown', away);
      document.removeEventListener('keydown', away);
    };
  }, [open]);
  return (
    <div className="devices" ref={box}>
      <RoundButton label="Microphone, camera and speaker" onClick={() => setOpen(!open)}>
        <GearSixIcon />
      </RoundButton>
      {open && (
        <div className="menu" role="menu">
          <DeviceList kind="audioinput" title="Microphone" />
          <DeviceList kind="videoinput" title="Camera" />
          <DeviceList kind="audiooutput" title="Speaker" />
        </div>
      )}
    </div>
  );
}

function DeviceList({ kind, title }: { kind: MediaDeviceKind; title: string }) {
  const { devices, activeDeviceId, setActiveMediaDevice } = useMediaDeviceSelect({ kind });
  const named = devices.filter((d) => d.label);
  if (named.length === 0) return null;
  return (
    <>
      <h2>{title}</h2>
      {named.map((d) => (
        <button key={d.deviceId} type="button" role="menuitemradio" aria-checked={d.deviceId === activeDeviceId} onClick={() => void setActiveMediaDevice(d.deviceId).catch(() => {})}>
          <span>{d.label}</span>
          {d.deviceId === activeDeviceId && <CheckIcon weight="bold" size={14} />}
        </button>
      ))}
    </>
  );
}
