//! Keeps the chats in the index: new messages as they come, and the whole
//! history, read backwards a page at a time.
//!
//! One task does all of it, one server request at a time, with a short
//! rest after each. For every chat it keeps a mark in the index (see
//! [`RoomMark`]), so after a restart it goes on where it was.
//!
//! There are four kinds of work, in this order:
//!
//! 1. **New messages** come with the sync and go in at once.
//! 2. **Catching up**: when the sync skipped messages (it only brings the
//!    newest of a chat that is not open), and once at every start, the
//!    chat is read from now back to the newest message we already have.
//! 3. **Keys that came late**: for every page with messages that could
//!    not be read, the mark keeps where the page is and which keys are
//!    missing ([`Hole`]). When such a key arrives, exactly that page is
//!    read again: one request for a page, however long the chat is. (The
//!    newest messages came with the sync and have no such place. For them
//!    the chat is read from now back to the message the key is for.)
//!    When the key backup can be used, the first page with such messages
//!    asks it for all keys of the chat, so the pages after it can be read
//!    at the first try. Which keys came is kept in the mark until their
//!    pages are read, so closing the app in between loses nothing.
//! 4. **History**: every chat is read back to its first message, one page
//!    of each chat in turn, the busiest chats first.
//!
//! Only real chats are read: rooms that hold app data (tasks, calendars,
//! docs, meetings) have a room type inside the Wren namespace and are
//! left alone.
//!
//! A chat the person is no longer in leaves the index: when the sync says
//! so, at the next look at the rooms (every half minute, and right after
//! updates were missed), and when the server refuses to give its messages
//! and confirms that the person is not in the room.

use std::{
    collections::{BTreeMap, BTreeSet, HashMap, HashSet, VecDeque},
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use futures::{stream::BoxStream, Stream, StreamExt};
use matrix_sdk::{
    deserialized_responses::TimelineEvent,
    room::MessagesOptions,
    ruma::{
        api::client::filter::RoomEventFilter, events::AnyStateEvent, serde::Raw, OwnedRoomId,
        RoomId, UInt, UserId,
    },
    sync::RoomUpdates,
    Client, Room, RoomState as Membership,
};
use serde::{Deserialize, Serialize};
use tokio::{
    sync::{broadcast::error::RecvError, mpsc},
    time::{Instant, MissedTickBehavior},
};
use wren_index::{Index, PieceKind};

use super::{blocking, feed, Search};
use crate::{
    app_events::{decrypt_again, fetch_room_keys},
    convert::millis,
    core::Session,
    error::{Result, WrenError},
    types::RecoveryState,
    NS,
};

/// How many events one request for history asks for, if the setup does
/// not say.
const PAGE: u32 = 100;
/// The first look into a chat we already know: is there anything new?
const PROBE: u32 = 20;
/// The rest after each request, so the server and this device stay free
/// for what the person is doing.
const REST: Duration = Duration::from_millis(120);
/// The rooms are looked at this often: is there a new chat, is the person
/// still in the ones we follow? Also the longest sleep with nothing to do.
const IDLE: Duration = Duration::from_secs(30);
/// After a request failed, the chat waits this long, then twice as long,
/// and so on up to [`MAX_WAIT`].
const FIRST_WAIT: Duration = Duration::from_secs(2);
const MAX_WAIT: Duration = Duration::from_secs(300);
/// A chat is read to its end when this many pages in a row came empty.
const MAX_EMPTY_PAGES: u32 = 5;
/// For each chat, this many missing keys are remembered by name, if the
/// setup does not say. Messages of more keys than that are still counted,
/// and still read again when keys come: see [`Hole::more`].
pub(crate) const MAX_NAMED_KEYS: usize = 2_000;
/// The newest messages get this many names on top of that. A new message
/// often comes a moment before its key. Without a name it would have to
/// wait until the pages with nameless keys may be read again.
const SPARE_NAMES: usize = 500;
/// A key is remembered by the first letters of its id (the id of the
/// Megolm session). Enough to tell the keys of one chat apart, and short,
/// so a chat with very many of them still has a small mark.
const KEY_CHARS: usize = 10;
/// After a key came, reading again waits this long for more keys. Keys
/// come in bursts, and one pass should take all of them.
const KEY_SETTLE: Duration = Duration::from_millis(1500);
/// But never longer than this after the first key, however many follow.
const KEY_SETTLE_MAX: Duration = Duration::from_secs(10);
/// Pages with messages whose key has no name are read again for a key we
/// cannot place at most this often. Most such keys are for new messages, so
/// when reading them again brought nothing, the next time is twice as far
/// away, and so on up to [`UNNAMED_MAX`].
const UNNAMED_EVERY: Duration = Duration::from_secs(3600);
const UNNAMED_MAX: Duration = Duration::from_secs(24 * 3600);
/// A page the server refuses to give again this often has lost its place:
/// its messages are then read by going back from now.
const MAX_REFUSED: u32 = 2;
/// Leaving a chat with this many messages makes the index file small.
const COMPACT_AFTER: usize = 5_000;

/// This many batches of keys wait for the reader. A batch is what one
/// answer of the server brought. When even more come before the reader
/// looks, it is told that it missed some.
const KEY_QUEUE: usize = 10_000;

/// The keys of one batch: the room and the id of each. `None` says that
/// some came and we did not see which.
type KeyBatch = Option<Vec<(OwnedRoomId, String)>>;

/// Room keys as they come to this device, in batches.
pub(crate) type KeyStream = BoxStream<'static, KeyBatch>;

/// Starts to listen for room keys. Every key that comes after this call
/// is in the stream.
///
/// The session makes one when it starts, before the first sync, and the
/// reader takes it over: keys that the server kept while the app was
/// closed come with the first sync, a moment before search is started.
pub(crate) async fn key_stream(client: &Client) -> KeyStream {
    match client.encryption().room_keys_received_stream().await {
        Some(stream) => held(
            stream.map(|batch| {
                batch.ok().map(|keys| {
                    keys.into_iter()
                        .map(|key| (key.room_id, key.session_id))
                        .collect()
                })
            }),
            KEY_QUEUE,
        ),
        None => futures::stream::pending().boxed(),
    }
}

/// Takes batches of keys as fast as they come and holds up to `room` of
/// them for whoever reads the stream this gives back.
///
/// The library itself holds only ten batches. The reader looks at them
/// between two pages, and one page can take a while (when it asks the key
/// backup, hundreds of batches come before it is done). It would miss most
/// of them, and then it has to read every page again that waits for a key.
///
/// The task ends when the stream is dropped.
fn held(batches: impl Stream<Item = KeyBatch> + Send + 'static, room: usize) -> KeyStream {
    let (tx, rx) = mpsc::channel::<KeyBatch>(room);
    tokio::spawn(async move {
        let mut batches = std::pin::pin!(batches);
        // Keys came that did not fit: said as soon as there is room again.
        let mut missed = false;
        loop {
            let batch = tokio::select! {
                () = tx.closed() => return,
                permit = tx.reserve(), if missed => {
                    let Ok(permit) = permit else { return };
                    permit.send(None);
                    missed = false;
                    continue;
                }
                batch = batches.next() => batch,
            };
            let Some(batch) = batch else {
                // No more keys: hand over what is held, then end.
                if missed {
                    let _ = tx.send(None).await;
                }
                return;
            };
            if missed {
                // The reader will read for every key anyway.
                continue;
            }
            match tx.try_send(batch) {
                Ok(()) => {}
                Err(mpsc::error::TrySendError::Full(_)) => missed = true,
                Err(mpsc::error::TrySendError::Closed(_)) => return,
            }
        }
    });
    futures::stream::unfold(rx, |mut rx| async move {
        rx.recv().await.map(|batch| (batch, rx))
    })
    // The reader goes on asking after the end.
    .fuse()
    .boxed()
}

/// The name a missing key is remembered by.
fn key_name(session: &str) -> String {
    session.chars().take(KEY_CHARS).collect()
}

/// Messages that could not be read for want of one key.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Lost {
    /// How many messages.
    n: u64,
    /// The time of the oldest one.
    from_ms: i64,
}

impl Lost {
    fn add(&mut self, time_ms: i64) {
        self.from_ms = if self.n == 0 {
            time_ms
        } else {
            self.from_ms.min(time_ms)
        };
        self.n += 1;
    }

    fn merge(&mut self, other: Lost) {
        if other.n == 0 {
            return;
        }
        self.from_ms = if self.n == 0 {
            other.from_ms
        } else {
            self.from_ms.min(other.from_ms)
        };
        self.n += other.n;
    }
}

fn is_none_lost(lost: &Lost) -> bool {
    lost.n == 0
}

/// One page of a chat with messages that could not be read: where the page
/// is, and which keys are missing. When one of the keys comes, exactly
/// this page is asked for again.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Hole {
    /// The paging token the page was asked with. `None` for the newest
    /// messages (they came with the sync, or on a look from "now", which
    /// is not a fixed place): those are read again from now back to the
    /// oldest of them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    at: Option<String>,
    /// How many events the page was asked for.
    #[serde(default)]
    limit: u32,
    /// The page counted only down to this event: it, and what is older,
    /// belongs to other pages.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    stop: Option<String>,
    /// By the name of the missing key (see [`key_name`]).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    lost: BTreeMap<String, Lost>,
    /// Messages whose key has no name here: the event did not say which
    /// key, or the chat has more missing keys than may have a name.
    /// They are read again when any key comes that we cannot place.
    #[serde(default, skip_serializing_if = "is_none_lost")]
    more: Lost,
}

impl Hole {
    fn unreadable(&self) -> u64 {
        self.lost.values().map(|l| l.n).sum::<u64>() + self.more.n
    }

    fn is_empty(&self) -> bool {
        self.lost.is_empty() && self.more.n == 0
    }

    /// The page was read again and `unreadable` is what it still cannot
    /// read: is that less than before for the messages without a name?
    fn nameless_gained(&self, unreadable: &[(String, i64)]) -> bool {
        let still = unreadable
            .iter()
            .filter(|(session, _)| !self.lost.contains_key(&key_name(session)))
            .count() as u64;
        still < self.more.n
    }

    /// The time of the oldest message in it.
    #[cfg(test)]
    fn oldest_ms(&self) -> Option<i64> {
        self.lost
            .values()
            .chain(Some(&self.more).filter(|more| more.n > 0))
            .map(|lost| lost.from_ms)
            .min()
    }

    /// Counts messages that could not be read. `room` is how many more
    /// keys may still get a name.
    fn add(&mut self, unreadable: &[(String, i64)], mut room: usize) {
        for (session, time_ms) in unreadable {
            let name = key_name(session);
            if name.is_empty() {
                self.more.add(*time_ms);
            } else if let Some(lost) = self.lost.get_mut(&name) {
                lost.add(*time_ms);
            } else if room > 0 {
                room -= 1;
                self.lost.entry(name).or_default().add(*time_ms);
            } else {
                self.more.add(*time_ms);
            }
        }
    }
}

