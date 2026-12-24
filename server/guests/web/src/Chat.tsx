import { PaperPlaneRightIcon, XIcon } from '@phosphor-icons/react';
import { type KeyboardEvent, memo, useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore } from 'react';
import type { Extras, GuestCall } from './call';
import { nameOf } from './CallScreen';
import { type Line, marked, partsOf } from './notes';

const clock = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
const TOGETHER = 5 * 60_000;

/** The meeting's chat. It lives only in the call, and is gone when it ends. */
export function Chat({ call, extras, onClose }: { call: GuestCall; extras: Extras; onClose: () => void }) {
  const lines = useSyncExternalStore(call.notes.subscribe, () => call.notes.snapshot().lines);
  const list = useRef<HTMLDivElement>(null);
  const atEnd = useRef(true);
  const toEnd = () => list.current?.scrollTo(0, list.current.scrollHeight);
  // Follows the newest line, but not while somebody reads further up.
  useLayoutEffect(() => {
    if (atEnd.current || lines.at(-1)?.mine) toEnd();
  }, [lines]);
  // The list gets lower when a notice comes, or a phone's keyboard.
  useEffect(() => {
    const size = new ResizeObserver(() => atEnd.current && toEnd());
    size.observe(list.current!);
    return () => size.disconnect();
  }, []);

  return (
    <aside className="chat" aria-label="Chat" onKeyDown={(e) => e.key === 'Escape' && !e.nativeEvent.isComposing && onClose()}>
      <div className="chat-top">
        <h2>Chat</h2>
        <button type="button" aria-label="Close the chat" title="Close the chat" onClick={onClose}>
          <XIcon weight="bold" size={13} />
        </button>
      </div>
      <div
        className="lines"
        role="log"
        tabIndex={0}
        aria-label="Messages"
        ref={list}
        onScroll={({ currentTarget: el }) => {
          atEnd.current = el.scrollHeight - el.scrollTop - el.clientHeight < 40;
        }}
      >
        {lines.length === 0 && <p className="empty">Nothing here yet. Everyone in the meeting can read what you write.</p>}
        {lines.map((line, i) => {
          const before = lines[i - 1];
          const follows = before?.from === line.from && line.at - before.at < TOGETHER;
          return <ChatLine key={`${line.from}/${line.id}`} line={line} name={follows ? undefined : line.mine ? 'You' : marked(line.from, nameOf(line.from, extras))} />;
        })}
      </div>
      <Writer call={call} />
    </aside>
  );
}

const ChatLine = memo(function ChatLine({ line, name }: { line: Line; name?: string }) {
  return (
    <div className={`line${line.mine ? ' mine' : ''}${name ? ' first' : ''}`}>
      {name && (
        <p className="who">
          <b>{name}</b> <time dateTime={new Date(line.at).toISOString()}>{clock.format(line.at)}</time>
        </p>
      )}
      {/* Always plain text: React never reads it as HTML. */}
      <p className="said" dir="auto">
        {partsOf(line.text).map((part, i) =>
          part.href ? (
            <a key={i} href={part.href} target="_blank" rel="noopener noreferrer nofollow">
              {part.text}
            </a>
          ) : (
            part.text
          ),
        )}
      </p>
    </div>
  );
});

function Writer({ call }: { call: GuestCall }) {
  const [text, setText] = useState('');
  const [sending, setSending] = useState(false);
  const [failed, setFailed] = useState(false);
  const box = useRef<HTMLTextAreaElement>(null);

  useEffect(() => {
    // On a phone the keyboard would cover what the others wrote.
    if (matchMedia('(pointer: fine)').matches) box.current?.focus();
  }, []);
  // As high as what is written, up to the limit in the stylesheet.
  useLayoutEffect(() => {
    const el = box.current;
    if (!el) return;
    el.style.height = 'auto';
    el.style.height = `${el.scrollHeight}px`;
  }, [text]);

  const send = async () => {
    const said = text.trim();
    if (!said || sending) return;
    setSending(true);
    setFailed(false);
    try {
      await call.write(said);
      // Whatever was typed in the meantime stays.
      setText((now) => (now === text ? '' : now));
    } catch {
      setFailed(true);
    } finally {
      setSending(false);
    }
  };
  const key = (e: KeyboardEvent) => {
    if (e.key !== 'Enter' || e.shiftKey || e.nativeEvent.isComposing) return;
    e.preventDefault();
    void send();
  };

  return (
    <form
      className="writer"
      onSubmit={(e) => {
        e.preventDefault();
        void send();
      }}
    >
      {failed && (
        <p className="note" role="alert">
          Not sent. Check your connection and try again.
        </p>
      )}
      <textarea ref={box} rows={1} value={text} maxLength={4000} aria-label="Write to everyone" placeholder="Write to everyone" enterKeyHint="send" onChange={(e) => setText(e.target.value)} onKeyDown={key} />
      <button className="send" aria-label="Send" title="Send" disabled={!text.trim()}>
        <PaperPlaneRightIcon size={17} />
      </button>
    </form>
  );
}
