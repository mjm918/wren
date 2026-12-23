import { GridLayout, RoomAudioRenderer, RoomContext, StartAudio, type TrackReferenceOrPlaceholder, VideoTrack, isTrackReference, useConnectionState, useIsEncrypted, useIsSpeaking, useLocalParticipant, useMediaDeviceSelect, useParticipants, useTrackMutedIndicator, useTrackRefContext, useTracks } from '@livekit/components-react';
import { CheckIcon, GearSixIcon, HandPalmIcon, LockSimpleIcon, MicrophoneIcon, MicrophoneSlashIcon, MonitorArrowUpIcon, PhoneIcon, VideoCameraIcon, VideoCameraSlashIcon } from '@phosphor-icons/react';
import { ConnectionState, Track } from 'livekit-client';
import { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { Face, RoundButton } from './App';
import { type Extras, type GuestCall, isGuest } from './call';

export function CallScreen({ call, title, onLeave }: { call: GuestCall; title: string; onLeave: () => void }) {
  const extras = useSyncExternalStore(call.subscribe, call.snapshot);
  useEffect(() => {
    document.title = title;
  }, [title]);
  return (
    <RoomContext.Provider value={call.room}>
      <main className="ground call">
        <Header title={title} />
        <Stage extras={extras} />
        <Controls call={call} extras={extras} onLeave={onLeave} />
        <RoomAudioRenderer />
        <StartAudio label="Turn on the sound" className="start-audio" />
      </main>
    </RoomContext.Provider>
  );
}

function Header({ title }: { title: string }) {
  const people = useParticipants().length;
  const state = useConnectionState();
  const { localParticipant } = useLocalParticipant();
  const encrypted = useIsEncrypted(localParticipant);
  const away = state === ConnectionState.Reconnecting || state === ConnectionState.SignalReconnecting;
  return (
    <header>
      <h1>{title}</h1>
      <p role="status">
        {encrypted && <LockSimpleIcon size={11} />}
        {away ? 'Reconnecting…' : `${people === 1 ? 'Only you' : `${people} people`}${encrypted ? ', encrypted' : ''}`}
      </p>
    </header>
  );
}

function Stage({ extras }: { extras: Extras }) {
  const all = useTracks([{ source: Track.Source.Camera, withPlaceholder: true }, { source: Track.Source.ScreenShare, withPlaceholder: false }], { onlySubscribed: false });
  const screens = all.filter((t) => t.source === Track.Source.ScreenShare);
  const shared = screens.find((t) => !t.participant.isLocal);
  const me = all.find((t) => t.participant.isLocal && t.source === Track.Source.Camera);
  const others = all.filter((t) => !t.participant.isLocal && t.source === Track.Source.Camera);
  const alone = others.length === 0;

  return (
    <div className="stage">
      {shared ? (
        <div className="with-screen">
          <Tile track={shared} extras={extras} />
          {others.length > 0 && (
            <div className="strip">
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
      {me && !(alone && !shared) && (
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

function Tile({ track, extras, small = false, note }: { track: TrackReferenceOrPlaceholder; extras: Extras; small?: boolean; note?: string }) {
  const p = track.participant;
  const speaking = useIsSpeaking(p);
  const camera = useTrackMutedIndicator(track);
  const mic = useTrackMutedIndicator({ participant: p, source: Track.Source.Microphone });
  const screen = track.source === Track.Source.ScreenShare;
  const name = isGuest(p.identity) ? p.name || 'Guest' : (extras.names.get(p.identity) ?? 'Someone');
  const label = p.isLocal ? 'You' : screen ? `${name}'s screen` : isGuest(p.identity) ? `${name} (guest)` : name;
  const picture = isTrackReference(track) && !camera.isMuted;
  return (
    <figure className={`tile${speaking && !screen && !small ? ' speaking' : ''}${small ? ' small' : ''}`}>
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
    </figure>
  );
}

function Controls({ call, extras, onLeave }: { call: GuestCall; extras: Extras; onLeave: () => void }) {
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
          <RoundButton active={sharing} label={sharing ? 'Stop sharing your screen' : 'Share your screen'} onClick={() => run(me.setScreenShareEnabled(!sharing, { audio: true }), shareFailed)}>
            <MonitorArrowUpIcon />
          </RoundButton>
        )}
        <RoundButton active={hand} label={hand ? 'Lower your hand' : 'Raise your hand'} onClick={() => run(call.setHand(!hand), 'Could not raise your hand.')}>
          <HandPalmIcon />
        </RoundButton>
        <Devices />
        <i />
        <RoundButton end label="Leave the meeting" onClick={onLeave}>
          <PhoneIcon className="hang-up" />
        </RoundButton>
      </div>
    </footer>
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