fn is_false(value: &bool) -> bool {
    !*value
}

/// Keys that came for messages we could not read, as long as the pages
/// that wait for them are not all read again.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Came {
    /// The names of keys that pages wait for.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    keys: BTreeSet<String>,
    /// A key came that no page names, while some pages have messages
    /// whose key has no name.
    #[serde(default, skip_serializing_if = "is_false")]
    unknown: bool,
    /// Keys came that we did not see: any missing key may be here now.
    #[serde(default, skip_serializing_if = "is_false")]
    all: bool,
}

impl Came {
    fn is_none(&self) -> bool {
        self.keys.is_empty() && !self.unknown && !self.all
    }

    fn add(&mut self, other: &Came) {
        self.keys.extend(other.keys.iter().cloned());
        self.unknown |= other.unknown;
        self.all |= other.all;
    }
}

/// The last time the pages with nameless keys were read again, and how
/// often in a row that brought nothing.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Nameless {
    /// When, in milliseconds since 1970. 0: never.
    #[serde(default)]
    at_ms: i64,
    #[serde(default)]
    in_vain: u32,
}

impl Nameless {
    fn is_never(&self) -> bool {
        self.at_ms == 0
    }

    /// How long after the last time they may be read again.
    fn wait(&self) -> Duration {
        let factor = 1u32 << self.in_vain.saturating_sub(1).min(16);
        UNNAMED_EVERY.saturating_mul(factor).min(UNNAMED_MAX)
    }

    /// How much of that wait is left. A clock that was set back must not
    /// make it longer: a time in the future counts as over.
    fn left(&self, now_ms: i64) -> Duration {
        if self.is_never() || self.at_ms > now_ms {
            return Duration::ZERO;
        }
        let gone = Duration::from_millis(now_ms.abs_diff(self.at_ms));
        self.wait().saturating_sub(gone)
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or_default()
}

/// How far one chat is in the index. Kept in the index as JSON, under the
/// room id.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct RoomMark {
    /// The newest event that is in. Everything from `back` up to here was
    /// read.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    top: Option<String>,
    /// Where reading old messages goes on (the server's paging token).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    back: Option<String>,
    /// True when the chat was read to its first message.
    #[serde(default)]
    done: bool,
    /// The pages with messages that could not be read.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    holes: Vec<Hole>,
    /// Keys that came, until their pages are read again. They are kept
    /// here so that closing the app in between loses nothing: the next
    /// start reads those pages.
    #[serde(default, skip_serializing_if = "Came::is_none")]
    came: Came,
    /// When the pages with nameless keys were last read again. Kept here so
    /// that a new start of the app does not begin to count again.
    #[serde(default, skip_serializing_if = "Nameless::is_never")]
    nameless: Nameless,
    /// How a mark counted such messages before it kept their pages. Only
    /// read: [`RoomMark::parse`] turns it into one hole without a place.
    #[serde(default, skip_serializing)]
    lost: BTreeMap<String, Lost>,
    #[serde(default, skip_serializing)]
    more_lost: Lost,
}

impl RoomMark {
    /// Reads a mark. `max_named` is how many missing keys may have a name.
    fn parse(text: Option<String>, max_named: usize) -> RoomMark {
        let mut mark: RoomMark = text
            .and_then(|text| serde_json::from_str(&text).ok())
            .unwrap_or_default();
        let old = std::mem::take(&mut mark.lost);
        let old_more = std::mem::take(&mut mark.more_lost);
        if !old.is_empty() || old_more.n > 0 {
            let mut room = max_named.saturating_sub(mark.named());
            let hole = mark.hole_without_place();
            hole.more.merge(old_more);
            for (session, lost) in old {
                let name = key_name(&session);
                if let Some(known) = hole.lost.get_mut(&name) {
                    known.merge(lost);
                } else if room > 0 && !name.is_empty() {
                    room -= 1;
                    hole.lost.insert(name, lost);
                } else {
                    hole.more.merge(lost);
                }
            }
        }
        mark
    }

    fn unreadable(&self) -> u64 {
        self.holes.iter().map(Hole::unreadable).sum()
    }

    /// How many missing keys have a name.
    fn named(&self) -> usize {
        self.holes.iter().map(|hole| hole.lost.len()).sum()
    }

    fn names(&self, name: &str) -> bool {
        self.holes.iter().any(|hole| hole.lost.contains_key(name))
    }

    fn has_unnamed(&self) -> bool {
        self.holes.iter().any(|hole| hole.more.n > 0)
    }

    /// The hole of the newest messages, which have no fixed place.
    fn hole_without_place(&mut self) -> &mut Hole {
        let at = match self.holes.iter().position(|hole| hole.at.is_none()) {
            Some(at) => at,
            None => {
                self.holes.push(Hole::default());
                self.holes.len() - 1
            }
        };
        &mut self.holes[at]
    }

    /// The server no longer gives the page at this place (its paging
    /// token is not good any more). What the page could not read is not
    /// forgotten: it moves to the hole without a place, which is read by
    /// going back from now. Gives back the names of the keys that moved,
    /// and whether messages without a name moved too.
    fn lose_place(&mut self, at: &str) -> (Vec<String>, bool) {
        let Some(index) = self
            .holes
            .iter()
            .position(|hole| hole.at.as_deref() == Some(at))
        else {
            return (Vec::new(), false);
        };
        let lost = self.holes.remove(index);
        let names: Vec<String> = lost.lost.keys().cloned().collect();
        let unnamed = lost.more.n > 0;
        let hole = self.hole_without_place();
        hole.more.merge(lost.more);
        for (name, messages) in lost.lost {
            hole.lost.entry(name).or_default().merge(messages);
        }
        (names, unnamed)
    }

    /// Notes what one page could not read.
    ///
    /// A page with a place (`at`) is noted in place of what was noted for
    /// it before: call this again after the page was read again, also
    /// with nothing left. The newest messages have no place; for them it
    /// adds to what is there. `max_named` is how many missing keys of the
    /// chat may have a name.
    fn note(
        &mut self,
        at: Option<&str>,
        limit: u32,
        stop: Option<&str>,
        unreadable: &[(String, i64)],
        max_named: usize,
    ) {
        if let Some(at) = at {
            self.holes.retain(|hole| hole.at.as_deref() != Some(at));
        }
        if unreadable.is_empty() {
            return;
        }
        let room = max_named.saturating_sub(self.named());
        match at {
            Some(at) => {
                let mut hole = Hole {
                    at: Some(at.to_owned()),
                    limit,
                    stop: stop.map(str::to_owned),
                    ..Hole::default()
                };
                hole.add(unreadable, room);
                self.holes.push(hole);
            }
            None => self.hole_without_place().add(unreadable, room),
        }
    }
}

/// What the status shows about the chats.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct Counts {
    pub(crate) chats: u32,
    pub(crate) chats_done: u32,
    pub(crate) unreadable: u64,
}

/// Reading a chat from now back to the newest event we have.
#[derive(Debug, Default)]
struct CatchUp {
    /// Where the next page starts. `None`: at the newest event.
    from: Option<String>,
    /// The newest event of the first page: the next `top`.
    new_top: Option<String>,
    started: bool,
    /// The sync skipped messages again while this ran: go once more.
    again: bool,
}

/// Reading pages again because keys came.
#[derive(Debug, Default)]
struct Reread {
    /// The keys this is for.
    came: Came,
    /// The pages still to read, by their place.
    todo: VecDeque<String>,
    /// How often in a row the server refused the page that is next.
    refused: u32,
    /// True when messages whose key had no name could be read now.
    gained: bool,
    /// While this ran, a reason came to read the pages with nameless keys
    /// once more: no wait after this.
    unnamed_again: bool,
    /// The newest messages have no place: they are read from now back.
    walk: Option<Walk>,
}

/// Reading from now back to the oldest of the newest messages that could
/// not be read.
#[derive(Debug, Default)]
struct Walk {
    /// Where the next page starts. `None`: at the newest event.
    from: Option<String>,
    /// Read back to this time: the oldest message the walk is for.
    until_ms: i64,
    /// The keys the walk is for, each with the time of its oldest message
    /// in the hole. Only keys that came: a message whose key is still
    /// missing does not make the walk longer.
    names: BTreeMap<String, i64>,
    /// The messages without a name the walk is for, if it is for them.
    more_before: Lost,
    /// What still could not be read.
    still: Vec<(String, i64)>,
}

impl Walk {
    /// The walk for the hole of the newest messages, or `None` when no
    /// key came for it. `all`: every key may have come. `unnamed`: also
    /// read for the messages whose key has no name.
    fn plan(hole: &Hole, all: bool, keys: &BTreeSet<String>, unnamed: bool) -> Option<Walk> {
        let names: BTreeMap<String, i64> = hole
            .lost
            .iter()
            .filter(|(name, _)| all || keys.contains(*name))
            .map(|(name, lost)| (name.clone(), lost.from_ms))
            .collect();
        let more_before = if unnamed { hole.more } else { Lost::default() };
        let until_ms = names
            .values()
            .copied()
            .chain((more_before.n > 0).then_some(more_before.from_ms))
            .min()?;
        Some(Walk {
            until_ms,
            names,
            more_before,
            ..Walk::default()
        })
    }

    /// The walk is over: can fewer messages without a name not be read than
    /// before?
    fn nameless_gained(&self) -> bool {
        let still = self
            .still
            .iter()
            .filter(|(session, _)| !self.names.contains_key(&key_name(session)))
            .count() as u64;
        still < self.more_before.n
    }
}

#[derive(Default)]
struct Chat {
    mark: RoomMark,
    catch_up: Option<CatchUp>,
    /// Names of keys that came for messages we could not read.
    keys: BTreeSet<String>,
    /// A key came that no page names, while some pages have messages
    /// whose key has no name.
    unknown_key: bool,
    /// Keys came that we did not see: any missing key may be here now.
    all_keys: bool,
    /// When the last such key came. Reading again waits a moment after it.
    keys_at: Option<Instant>,
    /// When the first of the keys came that are not yet read for.
    keys_since: Option<Instant>,
    reread: Option<Reread>,
    /// The key backup may have keys for this chat: ask it.
    ask_backup: bool,
    /// The backup was asked for all keys of this chat since the start, or
    /// since it last became usable.
    asked_backup: bool,
    empty_pages: u32,
    /// After a failed request: not before this time.
    not_before: Option<Instant>,
    failures: u32,
    /// Display names by user id, as far as known.
    names: HashMap<String, String>,
    /// The newest message that went in, for the context of a short one
    /// right after it.
    previous: feed::Previous,
}

impl Chat {
    /// A chat as it is followed from the start of the app, with the mark
    /// it has in the index.
    fn with_mark(mark: RoomMark) -> Chat {
        let mut chat = Chat {
            // Always look once: messages may have come while the app was
            // closed.
            catch_up: Some(CatchUp::default()),
            ..Chat::default()
        };
        if !mark.came.is_none() {
            // Keys came in an earlier run, and the app was closed before
            // their pages were read again.
            chat.keys = mark.came.keys.clone();
            chat.unknown_key = mark.came.unknown;
            chat.all_keys = mark.came.all;
            chat.key_came();
        }
        chat.mark = mark;
        chat
    }

    /// There is a good reason to read the pages with nameless keys again at
    /// the next chance: forgets how often it was in vain.
    fn unnamed_may_come(&mut self) {
        self.mark.nameless = Nameless::default();
        if let Some(reread) = self.reread.as_mut() {
            reread.unnamed_again = true;
        }
    }

    /// The pages with nameless keys were read again. `gained`: some of
    /// their messages can be read now.
    fn unnamed_read(&mut self, gained: bool) {
        self.mark.nameless = Nameless {
            at_ms: now_ms(),
            in_vain: if gained {
                0
            } else {
                self.mark.nameless.in_vain.saturating_add(1)
            },
        };
    }

    /// Writes into the mark which keys came and are not read for yet:
    /// the ones that wait, and the ones whose pages are being read now.
    /// True when that changed the mark.
    fn remember_keys(&mut self) -> bool {
        let mut came = Came {
            keys: self.keys.clone(),
            unknown: self.unknown_key,
            all: self.all_keys,
        };
        if let Some(reread) = &self.reread {
            came.add(&reread.came);
        }
        if self.mark.came == came {
            return false;
        }
        self.mark.came = came;
        true
    }

    fn ready(&self, now: Instant) -> bool {
        self.not_before.is_none_or(|at| at <= now)
    }

    /// True when the pages with nameless keys may be read again now. Goes
    /// by the clock on the wall: [`Instant`] stands still while a Mac
    /// sleeps, and a day would become three.
    fn unnamed_due(&self) -> bool {
        self.unknown_key && self.mark.nameless.left(now_ms()).is_zero()
    }

    /// True when keys came that are worth reading pages again for.
    fn has_keys(&self) -> bool {
        self.all_keys || !self.keys.is_empty() || self.unnamed_due()
    }

    /// When reading again may start: a moment after the last key, but not
    /// long after the first.
    fn keys_settle_at(&self) -> Option<Instant> {
        let quiet = self.keys_at? + KEY_SETTLE;
        let latest = self.keys_since.map(|at| at + KEY_SETTLE_MAX);
        Some(latest.map_or(quiet, |latest| quiet.min(latest)))
    }

    fn wants_reread(&self, now: Instant) -> bool {
        self.reread.is_some()
            || (self.has_keys() && self.keys_settle_at().is_none_or(|at| at <= now))
    }

    /// A key came, or may have come.
    fn key_came(&mut self) {
        let now = Instant::now();
        self.keys_since.get_or_insert(now);
        self.keys_at = Some(now);
    }
}

enum Job {
    CatchUp(OwnedRoomId),
    Backup(OwnedRoomId),
    Reread(OwnedRoomId),
    History(OwnedRoomId),
}

/// One page of events from the server.
struct Page {
    /// Newest first, as the server gives them.
    events: Vec<TimelineEvent>,
    state: Vec<Raw<AnyStateEvent>>,
    /// Where the next older page starts. `None` at the start of the chat.
    end: Option<String>,
}

pub(crate) struct Reader {
    session: Arc<Session>,
    index: Arc<Index>,
    search: Arc<Search>,
    chats: HashMap<OwnedRoomId, Chat>,
    /// Chat rooms, most recent activity first.
    order: Vec<OwnedRoomId>,
    /// Whose turn it is to read history.
    turn: usize,
    /// Rooms that hold app data. Never read.
    data_rooms: HashSet<OwnedRoomId>,
    /// The last state of the key backup we saw.
    recovery: Option<RecoveryState>,
    /// True once rooms that should not be in the index were removed.
    swept: bool,
    /// Rooms the server says we are not in, though this device has not
    /// heard of it yet. Not followed until the sync says we are back.
    out: HashSet<OwnedRoomId>,
    /// Events per request for history, and for a first small look.
    page: u32,
    probe: u32,
    /// How many missing keys of one chat are remembered by name.
    max_named: usize,
}

/// True for rooms that hold app data: tasks, calendars, docs, meetings.
/// The same rule the chat list uses.
fn is_data_type(room_type: Option<&str>) -> bool {
    room_type.is_some_and(|t| t.starts_with(NS))
}

/// The name a chat shows in the chat list.
pub(crate) fn title_of(room: &Room) -> String {
    room.name()
        .map(|name| name.trim().to_owned())
        .filter(|name| !name.is_empty())
        .or_else(|| room.cached_display_name().map(|name| name.to_string()))
        .unwrap_or_default()
}

/// Display names from the member events a history page brings along.
fn names_in(state: &[Raw<AnyStateEvent>]) -> HashMap<String, String> {
    #[derive(Deserialize)]
    struct Member {
        #[serde(rename = "type")]
        event_type: String,
        state_key: Option<String>,
        content: Option<MemberContent>,
    }
    #[derive(Deserialize)]
    struct MemberContent {
        displayname: Option<String>,
    }
    let mut names = HashMap::new();
    for raw in state {
        let Ok(member) = raw.deserialize_as_unchecked::<Member>() else {
            continue;
        };
        if member.event_type != "m.room.member" {
            continue;
        }
        let name = member
            .content
            .and_then(|c| c.displayname)
            .map(|n| n.trim().to_owned())
            .filter(|n| !n.is_empty());
        if let (Some(user), Some(name)) = (member.state_key, name) {
            names.insert(user, name);
        }
    }
    names
}

fn next_wait(failures: u32) -> Duration {
    let factor = 1u32 << failures.saturating_sub(1).min(16);
    FIRST_WAIT.saturating_mul(factor).min(MAX_WAIT)
}

impl Reader {
    pub(crate) fn new(session: Arc<Session>, index: Arc<Index>, search: Arc<Search>) -> Reader {
        let page = match search.page_size {
            0 => PAGE,
            n => n.min(1_000),
        };
        Reader {
            page,
            probe: PROBE.min(page),
            max_named: search.max_named_keys,
            session,
            index,
            search,
            chats: HashMap::new(),
            order: Vec::new(),
            turn: 0,
            data_rooms: HashSet::new(),
            recovery: None,
            swept: false,
            out: HashSet::new(),
        }
    }

    pub(crate) async fn run(mut self) {
        let client = self.session.client.clone();
        // Listen first, then look at what is there: nothing falls between.
        let mut updates = client.subscribe_to_all_room_updates();
        // The keys that came since the session started, if this is the
        // first reader of the session. Otherwise the keys from now on.
        let early = self
            .session
            .early_keys
            .lock()
            .ok()
            .and_then(|mut k| k.take());
        let mut keys = match early {
            Some(keys) => keys,
            None => key_stream(&client).await,
        };
        let mut paused = self.search.paused();
        let mut ready = self.session.rooms_ready.subscribe();
        let mut recovery = self.search.channels.recovery.subscribe();
        self.recovery = Some(*recovery.borrow_and_update()).filter(known);

        // The rooms are looked at again on a clock of its own. Nothing
        // else resets it: while the app is online, something happens all
        // the time.
        let mut look = tokio::time::interval_at(Instant::now() + IDLE, IDLE);
        look.set_missed_tick_behavior(MissedTickBehavior::Delay);

        self.find_rooms().await;
        loop {
            if !self.swept && *ready.borrow() {
                self.find_rooms().await;
                self.sweep().await;
            }
            let now = Instant::now();
            let job = if *paused.borrow() {
                None
            } else {
                self.next_job(now)
            };
            let wait = match &job {
                Some(_) => REST,
                None => self.idle_wait(now, *paused.borrow()),
            };
            tokio::select! {
                biased;
                update = updates.recv() => match update {
                    Ok(update) => self.on_update(update).await,
                    // We were too slow and missed some. A missed one may
                    // have said that we left a room: look at the rooms
                    // again, then at every chat.
                    Err(RecvError::Lagged(_)) => {
                        self.look_at_rooms().await;
                        self.catch_up_all();
                    }
                    Err(RecvError::Closed) => return,
                },
                Some(batch) = keys.next() => {
                    match batch {
                        Some(batch) => {
                            for (room_id, session) in batch {
                                self.on_key(&room_id, &session);
                            }
                        }
                        // We missed some: any key we wait for may be here.
                        None => self.on_keys_missed(),
                    }
                    self.remember_keys().await;
                }
                changed = paused.changed() => {
                    if changed.is_err() {
                        return;
                    }
                }
                _ = ready.changed(), if !self.swept => {}
                changed = recovery.changed() => {
                    if changed.is_ok() {
                        let state = *recovery.borrow_and_update();
                        self.on_recovery(state);
                    }
                }
                _ = look.tick() => self.look_at_rooms().await,
                _ = tokio::time::sleep(wait) => {
                    if let Some(job) = job {
                        self.work(job).await;
                    }
                }
            }
        }
    }

    /// How long to sleep when there is no job: until a chat that failed
    /// may be tried again, or until the keys that came have settled.
    fn idle_wait(&self, now: Instant, paused: bool) -> Duration {
        if paused {
            return IDLE;
        }
        self.chats
            .values()
            .filter_map(|chat| {
                // A chat that failed: when it may be tried again.
                if !chat.ready(now) {
                    return chat.not_before;
                }
                // Keys that came a moment ago: when they have settled.
                chat.keys_settle_at()
                    .filter(|at| *at > now && chat.has_keys() && chat.reread.is_none())
            })
            .map(|at| at.saturating_duration_since(now))
            .min()
            .map_or(IDLE, |wait| wait.clamp(REST, IDLE))
    }

    // ---- which rooms ---------------------------------------------------

    /// Looks at the rooms the account is in and starts to follow the chats
    /// among them that are new to us.
    async fn find_rooms(&mut self) {
        let rooms = self.session.client.joined_rooms();
        let joined: HashSet<OwnedRoomId> = rooms.iter().map(|r| r.room_id().to_owned()).collect();

        // Chats we are no longer in.
        let gone: Vec<OwnedRoomId> = self
            .chats
            .keys()
            .filter(|id| !joined.contains(*id))
            .cloned()
            .collect();
        for room_id in gone {
            self.forget(&room_id).await;
        }
        // This device has heard of it now.
        self.out.retain(|id| joined.contains(id));

        for room in &rooms {
            self.follow(room).await;
        }
        self.sort();
        self.count();
    }

    /// Starts to follow one room, if it is a chat we do not follow yet.
    async fn follow(&mut self, room: &Room) {
        let room_id = room.room_id();
        if self.chats.contains_key(room_id)
            || self.data_rooms.contains(room_id)
            || self.out.contains(room_id)
        {
            return;
        }
        if room.state() != Membership::Joined {
            return;
        }
        // Until the room's first event is known we cannot tell a chat
        // from a data room. It is looked at again later.
        if room.create_content().is_none() {
            return;
        }
        let room_type = room.room_type().map(|t| t.to_string());
        if is_data_type(room_type.as_deref()) {
            self.data_rooms.insert(room_id.to_owned());
            return;
        }
        let index = self.index.clone();
        let key = room_id.to_string();
        let mark = match blocking(move || index.get_mark(&key)).await {
            Ok(mark) => RoomMark::parse(mark, self.max_named),
            Err(error) => {
                self.search.set_problem(Some(error.to_string()));
                return;
            }
        };
        self.chats.insert(room_id.to_owned(), Chat::with_mark(mark));
    }

    /// Most recent activity first, so the chats people use are read first.
    fn sort(&mut self) {
        let client = &self.session.client;
        let mut order: Vec<(OwnedRoomId, i64)> = self
            .chats
            .keys()
            .map(|id| {
                let stamp = client
                    .get_room(id)
                    .and_then(|room| room.latest_event_timestamp())
                    .map(millis)
                    .unwrap_or_default();
                (id.clone(), stamp)
            })
            .collect();
        order.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
        self.order = order.into_iter().map(|(id, _)| id).collect();
    }

    fn count(&self) {
        let mut counts = Counts {
            chats: self.chats.len() as u32,
            ..Counts::default()
        };
        for chat in self.chats.values() {
            if chat.mark.done {
                counts.chats_done += 1;
            }
            counts.unreadable += chat.mark.unreadable();
        }
        self.search.set_counts(counts);
    }

    /// Takes a room out of the index: the person left it or was removed.
    async fn forget(&mut self, room_id: &RoomId) {
        self.chats.remove(room_id);
        self.order.retain(|id| id != room_id);
        let index = self.index.clone();
        let key = room_id.to_string();
        let removed = blocking(move || {
            let removed = index.delete_source(&key)?;
            if removed >= COMPACT_AFTER {
                index.compact()?;
            }
            Ok(removed)
        })
        .await;
        match removed {
            Ok(removed) if removed > 0 => {
                tracing::debug!(%room_id, removed, "a room left the search index");
            }
            Ok(_) => {}
            Err(error) => self.search.set_problem(Some(error.to_string())),
        }
        self.count();
        self.search.touch();
    }

    /// The look at the rooms that comes again and again: which chats are
    /// new, which is the person no longer in, and is anything in the index
    /// that should not be there (a room whose messages could not be
    /// deleted when the person left it).
    async fn look_at_rooms(&mut self) {
        self.find_rooms().await;
        if self.swept {
            self.sweep().await;
        }
    }

    /// When the first sync has brought the rooms, and at every look at the
    /// rooms after that: removes what is in the index of rooms the person
    /// is not in any more (they left while the app was closed) and of
    /// rooms that turned out to hold app data.
    async fn sweep(&mut self) {
        self.swept = true;
        let index = self.index.clone();
        let Ok(indexed) = blocking(move || index.source_ids(PieceKind::Message)).await else {
            return;
        };
        for id in indexed {
            let Ok(room_id) = RoomId::parse(&id) else {
                continue;
            };
            if self.chats.contains_key(&room_id) {
                continue;
            }
            let room = self.session.client.get_room(&room_id);
            let keep = room.as_ref().is_some_and(|room| {
                room.state() == Membership::Joined
                    && !self.data_rooms.contains(&room_id)
                    && !self.out.contains(&room_id)
            });
            if !keep {
                self.forget(&room_id).await;
            }
        }
    }

    // ---- what comes with the sync --------------------------------------

    async fn on_update(&mut self, update: RoomUpdates) {
        for room_id in update.left.keys() {
            // This device has heard of it now.
            self.out.remove(room_id);
            self.forget(room_id).await;
        }
        for (room_id, joined) in update.joined {
            let Some(room) = self.session.client.get_room(&room_id) else {
                continue;
            };
            // The server sends us this room: we are in it (again).
            self.out.remove(&room_id);
            if !self.chats.contains_key(&room_id) {
                self.follow(&room).await;
                if self.chats.contains_key(&room_id) {
                    // A new chat: read it first.
                    self.order.insert(0, room_id.clone());
                    self.count();
                }
                // What it holds comes with its first look.
                continue;
            }
            let timeline = joined.timeline;
            if timeline.events.is_empty() {
                continue;
            }
            let Some(chat) = self.chats.get_mut(&room_id) else {
                continue;
            };
            // The sync left messages out, or we are in the middle of
            // catching up: what came goes in now, the rest is read after.
            let whole = !timeline.limited && chat.catch_up.is_none();
            if !whole {
                match chat.catch_up.as_mut() {
                    Some(catch_up) if catch_up.started => catch_up.again = true,
                    Some(_) => {}
                    None => chat.catch_up = Some(CatchUp::default()),
                }
            }
            let newest = timeline
                .events
                .last()
                .and_then(|e| e.event_id())
                .map(|id| id.to_string());
            match self.feed(&room, &timeline.events, &[], true).await {
                Ok(unreadable) => {
                    if whole {
                        let max_named = self.max_named + SPARE_NAMES;
                        if let Some(chat) = self.chats.get_mut(&room_id) {
                            chat.mark.note(None, 0, None, &unreadable, max_named);
                            if newest.is_some() {
                                chat.mark.top = newest;
                            }
                        }
                        self.save_mark(&room_id).await;
                    }
                }
                Err(error) => {
                    tracing::warn!(%room_id, %error, "new messages did not reach the index");
                    self.search.set_problem(Some(error.to_string()));
                    // Read them from the server later.
                    if let Some(chat) = self.chats.get_mut(&room_id) {
                        chat.catch_up.get_or_insert_with(CatchUp::default);
                    }
                }
            }
        }
    }

    fn catch_up_all(&mut self) {
        for chat in self.chats.values_mut() {
            match chat.catch_up.as_mut() {
                Some(catch_up) if catch_up.started => catch_up.again = true,
                Some(_) => {}
                None => chat.catch_up = Some(CatchUp::default()),
            }
        }
    }

    /// A key came. If a page waits for it, that page is read again.
    fn on_key(&mut self, room_id: &RoomId, session: &str) {
        let Some(chat) = self.chats.get_mut(room_id) else {
            return;
        };
        let name = key_name(session);
        if chat.mark.names(&name) {
            tracing::debug!(%room_id, key = %name, "a key came that a page waits for");
            chat.keys.insert(name);
            chat.key_came();
        } else if chat.mark.has_unnamed() {
            // It may be the key of messages we could not name.
            tracing::debug!(%room_id, key = %name, "a key came that may be for nameless messages");
            chat.unknown_key = true;
            chat.key_came();
        }
    }

    /// Writes the keys that came into the marks, so they are not lost
    /// when the app is closed before their pages are read again.
    async fn remember_keys(&mut self) {
        let changed: Vec<OwnedRoomId> = self
            .chats
            .iter_mut()
            .filter_map(|(id, chat)| chat.remember_keys().then(|| id.clone()))
            .collect();
        for room_id in changed {
            self.save_mark(&room_id).await;
        }
    }

    /// Keys came and we did not see which: read again every page that
    /// waits for one.
    fn on_keys_missed(&mut self) {
        for chat in self.chats.values_mut() {
            if !chat.mark.holes.is_empty() {
                chat.all_keys = true;
                chat.key_came();
            }
        }
    }

    /// The key backup became usable on this device (the person entered
    /// the recovery key): it may hold the keys we miss.
    fn on_recovery(&mut self, state: RecoveryState) {
        let before = self.recovery.replace(state);
        let came_on =
            state == RecoveryState::Enabled && before.is_some_and(|b| b != RecoveryState::Enabled);
        if !known(&state) {
            self.recovery = before;
        }
        if came_on {
            for chat in self.chats.values_mut() {
                chat.ask_backup = !chat.mark.holes.is_empty();
                // Pages read from now on ask it themselves, once.
                chat.asked_backup = false;
            }
        }
    }

    // ---- the work, one step at a time ----------------------------------

    fn next_job(&mut self, now: Instant) -> Option<Job> {
        let ready = |id: &&OwnedRoomId| self.chats.get(*id).is_some_and(|c| c.ready(now));
        if let Some(id) = self
            .order
            .iter()
            .filter(ready)
            .find(|id| self.chats[*id].catch_up.is_some())
        {
            return Some(Job::CatchUp(id.clone()));
        }
        if let Some(id) = self
            .order
            .iter()
            .filter(ready)
            .find(|id| self.chats[*id].ask_backup)
        {
            return Some(Job::Backup(id.clone()));
        }
        if let Some(id) = self
            .order
            .iter()
            .filter(ready)
            .find(|id| self.chats[*id].wants_reread(now))
        {
            return Some(Job::Reread(id.clone()));
        }
        // History: every chat in turn.
        let count = self.order.len();
        for step in 0..count {
            let at = (self.turn + step) % count;
            let id = &self.order[at];
            let chat = &self.chats[id];
            if chat.ready(now) && !chat.mark.done && chat.mark.top.is_some() {
                self.turn = (at + 1) % count;
                return Some(Job::History(id.clone()));
            }
        }
        None
    }

    async fn work(&mut self, job: Job) {
        let room_id = match &job {
            Job::CatchUp(id) | Job::Backup(id) | Job::Reread(id) | Job::History(id) => id.clone(),
        };
        let Some(room) = self.session.client.get_room(&room_id) else {
            self.forget(&room_id).await;
            return;
        };
        let result = match job {
            Job::CatchUp(_) => self.catch_up(&room).await,
            Job::Backup(_) => {
                if let Some(chat) = self.chats.get_mut(&room_id) {
                    chat.ask_backup = false;
                    chat.asked_backup = true;
                    // What it brings may be for messages without a name.
                    chat.unnamed_may_come();
                }
                // The keys it brings arrive like any key that came late.
                fetch_room_keys(&room).await;
                Ok(())
            }
            Job::Reread(_) => self.reread(&room).await,
            Job::History(_) => self.history(&room).await,
        };
        if let Err(error) = &result {
            // "Not allowed" may mean that we were taken out of the room
            // and this device has not heard of it. Ask the server.
            if says_no(error) && self.is_out(&room_id).await {
                tracing::debug!(%room_id, "no longer in this room: it leaves the index");
                self.out.insert(room_id.clone());
                self.forget(&room_id).await;
                return;
            }
        }
        let Some(chat) = self.chats.get_mut(&room_id) else {
            return;
        };
        match result {
            Ok(()) => {
                chat.failures = 0;
                chat.not_before = None;
            }
            Err(error) => {
                chat.failures += 1;
                let wait = next_wait(chat.failures);
                chat.not_before = Some(Instant::now() + wait);
                tracing::debug!(%room_id, %error, ?wait, "reading a chat failed, trying later");
            }
        }
        self.count();
    }

    /// Asks the server whether we are still in this room. False also when
    /// the server cannot be asked: then nothing is taken out.
    async fn is_out(&self, room_id: &RoomId) -> bool {
        use matrix_sdk::ruma::api::client::membership::joined_rooms;
        match self
            .session
            .client
            .send(joined_rooms::v3::Request::new())
            .await
        {
            Ok(answer) => !answer.joined_rooms.iter().any(|id| id == room_id),
            Err(error) => {
                tracing::debug!(%error, "could not ask which rooms we are in");
                false
            }
        }
    }

    /// Gets one page for the index. When it holds messages this device
    /// has no key for, the key backup is asked for all keys of the chat
    /// (once), and those messages are tried again right here: no second
    /// request for the page, and the pages after it can be read at once.
    async fn fetch_for_index(
        &mut self,
        room: &Room,
        from: Option<String>,
        limit: u32,
    ) -> Result<Page> {
        self.search.count_page_request();
        let mut page = self.fetch(room, from, limit).await?;
        let room_id = room.room_id();
        let ask = page.events.iter().any(|event| event.kind.is_utd())
            && self.recovery == Some(RecoveryState::Enabled)
            && self.chats.get(room_id).is_some_and(|c| !c.asked_backup);
        if ask {
            if let Some(chat) = self.chats.get_mut(room_id) {
                chat.asked_backup = true;
                chat.ask_backup = false;
                // What it brings may be for messages without a name.
                chat.unnamed_may_come();
            }
            fetch_room_keys(room).await;
            for event in &mut page.events {
                if event.kind.is_utd() {
                    if let Some(readable) = decrypt_again(room, event).await {
                        *event = readable;
                    }
                }
            }
        }
        Ok(page)
    }

    /// Gets one page of events, going back from `from`.
    async fn fetch(&self, room: &Room, from: Option<String>, limit: u32) -> Result<Page> {
        let mut options = MessagesOptions::backward();
        options.limit = UInt::from(limit);
        options.from = from;
        // Sends the names of the people who wrote the events along.
        options.filter = RoomEventFilter::with_lazy_loading();
        let page = room.messages(options).await?;
        Ok(Page {
            events: page.chunk,
            state: page.state,
            end: page.end,
        })
    }

    /// Puts events into the index. `events` are oldest first when
    /// `in_order`, newest first when not. Gives back the messages that
    /// could not be read.
    async fn feed(
        &mut self,
        room: &Room,
        events: &[TimelineEvent],
        state: &[Raw<AnyStateEvent>],
        in_order: bool,
    ) -> Result<Vec<(String, i64)>> {
        let room_id = room.room_id().to_owned();
        let mut seen: Vec<feed::Seen> = events.iter().map(feed::read).collect();
        if !in_order {
            seen.reverse();
        }
        if seen.iter().all(|s| matches!(s, feed::Seen::Other)) {
            return Ok(Vec::new());
        }

        // Names: what the app knows now is best. What the page says is
        // how it was back then, so it only fills gaps.
        let then = names_in(state);
        let mut senders: Vec<&str> = seen
            .iter()
            .filter_map(|s| match s {
                feed::Seen::First { sender, .. } | feed::Seen::Edit { sender, .. } => {
                    Some(sender.as_str())
                }
                _ => None,
            })
            .collect();
        senders.sort_unstable();
        senders.dedup();
        let mut found: Vec<(String, String)> = Vec::new();
        {
            let known = self.chats.get(&room_id).map(|c| &c.names);
            for sender in senders {
                if known.is_some_and(|names| names.contains_key(sender)) {
                    continue;
                }
                let mut name = None;
                if let Ok(user) = UserId::parse(sender) {
                    if let Ok(Some(member)) = room.get_member_no_sync(&user).await {
                        name = member.display_name().map(|n| n.trim().to_owned());
                    }
                }
                let name = name
                    .filter(|n| !n.is_empty())
                    .or_else(|| then.get(sender).cloned());
                if let Some(name) = name {
                    found.push((sender.to_owned(), name));
                }
            }
        }
        let title = title_of(room);
        let Some(chat) = self.chats.get_mut(&room_id) else {
            return Ok(Vec::new());
        };
        chat.names.extend(found);

        // Old pages are not "the message before" of anything new.
        let mut no_previous = None;
        let previous = if in_order {
            &mut chat.previous
        } else {
            &mut no_previous
        };
        let info = feed::RoomInfo {
            room_id: room_id.as_str(),
            title: &title,
            names: &chat.names,
        };
        let batch = feed::batch(&info, &seen, previous);
        let feed::Batch {
            versions,
            removed,
            unreadable,
        } = batch;
        if !unreadable.is_empty() {
            tracing::debug!(%room_id, count = unreadable.len(), live = in_order, "messages without a key");
        }
        if versions.is_empty() && removed.is_empty() {
            return Ok(unreadable);
        }

        let index = self.index.clone();
        let key = room_id.to_string();
        let stored = versions.len();
        let lost_text = blocking(move || {
            let lost_text = if removed.is_empty() {
                Vec::new()
            } else {
                index.delete_for_good(&key, &removed)?
            };
            index.upsert_messages(&versions)?;
            Ok(lost_text)
        })
        .await?;
        self.search.set_problem(None);

        // An edit was removed and its message showed that edit: get the
        // message as it was first written.
        for id in lost_text {
            let Ok(event_id) = matrix_sdk::ruma::EventId::parse(&id) else {
                continue;
            };
            let Ok(event) = room.event(&event_id, None).await else {
                continue;
            };
            let first = feed::read(&event);
            if matches!(first, feed::Seen::First { .. }) {
                let batch = feed::batch(&info_for(&room_id, &title, self), &[first], &mut None);
                let index = self.index.clone();
                blocking(move || index.upsert_messages(&batch.versions)).await?;
            }
        }
        if stored > 0 {
            self.search.fed();
        } else {
            self.search.touch();
        }
        Ok(unreadable)
    }

    async fn save_mark(&mut self, room_id: &RoomId) {
        let Some(chat) = self.chats.get(room_id) else {
            return;
        };
        let Ok(json) = serde_json::to_string(&chat.mark) else {
            return;
        };
        let index = self.index.clone();
        let key = room_id.to_string();
        if let Err(error) = blocking(move || index.set_mark(&key, &json)).await {
            self.search.set_problem(Some(error.to_string()));
        }
    }

    /// One step of catching up: one page from now (or from where the last
    /// step ended) back towards the newest event we have.
    async fn catch_up(&mut self, room: &Room) -> Result<()> {
        let room_id = room.room_id().to_owned();
        let Some(chat) = self.chats.get_mut(&room_id) else {
            return Ok(());
        };
        let top = chat.mark.top.clone();
        let Some(catch_up) = chat.catch_up.as_mut() else {
            return Ok(());
        };
        let first_step = !catch_up.started;
        let from = catch_up.from.clone();
        // A chat we know: a small look is enough most of the time.
        let limit = if first_step && top.is_some() {
            self.probe
        } else {
            self.page
        };
        let page = self.fetch_for_index(room, from.clone(), limit).await?;

        // Everything newer than `top` is new to us.
        let reached = top.as_deref().and_then(|top| {
            page.events
                .iter()
                .position(|e| e.event_id().is_some_and(|id| id.as_str() == top))
        });
        let fresh = &page.events[..reached.unwrap_or(page.events.len())];
        let unreadable = self.feed(room, fresh, &page.state, false).await?;

        let max_named = self.max_named;
        let Some(chat) = self.chats.get_mut(&room_id) else {
            return Ok(());
        };
        // Counted now, so a key that comes a moment later finds them. The
        // mark is only saved when all of this is done, so a restart in
        // the middle counts nothing twice.
        let stop = reached.and(top.as_deref());
        let max_named = match from {
            Some(_) => max_named,
            None => max_named + SPARE_NAMES,
        };
        chat.mark
            .note(from.as_deref(), limit, stop, &unreadable, max_named);
        let Some(catch_up) = chat.catch_up.as_mut() else {
            return Ok(());
        };
        if first_step {
            catch_up.started = true;
            catch_up.new_top = page
                .events
                .first()
                .and_then(|e| e.event_id())
                .map(|id| id.to_string());
        }
        let at_start = page.end.is_none() || page.end == from;
        // A chat that is new to us: this page was its first, and reading
        // history goes on from here.
        let new_chat = top.is_none();
        if reached.is_none() && !at_start && !new_chat {
            catch_up.from = page.end;
            return Ok(());
        }

        // Done: from `back` up to now, everything is in.
        let Some(done) = chat.catch_up.take() else {
            return Ok(());
        };
        if done.new_top.is_some() {
            chat.mark.top = done.new_top;
        }
        if new_chat {
            chat.mark.back = page.end.clone();
        }
        if at_start && reached.is_none() {
            // Read to the first message on the way.
            chat.mark.done = true;
            chat.mark.back = None;
        }
        if chat.mark.top.is_none() {
            // An empty chat. Nothing to read; new messages come by sync.
            chat.mark.done = true;
        }
        if done.again {
            chat.catch_up = Some(CatchUp::default());
        }
        self.save_mark(&room_id).await;
        Ok(())
    }

    /// One step of reading history: the next older page.
    async fn history(&mut self, room: &Room) -> Result<()> {
        let room_id = room.room_id().to_owned();
        let Some(chat) = self.chats.get(&room_id) else {
            return Ok(());
        };
        let from = chat.mark.back.clone();
        if from.is_none() {
            // No older page to ask for.
            if let Some(chat) = self.chats.get_mut(&room_id) {
                chat.mark.done = true;
            }
            self.save_mark(&room_id).await;
            return Ok(());
        }
        let limit = self.page;
        let page = self.fetch_for_index(room, from.clone(), limit).await?;
        let unreadable = self.feed(room, &page.events, &page.state, false).await?;

        let max_named = self.max_named;
        let Some(chat) = self.chats.get_mut(&room_id) else {
            return Ok(());
        };
        chat.mark
            .note(from.as_deref(), limit, None, &unreadable, max_named);
        chat.empty_pages = if page.events.is_empty() {
            chat.empty_pages + 1
        } else {
            0
        };
        if page.end.is_none() || page.end == from || chat.empty_pages >= MAX_EMPTY_PAGES {
            chat.mark.done = true;
            chat.mark.back = None;
        } else {
            chat.mark.back = page.end;
        }
        // The mark goes in after the messages it stands for. If the app
        // dies in between, the same page is read again, which is harmless.
        self.save_mark(&room_id).await;
        Ok(())
    }

    /// One step of reading again after keys came: one page.
    ///
    /// Every page that waits for one of the keys is asked for again, by
    /// its own place: one request for a page, however long the chat is
    /// and however often keys come. Only the newest messages, which have
    /// no place, are read from now back to the oldest of them.
    async fn reread(&mut self, room: &Room) -> Result<()> {
        let room_id = room.room_id().to_owned();
        let Some(chat) = self.chats.get_mut(&room_id) else {
            return Ok(());
        };
        if chat.reread.is_none() {
            // Which pages? Each is read once for all keys that came.
            let all = std::mem::take(&mut chat.all_keys);
            let keys = std::mem::take(&mut chat.keys);
            let unnamed = all || chat.unnamed_due();
            if unnamed {
                chat.unknown_key = false;
            }
            chat.keys_at = None;
            chat.keys_since = None;
            let mut plan = Reread {
                came: Came {
                    keys: keys.clone(),
                    unknown: unnamed,
                    all,
                },
                ..Reread::default()
            };
            for hole in &chat.mark.holes {
                match &hole.at {
                    Some(at) => {
                        let wanted = all
                            || (unnamed && hole.more.n > 0)
                            || hole.lost.keys().any(|name| keys.contains(name));
                        if wanted {
                            plan.todo.push_back(at.clone());
                        }
                    }
                    None => plan.walk = Walk::plan(hole, all, &keys, unnamed),
                }
            }
            if plan.todo.is_empty() && plan.walk.is_none() {
                // No page waits for these keys any more.
                if chat.remember_keys() {
                    self.save_mark(&room_id).await;
                }
                return Ok(());
            }
            tracing::debug!(
                %room_id,
                pages = plan.todo.len(),
                from_now = plan.walk.is_some(),
                "reading again for keys that came"
            );
            chat.reread = Some(plan);
        }

        // The newest messages first: they are what people look for.
        let walking = chat.reread.as_ref().is_some_and(|r| r.walk.is_some());
        if walking {
            self.walk(room).await?;
        } else {
            let next = chat.reread.as_mut().and_then(|r| r.todo.pop_front());
            if let Some(at) = next {
                if let Err(error) = self.read_hole(room, &at).await {
                    self.hole_failed(&room_id, at, &error).await;
                    return Err(error);
                }
                if let Some(reread) = self.chats.get_mut(&room_id).and_then(|c| c.reread.as_mut()) {
                    reread.refused = 0;
                }
            }
        }
        let mut done = false;
        if let Some(chat) = self.chats.get_mut(&room_id) {
            if let Some(read) = chat
                .reread
                .take_if(|r| r.todo.is_empty() && r.walk.is_none())
            {
                if read.came.unknown && !read.unnamed_again {
                    chat.unnamed_read(read.gained);
                }
                // All pages for these keys are read: the mark can let
                // go of the keys.
                done = chat.remember_keys() || read.came.unknown;
            }
        }
        if done {
            self.save_mark(&room_id).await;
        }
        Ok(())
    }

    /// A page could not be read again. It is tried again later. But when
    /// the server itself refuses it, again and again, the place is no
    /// good any more: then its messages are read by going back from now,
    /// so they are not lost and the other pages do not wait behind it.
    async fn hole_failed(&mut self, room_id: &RoomId, at: String, error: &WrenError) {
        let Some(chat) = self.chats.get_mut(room_id) else {
            return;
        };
        let Some(reread) = chat.reread.as_mut() else {
            return;
        };
        if !refused_by_server(error) {
            // No line, or the server is busy: the same page, later.
            reread.todo.push_front(at);
            return;
        }
        reread.refused += 1;
        if reread.refused < MAX_REFUSED {
            reread.todo.push_front(at);
            return;
        }
        reread.refused = 0;
        tracing::debug!(%room_id, "a page cannot be asked for again: reading from now instead");
        let (names, unnamed) = chat.mark.lose_place(&at);
        chat.keys.extend(names);
        if unnamed {
            chat.unknown_key = true;
            chat.unnamed_may_come();
        }
        chat.key_came();
        chat.remember_keys();
        self.save_mark(room_id).await;
    }

    /// Reads one page with a place again and notes what it still cannot
    /// read.
    async fn read_hole(&mut self, room: &Room, at: &str) -> Result<()> {
        let room_id = room.room_id().to_owned();
        let hole = self
            .chats
            .get(&room_id)
            .and_then(|chat| chat.mark.holes.iter().find(|h| h.at.as_deref() == Some(at)))
            .map(|hole| (hole.limit, hole.stop.clone()));
        // Gone in the meantime (the chat was read from scratch).
        let Some((limit, stop)) = hole else {
            return Ok(());
        };
        let limit = if limit == 0 { self.page } else { limit };
        let page = self
            .fetch_for_index(room, Some(at.to_owned()), limit)
            .await?;
        let reached = stop.as_deref().and_then(|stop| {
            page.events
                .iter()
                .position(|e| e.event_id().is_some_and(|id| id.as_str() == stop))
        });
        let own = &page.events[..reached.unwrap_or(page.events.len())];
        let unreadable = self.feed(room, own, &page.state, false).await?;
        let max_named = self.max_named;
        if let Some(chat) = self.chats.get_mut(&room_id) {
            let before = chat.mark.holes.iter().find(|h| h.at.as_deref() == Some(at));
            let gained = before.is_some_and(|hole| hole.nameless_gained(&unreadable));
            if let Some(reread) = chat.reread.as_mut() {
                reread.gained |= gained;
            }
            chat.mark
                .note(Some(at), limit, stop.as_deref(), &unreadable, max_named);
        }
        self.save_mark(&room_id).await;
        Ok(())
    }

    /// One step of reading the newest messages again: one page, from now
    /// back to the oldest message that could not be read.
    async fn walk(&mut self, room: &Room) -> Result<()> {
        let room_id = room.room_id().to_owned();
        let from = self
            .chats
            .get(&room_id)
            .and_then(|chat| chat.reread.as_ref())
            .and_then(|reread| reread.walk.as_ref())
            .and_then(|walk| walk.from.clone());
        let page = self.fetch_for_index(room, from.clone(), self.page).await?;
        let unreadable = self.feed(room, &page.events, &page.state, false).await?;
        let oldest = page
            .events
            .iter()
            .filter_map(|e| e.timestamp())
            .map(millis)
            .min();

        let max_named = self.max_named;
        let Some(chat) = self.chats.get_mut(&room_id) else {
            return Ok(());
        };
        let Some(walk) = chat.reread.as_mut().and_then(|r| r.walk.as_mut()) else {
            return Ok(());
        };
        for (session, time_ms) in unreadable {
            let name = key_name(&session);
            // Only what the walk is for. Other messages on these pages
            // are counted where they were first read.
            let ours = match walk.names.get(&name) {
                Some(from_ms) => time_ms >= *from_ms,
                None => {
                    walk.more_before.n > 0
                        && time_ms >= walk.more_before.from_ms
                        && !chat.mark.names(&name)
                }
            };
            if ours {
                walk.still.push((session, time_ms));
            }
        }
        let far_enough = oldest.is_some_and(|oldest| oldest < walk.until_ms);
        if !far_enough && page.end.is_some() && page.end != from {
            walk.from = page.end;
            return Ok(());
        }

        // Done. What the walk read for is no longer missing; what still
        // could not be read is counted again. What came into the hole
        // while the walk ran stays as it is.
        let Some(reread) = chat.reread.as_mut() else {
            return Ok(());
        };
        let Some(done) = reread.walk.take() else {
            return Ok(());
        };
        reread.gained |= done.nameless_gained();
        if let Some(at) = chat.mark.holes.iter().position(|hole| hole.at.is_none()) {
            let hole = &mut chat.mark.holes[at];
            for name in done.names.keys() {
                hole.lost.remove(name);
            }
            hole.more.n = hole.more.n.saturating_sub(done.more_before.n);
            if hole.more.n == 0 {
                hole.more = Lost::default();
            }
            if hole.is_empty() {
                chat.mark.holes.remove(at);
            }
        }
        chat.mark
            .note(None, 0, None, &done.still, max_named + SPARE_NAMES);
        self.save_mark(&room_id).await;
        Ok(())
    }
}

/// True for an answer of the server that may mean "you are not in this
/// room": not allowed, or no such room.
fn says_no(error: &WrenError) -> bool {
    matches!(
        error,
        WrenError::Forbidden { .. } | WrenError::NotFound { .. }
    )
}

/// True when the server answered and said no, as opposed to "could not
/// be reached" or "try later".
fn refused_by_server(error: &WrenError) -> bool {
    !matches!(
        error,
        WrenError::Network { .. } | WrenError::Timeout | WrenError::RateLimited
    )
}

/// True for a state of the key backup that says something.
fn known(state: &RecoveryState) -> bool {
    *state != RecoveryState::Unknown
}

/// The names and title for one more small batch of a room.
fn info_for<'a>(room_id: &'a RoomId, title: &'a str, reader: &'a Reader) -> feed::RoomInfo<'a> {
    static NO_NAMES: std::sync::OnceLock<HashMap<String, String>> = std::sync::OnceLock::new();
    feed::RoomInfo {
        room_id: room_id.as_str(),
        title,
        names: reader
            .chats
            .get(room_id)
            .map(|c| &c.names)
            .unwrap_or_else(|| NO_NAMES.get_or_init(HashMap::new)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn app_data_rooms_are_told_apart_by_their_type() {
        assert!(!is_data_type(None));
        assert!(!is_data_type(Some("m.space")));
        assert!(is_data_type(Some(&crate::app_type("tasks"))));
        assert!(is_data_type(Some(&crate::app_type("meeting"))));
        assert!(is_data_type(Some(&crate::app_type("team"))));
    }

    fn lost(sessions: &[(&str, i64)]) -> Vec<(String, i64)> {
        sessions
            .iter()
            .map(|(session, time)| ((*session).to_owned(), *time))
            .collect()
    }

    #[test]
    fn a_mark_survives_the_round_trip_and_old_or_broken_ones_start_fresh() {
        let mut mark = RoomMark {
            top: Some("$top".into()),
            back: Some("t12-34".into()),
            done: false,
            ..RoomMark::default()
        };
        mark.note(
            Some("t9"),
            100,
            None,
            &lost(&[("SessionOne", 5_000), ("SessionOne", 3_000), ("", 9_000)]),
            MAX_NAMED_KEYS,
        );
        mark.note(
            None,
            0,
            None,
            &lost(&[("SessionTwo", 7_000)]),
            MAX_NAMED_KEYS,
        );
        let json = serde_json::to_string(&mark).unwrap();
        assert_eq!(RoomMark::parse(Some(json), MAX_NAMED_KEYS), mark);
        assert_eq!(mark.unreadable(), 4);
        assert_eq!(mark.named(), 2);
        let page = &mark.holes[0];
        assert_eq!((page.at.as_deref(), page.limit), (Some("t9"), 100));
        assert_eq!(
            page.lost["SessionOne"],
            Lost {
                n: 2,
                from_ms: 3_000
            }
        );
        assert_eq!(page.more.n, 1);
        assert_eq!(page.oldest_ms(), Some(3_000));

        assert_eq!(RoomMark::parse(None, MAX_NAMED_KEYS), RoomMark::default());
        assert_eq!(
            RoomMark::parse(Some("not json".into()), MAX_NAMED_KEYS),
            RoomMark::default()
        );
        // A mark with fields this version does not know still reads.
        let newer = r#"{"top":"$a","done":true,"extra":1}"#;
        let parsed = RoomMark::parse(Some(newer.into()), MAX_NAMED_KEYS);
        assert!(parsed.done && parsed.top.as_deref() == Some("$a"));
        // An empty mark is short.
        assert_eq!(
            serde_json::to_string(&RoomMark::default()).unwrap(),
            r#"{"done":false}"#
        );
    }

    #[test]
    fn a_key_is_remembered_by_the_start_of_its_id() {
        assert_eq!(key_name("AbCdEfGhIjKlMnOpQrSt"), "AbCdEfGhIj");
        assert_eq!(key_name("short"), "short");
        assert_eq!(key_name(""), "");
    }

    #[test]
    fn a_page_read_again_takes_the_place_of_what_was_noted_for_it() {
        let mut mark = RoomMark::default();
        mark.note(
            Some("t5"),
            100,
            Some("$stop"),
            &lost(&[("KeyA", 1_000), ("KeyB", 2_000)]),
            MAX_NAMED_KEYS,
        );
        mark.note(
            Some("t6"),
            100,
            None,
            &lost(&[("KeyA", 500)]),
            MAX_NAMED_KEYS,
        );
        assert_eq!(mark.unreadable(), 3);
        assert!(mark.names("KeyA") && mark.names("KeyB"));

        // KeyB came: page t5 was read again and only KeyA is still missing.
        mark.note(
            Some("t5"),
            100,
            Some("$stop"),
            &lost(&[("KeyA", 1_000)]),
            MAX_NAMED_KEYS,
        );
        assert_eq!(mark.unreadable(), 2);
        assert!(!mark.names("KeyB"));
        let again = mark.holes.iter().find(|h| h.at.as_deref() == Some("t5"));
        assert_eq!(again.unwrap().stop.as_deref(), Some("$stop"));

        // KeyA came: both pages can be read, and no hole is left.
        mark.note(Some("t5"), 100, Some("$stop"), &[], MAX_NAMED_KEYS);
        mark.note(Some("t6"), 100, None, &[], MAX_NAMED_KEYS);
        assert!(mark.holes.is_empty());
        assert_eq!(mark.unreadable(), 0);
    }

    #[test]
    fn a_page_that_lost_its_place_keeps_its_messages() {
        let mut mark = RoomMark::default();
        mark.note(None, 0, None, &lost(&[("KeyA", 9_000)]), MAX_NAMED_KEYS);
        mark.note(
            Some("t5"),
            100,
            None,
            &lost(&[("KeyA", 4_000), ("KeyB", 5_000), ("", 4_500)]),
            MAX_NAMED_KEYS,
        );
        mark.note(
            Some("t6"),
            100,
            None,
            &lost(&[("KeyC", 1_000)]),
            MAX_NAMED_KEYS,
        );
        assert_eq!(mark.unreadable(), 5);

        let (mut names, unnamed) = mark.lose_place("t5");
        names.sort();
        assert_eq!(names, ["KeyA", "KeyB"]);
        assert!(unnamed);
        // Nothing is lost from the count, and the page is gone as a place.
        assert_eq!(mark.unreadable(), 5);
        assert_eq!(mark.holes.len(), 2);
        let open = mark.holes.iter().find(|hole| hole.at.is_none()).unwrap();
        assert_eq!(
            open.lost["KeyA"],
            Lost {
                n: 2,
                from_ms: 4_000
            }
        );
        assert_eq!(open.lost["KeyB"].n, 1);
        assert_eq!(open.more.n, 1);
        // The walk for it goes back to the oldest of them.
        let came: BTreeSet<String> = names.into_iter().collect();
        assert_eq!(
            Walk::plan(open, false, &came, true).unwrap().until_ms,
            4_000
        );

        // A place that is not there: nothing happens.
        assert_eq!(mark.lose_place("t9"), (Vec::new(), false));
        assert_eq!(mark.unreadable(), 5);
    }

    #[test]
    fn only_an_answer_of_the_server_counts_as_a_refusal() {
        assert!(refused_by_server(&WrenError::NotFound { what: "x".into() }));
        assert!(refused_by_server(&WrenError::Server {
            details: "bad token".into()
        }));
        assert!(!refused_by_server(&WrenError::Network {
            details: "offline".into()
        }));
        assert!(!refused_by_server(&WrenError::Timeout));
        assert!(!refused_by_server(&WrenError::RateLimited));
    }

    #[test]
    fn the_newest_messages_share_one_hole_that_adds_up() {
        let mut mark = RoomMark::default();
        mark.note(None, 0, None, &lost(&[("KeyA", 9_000)]), MAX_NAMED_KEYS);
        mark.note(
            None,
            0,
            None,
            &lost(&[("KeyA", 8_000), ("KeyB", 9_500)]),
            MAX_NAMED_KEYS,
        );
        assert_eq!(mark.holes.len(), 1);
        assert_eq!(mark.holes[0].at, None);
        assert_eq!(mark.unreadable(), 3);
        assert_eq!(mark.holes[0].oldest_ms(), Some(8_000));
    }

    #[test]
    fn keys_past_the_limit_have_no_name_but_nothing_is_lost_from_the_count() {
        let mut mark = RoomMark::default();
        // Three pages, four keys each, and only five names may be kept.
        for page in 0..3 {
            let sessions: Vec<(String, i64)> = (0..4)
                .map(|i| (format!("Key{page}{i}"), 1_000 + page * 10 + i))
                .collect();
            mark.note(Some(&format!("t{page}")), 100, None, &sessions, 5);
        }
        assert_eq!(mark.unreadable(), 12);
        assert_eq!(mark.named(), 5);
        assert!(mark.has_unnamed());
        // The first page has all its names, the second one, the third none.
        assert_eq!(mark.holes[0].more.n, 0);
        assert_eq!((mark.holes[1].lost.len(), mark.holes[1].more.n), (1, 3));
        assert_eq!((mark.holes[2].lost.len(), mark.holes[2].more.n), (0, 4));
        // A page without names still says where it is: it can be read again.
        assert_eq!(mark.holes[2].at.as_deref(), Some("t2"));
        assert_eq!(mark.holes[2].oldest_ms(), Some(1_020));
    }

    #[test]
    fn a_mark_of_the_first_format_becomes_one_hole_without_a_place() {
        let old = r#"{"top":"$a","done":true,
            "lost":{"OneSessionNumber":{"n":2,"from_ms":3000},"TwoSessionNumber":{"n":1,"from_ms":5000}},
            "more_lost":{"n":4,"from_ms":1000}}"#;
        let mark = RoomMark::parse(Some(old.into()), MAX_NAMED_KEYS);
        assert_eq!(mark.unreadable(), 7);
        assert_eq!(mark.holes.len(), 1);
        let hole = &mark.holes[0];
        assert_eq!(hole.at, None);
        assert_eq!(hole.lost[&key_name("OneSessionNumber")].n, 2);
        assert_eq!(hole.lost[&key_name("TwoSessionNumber")].n, 1);
        assert_eq!(hole.more.n, 4);
        assert_eq!(hole.oldest_ms(), Some(1_000));
        // It is written in the new form.
        let json = serde_json::to_string(&mark).unwrap();
        assert!(
            !json.contains("more_lost") && json.contains("holes"),
            "{json}"
        );
    }

    #[test]
    fn keys_wait_for_a_quiet_moment_and_nameless_pages_are_not_read_too_often() {
        let now = Instant::now();
        let mut chat = Chat::default();
        assert!(!chat.wants_reread(now));

        // A key we wait for came just now: not yet, a moment later yes.
        chat.keys.insert("KeyA".into());
        chat.keys_at = Some(now);
        assert!(!chat.wants_reread(now));
        assert!(chat.wants_reread(now + KEY_SETTLE));
        assert_eq!(chat.keys_settle_at(), Some(now + KEY_SETTLE));

        // Keys that keep coming do not hold it off for ever.
        chat.keys_since = Some(now);
        chat.keys_at = Some(now + KEY_SETTLE_MAX);
        assert_eq!(chat.keys_settle_at(), Some(now + KEY_SETTLE_MAX));

        // A key we cannot place counts only when the nameless pages were
        // not read again a short while ago.
        let mut chat = Chat {
            unknown_key: true,
            keys_at: Some(now),
            ..Chat::default()
        };
        chat.unnamed_read(false);
        assert!(!chat.wants_reread(now + KEY_SETTLE));
        chat.mark.nameless.at_ms -= UNNAMED_EVERY.as_millis() as i64;
        assert!(chat.wants_reread(now + KEY_SETTLE));
        chat.unnamed_read(false);
        chat.unnamed_may_come();
        assert!(chat.wants_reread(now + KEY_SETTLE));

        // Reading that is under way goes on.
        let chat = Chat {
            reread: Some(Reread::default()),
            ..Chat::default()
        };
        assert!(chat.wants_reread(now));
    }

    #[test]
    fn nameless_pages_wait_longer_each_time_they_are_read_in_vain() {
        const HOUR_MS: i64 = 3_600_000;
        /// Lets time go by: the last reading was this much longer ago.
        fn later(chat: &mut Chat, ms: i64) {
            chat.mark.nameless.at_ms -= ms;
        }
        let mut chat = Chat {
            unknown_key: true,
            ..Chat::default()
        };
        assert!(chat.unnamed_due(), "never read again yet");
        for hours in [1, 2, 4, 8, 16, 24, 24] {
            chat.unnamed_read(false);
            later(&mut chat, hours * HOUR_MS - 60_000);
            assert!(!chat.unnamed_due(), "{hours}");
            later(&mut chat, 60_000);
            assert!(chat.unnamed_due(), "{hours}");
        }

        // The wait goes on after a new start of the app.
        chat.unnamed_read(false);
        let json = serde_json::to_string(&chat.mark).unwrap();
        let mut again = Chat::with_mark(RoomMark::parse(Some(json), MAX_NAMED_KEYS));
        again.unknown_key = true;
        later(&mut again, 23 * HOUR_MS);
        assert!(!again.unnamed_due());
        later(&mut again, HOUR_MS);
        assert!(again.unnamed_due());

        // Some of them could be read: back to one hour.
        again.unnamed_read(true);
        assert_eq!(again.mark.nameless.wait(), UNNAMED_EVERY);
        // The key backup was asked: at once.
        again.unnamed_read(false);
        again.unnamed_may_come();
        assert!(again.unnamed_due());
        let json = serde_json::to_string(&again.mark).unwrap();
        assert!(!json.contains("nameless"), "{json}");
    }

    #[test]
    fn a_new_message_gets_a_name_also_when_old_ones_took_them_all() {
        let mut mark = RoomMark::default();
        let old = lost(&[("KeyA", 1_000), ("KeyB", 2_000), ("KeyC", 3_000)]);
        mark.note(Some("t5"), 100, None, &old, 2);
        assert_eq!((mark.named(), mark.has_unnamed()), (2, true));
        mark.note(None, 0, None, &lost(&[("NewKey", 9_000)]), 2 + SPARE_NAMES);
        assert!(mark.names("NewKey"));
    }

    #[test]
    fn the_time_left_follows_the_clock_but_never_grows() {
        let read = Nameless {
            at_ms: 1_000_000_000,
            in_vain: 2,
        };
        assert_eq!(read.wait(), UNNAMED_EVERY * 2);
        assert_eq!(read.left(1_000_000_000), UNNAMED_EVERY * 2);
        assert_eq!(read.left(1_000_000_000 + 3_600_000), UNNAMED_EVERY);
        assert_eq!(read.left(1_000_000_000 + 9_000_000), Duration::ZERO);
        // The clock was set back.
        assert_eq!(read.left(999_999_999), Duration::ZERO);
        assert_eq!(Nameless::default().left(5), Duration::ZERO);
    }

    #[test]
    fn only_messages_without_a_name_count_as_gained() {
        // Room for one name: KeyA has it, the other two messages have none.
        let mut mark = RoomMark::default();
        let all = lost(&[("KeyA", 1_000), ("KeyB", 2_000), ("KeyC", 3_000)]);
        mark.note(Some("t5"), 100, None, &all, 1);
        let page = &mark.holes[0];
        assert_eq!((page.lost.len(), page.more.n), (1, 2));
        assert!(!page.nameless_gained(&all));
        assert!(!page.nameless_gained(&all[1..]), "only KeyA came");
        assert!(page.nameless_gained(&all[..2]), "KeyC came");
        assert!(page.nameless_gained(&[]));

        // The same for the newest messages, which are read from now back.
        let mut mark = RoomMark::default();
        mark.note(None, 0, None, &all, 1);
        let came: BTreeSet<String> = ["KeyA".to_owned()].into();
        let walk = |still: &[(String, i64)]| Walk {
            still: still.to_vec(),
            ..Walk::plan(&mark.holes[0], false, &came, true).unwrap()
        };
        assert!(!walk(&all).nameless_gained());
        assert!(!walk(&all[1..]).nameless_gained());
        assert!(walk(&all[1..2]).nameless_gained());
        // A page with no nameless message can gain none.
        let mut mark = RoomMark::default();
        mark.note(Some("t6"), 100, None, &all[..1], 1);
        assert!(!mark.holes[0].nameless_gained(&[]));
    }

    fn key_batch(n: usize) -> KeyBatch {
        let room: OwnedRoomId = "!chat:wren.test".try_into().unwrap();
        Some(vec![(room, format!("Key{n}"))])
    }

    #[tokio::test]
    async fn no_key_is_missed_while_the_reader_is_busy() {
        // The way the library gives them: it holds ten batches, no more.
        let (library, updates) = tokio::sync::broadcast::channel::<usize>(10);
        let batches = futures::stream::unfold(updates, |mut updates| async move {
            match updates.recv().await {
                Ok(n) => Some((key_batch(n), updates)),
                Err(RecvError::Lagged(_)) => Some((None, updates)),
                Err(RecvError::Closed) => None,
            }
        });
        let mut keys = held(batches, KEY_QUEUE);
        // 500 batches come and nobody reads the stream.
        for n in 0..500 {
            library.send(n).unwrap();
            if n % 5 == 4 {
                tokio::task::yield_now().await;
            }
        }
        for n in 0..500 {
            assert_eq!(keys.next().await, Some(key_batch(n)));
        }
    }

    #[tokio::test]
    async fn more_keys_than_can_be_held_are_said_to_be_missed_once() {
        let (tx, rx) = futures::channel::mpsc::unbounded();
        let mut keys = held(rx, 3);
        for n in 0..8 {
            tx.unbounded_send(key_batch(n)).unwrap();
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
        for n in 0..3 {
            assert_eq!(keys.next().await, Some(key_batch(n)));
        }
        assert_eq!(keys.next().await, Some(None), "some did not fit");
        // After that it goes on as usual.
        tx.unbounded_send(key_batch(9)).unwrap();
        assert_eq!(keys.next().await, Some(key_batch(9)));
        drop(tx);
        assert_eq!(keys.next().await, None);
        assert_eq!(keys.next().await, None, "the reader asks again");
    }

    #[tokio::test]
    async fn listening_for_keys_ends_when_nobody_wants_them() {
        let (tx, rx) = futures::channel::mpsc::unbounded::<KeyBatch>();
        let keys = held(rx, 3);
        assert!(!tx.is_closed());
        drop(keys);
        tokio::time::timeout(Duration::from_secs(5), async {
            while !tx.is_closed() {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("the task ended");
    }

    #[test]
    fn keys_that_came_stay_in_the_mark_until_their_pages_are_read() {
        let keys = |names: &[&str]| -> BTreeSet<String> {
            names.iter().map(|name| (*name).to_owned()).collect()
        };
        let mut chat = Chat::default();
        chat.mark.note(
            Some("t5"),
            100,
            None,
            &lost(&[("KeyA", 1_000), ("KeyB", 2_000)]),
            MAX_NAMED_KEYS,
        );
        assert!(!chat.remember_keys(), "no key came: nothing to write");

        // A key came: it is written down at once.
        chat.keys.insert("KeyA".into());
        assert!(chat.remember_keys());
        assert_eq!(chat.mark.came.keys, keys(&["KeyA"]));
        assert!(!chat.remember_keys(), "written once");
        let json = serde_json::to_string(&chat.mark).unwrap();
        assert_eq!(RoomMark::parse(Some(json), MAX_NAMED_KEYS), chat.mark);

        // Its page is being read again: the key stays in the mark.
        chat.reread = Some(Reread {
            came: Came {
                keys: std::mem::take(&mut chat.keys),
                ..Came::default()
            },
            ..Reread::default()
        });
        assert!(!chat.remember_keys());
        assert_eq!(chat.mark.came.keys, keys(&["KeyA"]));

        // Another key comes in the meantime, and one we cannot place.
        chat.keys.insert("KeyB".into());
        chat.unknown_key = true;
        assert!(chat.remember_keys());
        assert_eq!(chat.mark.came.keys, keys(&["KeyA", "KeyB"]));
        assert!(chat.mark.came.unknown);

        // The pages for the first key are read: only the rest is kept.
        chat.reread = None;
        assert!(chat.remember_keys());
        assert_eq!(chat.mark.came.keys, keys(&["KeyB"]));

        // All read: the mark holds no key, and says nothing about keys.
        chat.keys.clear();
        chat.unknown_key = false;
        assert!(chat.remember_keys());
        assert!(chat.mark.came.is_none());
        let json = serde_json::to_string(&chat.mark).unwrap();
        assert!(!json.contains("came"), "{json}");
    }

    #[test]
    fn keys_that_came_before_the_app_was_closed_are_read_for_at_the_next_start() {
        let mut mark = RoomMark::default();
        mark.note(
            Some("t5"),
            100,
            None,
            &lost(&[("KeyA", 1_000)]),
            MAX_NAMED_KEYS,
        );

        // Nothing came: the next start reads no page again.
        let json = serde_json::to_string(&mark).unwrap();
        let chat = Chat::with_mark(RoomMark::parse(Some(json), MAX_NAMED_KEYS));
        let now = Instant::now();
        assert!(chat.catch_up.is_some(), "every chat is looked at once");
        assert!(!chat.wants_reread(now + KEY_SETTLE_MAX));

        // A key came, and the app was closed before its page was read.
        mark.came.keys.insert("KeyA".into());
        mark.came.unknown = true;
        let json = serde_json::to_string(&mark).unwrap();
        let chat = Chat::with_mark(RoomMark::parse(Some(json), MAX_NAMED_KEYS));
        let now = Instant::now();
        assert!(chat.keys.contains("KeyA"));
        assert!(chat.unknown_key);
        assert!(chat.wants_reread(now + KEY_SETTLE));
        // The mark still holds it, until the page is read.
        assert_eq!(chat.mark, mark);

        // And when we did not see which keys came.
        mark.came = Came {
            all: true,
            ..Came::default()
        };
        let chat = Chat::with_mark(mark);
        assert!(chat.all_keys);
        assert!(chat.wants_reread(Instant::now() + KEY_SETTLE));
    }

    #[test]
    fn the_walk_for_the_newest_messages_goes_only_as_far_as_the_keys_that_came() {
        let mut mark = RoomMark::default();
        // An old message whose key never came, and a new one.
        mark.note(
            None,
            0,
            None,
            &lost(&[("OldKey", 1_000), ("NewKey", 9_000), ("", 500)]),
            MAX_NAMED_KEYS,
        );
        let hole = &mark.holes[0];
        let came: BTreeSet<String> = ["NewKey".to_owned()].into();

        // Only the new key came: back to its message, no further.
        let walk = Walk::plan(hole, false, &came, false).unwrap();
        assert_eq!(walk.until_ms, 9_000);
        assert_eq!(walk.names.len(), 1);
        assert_eq!(walk.more_before.n, 0);

        // Also for the nameless ones: back to the oldest of those.
        let walk = Walk::plan(hole, false, &came, true).unwrap();
        assert_eq!(walk.until_ms, 500);
        assert_eq!(walk.more_before.n, 1);

        // Any key may have come: everything.
        let walk = Walk::plan(hole, true, &BTreeSet::new(), true).unwrap();
        assert_eq!(walk.until_ms, 500);
        assert_eq!(walk.names.len(), 2);

        // A key that is not in this hole: no walk.
        let other: BTreeSet<String> = ["Elsewhere".to_owned()].into();
        assert!(Walk::plan(hole, false, &other, false).is_none());
    }

    #[test]
    fn only_a_no_from_the_server_makes_us_ask_whether_we_are_still_in_the_room() {
        assert!(says_no(&WrenError::Forbidden {
            details: "not in room".into()
        }));
        assert!(says_no(&WrenError::NotFound {
            what: "the room".into()
        }));
        assert!(!says_no(&WrenError::Network {
            details: "offline".into()
        }));
        assert!(!says_no(&WrenError::RateLimited));
        assert!(!says_no(&WrenError::Timeout));
    }

    #[test]
    fn names_are_read_from_member_events() {
        let state: Vec<Raw<AnyStateEvent>> = [
            serde_json::json!({
                "type": "m.room.member", "state_key": "@aina:wren.test",
                "content": { "membership": "join", "displayname": " Aina Rahman " },
            }),
            serde_json::json!({
                "type": "m.room.member", "state_key": "@wei:wren.test",
                "content": { "membership": "join" },
            }),
            serde_json::json!({
                "type": "m.room.name", "state_key": "", "content": { "name": "launch" },
            }),
        ]
        .iter()
        .map(|v| Raw::new(v).unwrap().cast_unchecked())
        .collect();
        let names = names_in(&state);
        assert_eq!(names.len(), 1);
        assert_eq!(names["@aina:wren.test"], "Aina Rahman");
    }

    #[test]
    fn a_chat_that_fails_waits_longer_each_time() {
        assert_eq!(next_wait(1), FIRST_WAIT);
        assert_eq!(next_wait(2), FIRST_WAIT * 2);
        assert_eq!(next_wait(3), FIRST_WAIT * 4);
        assert_eq!(next_wait(40), MAX_WAIT);
    }
}
