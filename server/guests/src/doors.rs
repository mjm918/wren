//! The doors: one for each guest link that is in use right now.
//!
//! A door belongs to one meeting (one room on the call server). The Wren
//! apps in that meeting keep it alive by asking about it over and over.
//! Guests knock; somebody in the meeting lets them in or says no.
//!
//! Only a guest who is let in right now may be in a call. Whoever else shows
//! up there as a guest is taken off the call server (see `App::keep_tidy`).
//!
//! Everything is in memory only. After a restart the apps in a meeting put
//! their doors back within seconds, the guests have to ask again, and nothing
//! about past meetings is kept.

use std::{
    collections::HashMap,
    sync::Arc,
    time::{Duration, Instant},
};

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::sync::{watch, Semaphore};

/// A door counts as open only while an app in the meeting was heard from
/// this recently. (The apps ask at least every 25 seconds.)
const HOST_NEAR: Duration = Duration::from_secs(40);
/// When no app was heard from for this long, the team has left the meeting
/// and the guests have to leave too.
const HOST_GONE: Duration = Duration::from_secs(90);
/// After this the door itself is forgotten.
const DOOR_FORGOTTEN: Duration = Duration::from_secs(180);
/// A guest who is waiting has a page that keeps asking. Without it, they left.
const WAITING_GONE: Duration = Duration::from_secs(40);
/// A guest who was let in may lose the connection for a while.
const IN_GONE: Duration = Duration::from_secs(600);
/// How long a page can still read that it was refused, or that it is over.
const ANSWER_KEPT: Duration = Duration::from_secs(120);

/// So that nobody can fill the screen of a meeting with knocks, or take all
/// the places at the door. (A whole office can share one address.)
const MAX_WAITING: usize = 30;
const MAX_WAITING_PER_VISITOR: usize = 8;
const MAX_KNOCKS_PER_VISITOR: usize = 24;
const KNOCKS_COUNTED: Duration = Duration::from_secs(600);
/// A page asks one question at a time. A little room for a reload.
const MAX_QUESTIONS: usize = 3;
const MAX_GUESTS: usize = 50;
const MAX_DOORS_PER_ROOM: usize = 4;
const MAX_NAME: usize = 40;

/// How the call server tells guests from teammates.
pub const GUEST_PREFIX: &str = "guest:";

pub fn guest_identity(id: &str) -> String {
    format!("{GUEST_PREFIX}{id}")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// No such door, or it is closed, or it is another meeting's.
    NotFound,
    /// Too many people are at the door, or this one asks too often.
    Full,
    /// Something in the request is not usable.
    Bad,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum GuestState {
    Waiting,
    In,
    /// Somebody in the meeting said no.
    Refused,
    /// Was in, and was taken out.
    Removed,
    /// The meeting ended, or the link was turned off while waiting.
    Over,
}

impl GuestState {
    fn open(self) -> bool {
        matches!(self, Self::Waiting | Self::In)
    }
}

/// The key of the call, locked with the secret that is in the guest link
/// after the "#". This service never sees that secret, so it cannot open it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LockedKey {
    pub locked: String,
    /// When the key was made. The newest one counts.
    pub made: u64,
}

struct Guest {
    id: String,
    secret: String,
    name: String,
    state: GuestState,
    /// Goes up when something changed that this guest's page must know.
    rev: u64,
    seen: Instant,
    /// Where they knocked from.
    visitor: String,
    /// How many questions their page may have open at once.
    questions: Arc<Semaphore>,
}

struct Door {
    room: String,
    open: bool,
    key: Option<LockedKey>,
    guests: Vec<Guest>,
    rev: u64,
    host_seen: Instant,
    changed: watch::Sender<u64>,
    /// Who knocked lately: from where, and when.
    knocks: Vec<(String, Instant)>,
}

impl Door {
    fn is_open(&self, now: Instant) -> bool {
        self.open && now.duration_since(self.host_seen) < HOST_NEAR
    }

    /// Something changed for the apps in the meeting.
    fn bump(&mut self) -> u64 {
        self.rev += 1;
        self.changed.send_replace(self.rev);
        self.rev
    }

    fn set_state(&mut self, at: usize, state: GuestState, now: Instant) {
        let rev = self.bump();
        let guest = &mut self.guests[at];
        guest.state = state;
        guest.rev = rev;
        if !state.open() {
            guest.seen = now;
        }
    }
}

/// What the apps in the meeting see.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct HostView {
    pub rev: u64,
    pub open: bool,
    pub has_key: bool,
    pub waiting: Vec<Person>,
    pub guests: Vec<Person>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Person {
    pub id: String,
    pub name: String,
}

/// What a guest's page sees.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct GuestView {
    pub rev: u64,
    pub state: GuestState,
    /// Only for guests who were let in.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub key: Option<LockedKey>,
}

/// What a pass for the call server is made from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Seat {
    pub room: String,
    pub identity: String,
    pub name: String,
}

/// A guest who has to be taken off the call server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Eviction {
    pub room: String,
    pub identity: String,
}

#[derive(Default)]
pub struct Doors {
    doors: HashMap<String, Door>,
    /// Which door a guest is at.
    guest_door: HashMap<String, String>,
}

impl Doors {
    fn host_door(&mut self, link: &str, room: &str, now: Instant) -> Result<&mut Door, Refusal> {
        let door = self.doors.get_mut(link).filter(|d| d.room == room).ok_or(Refusal::NotFound)?;
        door.host_seen = now;
        Ok(door)
    }

    // ------------------------------------------------- the apps in a meeting

    /// Makes the door of a link, or opens or closes it.
    pub fn put(&mut self, link: &str, room: &str, open: bool, now: Instant) -> Result<HostView, Refusal> {
        if !belongs(link, room) {
            return Err(Refusal::Bad);
        }
        if !self.doors.contains_key(link) {
            let full = |doors: &HashMap<String, Door>| doors.values().filter(|d| d.room == room).count() >= MAX_DOORS_PER_ROOM;
            if full(&self.doors) {
                // Links that were turned off make room, unless a guest is in by them.
                self.doors.retain(|_, d| d.room != room || d.open || d.guests.iter().any(|g| g.state == GuestState::In));
            }
            if full(&self.doors) {
                return Err(Refusal::Full);
            }
            // The app makes a new link only when the old one is off and no guest
            // is in the call. One who lost the connection does not come back by
            // the old link.
            for old in self.doors.values_mut().filter(|d| d.room == room && !d.open) {
                end_door(old, now);
            }
            let door = Door { room: room.to_owned(), open, key: None, guests: Vec::new(), rev: 1, host_seen: now, changed: watch::Sender::new(1), knocks: Vec::new() };
            self.doors.insert(link.to_owned(), door);
        }
        let door = self.host_door(link, room, now)?;
        if door.open != open {
            door.open = open;
            door.bump();
        }
        if !open {
            // Nobody new. People who are already in stay.
            for at in 0..door.guests.len() {
                if door.guests[at].state == GuestState::Waiting {
                    door.set_state(at, GuestState::Over, now);
                }
            }
        }
        Ok(host_view(door))
    }

    pub fn set_key(&mut self, link: &str, room: &str, key: LockedKey, now: Instant) -> Result<(), Refusal> {
        if key.locked.is_empty() || key.locked.len() > 1024 {
            return Err(Refusal::Bad);
        }
        let door = self.host_door(link, room, now)?;
        // Every app in the meeting sends the key. The same key locked twice
        // looks different, so only a newer one counts as a change.
        if door.key.as_ref().is_some_and(|k| k.made >= key.made) {
            return Ok(());
        }
        door.key = Some(key);
        let rev = door.bump();
        for guest in door.guests.iter_mut().filter(|g| g.state == GuestState::In) {
            guest.rev = rev;
        }
        Ok(())
    }

    pub fn host_view(&mut self, link: &str, room: &str, now: Instant) -> Result<(HostView, watch::Receiver<u64>), Refusal> {
        let door = self.host_door(link, room, now)?;
        Ok((host_view(door), door.changed.subscribe()))
    }

    pub fn let_in(&mut self, link: &str, room: &str, guest: &str, now: Instant) -> Result<HostView, Refusal> {
        let door = self.host_door(link, room, now)?;
        let at = door.guests.iter().position(|g| g.id == guest).ok_or(Refusal::NotFound)?;
        match door.guests[at].state {
            GuestState::In => {}
            GuestState::Waiting => {
                if door.guests.iter().filter(|g| g.state == GuestState::In).count() >= MAX_GUESTS {
                    return Err(Refusal::Full);
                }
                door.set_state(at, GuestState::In, now);
            }
            // Someone else in the meeting was first, or the guest left.
            _ => return Err(Refusal::NotFound),
        }
        Ok(host_view(door))
    }

    /// Says no to somebody who waits, or takes out somebody who is in.
    /// The eviction is given back even for a guest this service no longer
    /// knows, so a person can always be taken out of the call. None means that
    /// they never were in it.
    pub fn send_away(&mut self, link: &str, room: &str, guest: &str, now: Instant) -> Result<Option<Eviction>, Refusal> {
        self.host_door(link, room, now)?;
        // They may have come in by another link of this meeting.
        let theirs = self.guest_door.get(guest).filter(|l| self.doors.get(*l).is_some_and(|d| d.room == room));
        let by = theirs.cloned().unwrap_or_else(|| link.to_owned());
        let door = self.doors.get_mut(&by).ok_or(Refusal::NotFound)?;
        let at = door.guests.iter().position(|g| g.id == guest);
        let never_in = at.is_some_and(|at| matches!(door.guests[at].state, GuestState::Waiting | GuestState::Refused));
        if let Some(at) = at {
            match door.guests[at].state {
                GuestState::Waiting => door.set_state(at, GuestState::Refused, now),
                GuestState::In => door.set_state(at, GuestState::Removed, now),
                _ => {}
            }
        }
        Ok((!never_in).then(|| Eviction { room: room.to_owned(), identity: guest_identity(guest) }))
    }

    /// The last person of the team left: the meeting is over for the guests.
    pub fn end(&mut self, link: &str, room: &str, now: Instant) -> Result<Vec<Eviction>, Refusal> {
        let door = self.host_door(link, room, now)?;
        door.open = false;
        Ok(end_door(door, now))
    }

    // ------------------------------------------------------------- the guests

    pub fn is_open(&self, link: &str, now: Instant) -> bool {
        self.doors.get(link).is_some_and(|d| d.is_open(now))
    }

    /// Gives back the guest's id and the secret their page proves itself with.
    /// `visitor` is where they come from.
    pub fn knock(&mut self, link: &str, name: &str, visitor: &str, now: Instant) -> Result<(String, String), Refusal> {
        let name = clean_name(name).ok_or(Refusal::Bad)?;
        let door = self.doors.get_mut(link).filter(|d| d.is_open(now)).ok_or(Refusal::NotFound)?;
        let waiting = |from: Option<&str>| door.guests.iter().filter(|g| g.state == GuestState::Waiting && from.is_none_or(|f| g.visitor == f)).count();
        if waiting(None) >= MAX_WAITING || waiting(Some(visitor)) >= MAX_WAITING_PER_VISITOR {
            return Err(Refusal::Full);
        }
        door.knocks.retain(|(_, at)| now.duration_since(*at) < KNOCKS_COUNTED);
        if door.knocks.iter().filter(|(from, _)| from == visitor).count() >= MAX_KNOCKS_PER_VISITOR {
            return Err(Refusal::Full);
        }
        door.knocks.push((visitor.to_owned(), now));
        let (id, secret) = (random_id(12), random_id(32));
        let rev = door.bump();
        door.guests.push(Guest { id: id.clone(), secret: secret.clone(), name, state: GuestState::Waiting, rev, seen: now, visitor: visitor.to_owned(), questions: Arc::new(Semaphore::new(MAX_QUESTIONS)) });
        self.guest_door.insert(id.clone(), link.to_owned());
        Ok((id, secret))
    }

    fn guest(&mut self, id: &str, secret: &str) -> Result<(&mut Door, usize), Refusal> {
        let link = self.guest_door.get(id).ok_or(Refusal::NotFound)?;
        let door = self.doors.get_mut(link).ok_or(Refusal::NotFound)?;
        let at = door.guests.iter().position(|g| g.id == id && same(&g.secret, secret)).ok_or(Refusal::NotFound)?;
        Ok((door, at))
    }

    pub fn guest_view(&mut self, id: &str, secret: &str, now: Instant) -> Result<(GuestView, watch::Receiver<u64>), Refusal> {
        let (door, at) = self.guest(id, secret)?;
        if door.guests[at].state.open() {
            door.guests[at].seen = now;
        }
        let guest = &door.guests[at];
        let key = door.key.clone().filter(|_| guest.state == GuestState::In);
        Ok((GuestView { rev: guest.rev, state: guest.state, key }, door.changed.subscribe()))
    }

    /// What a guest's page has to hold while it has a question open.
    pub fn questions(&mut self, id: &str, secret: &str) -> Result<Arc<Semaphore>, Refusal> {
        let (door, at) = self.guest(id, secret)?;
        Ok(door.guests[at].questions.clone())
    }

    /// The seat of a guest who was let in.
    pub fn seat(&mut self, id: &str, secret: &str, now: Instant) -> Result<Seat, Refusal> {
        let (door, at) = self.guest(id, secret)?;
        let guest = &mut door.guests[at];
        if guest.state != GuestState::In {
            return Err(Refusal::NotFound);
        }
        guest.seen = now;
        Ok(Seat { room: door.room.clone(), identity: guest_identity(id), name: guest.name.clone() })
    }

    /// The guest closed the page or pressed Leave.
    pub fn leave(&mut self, id: &str, secret: &str) -> Result<(), Refusal> {
        let (door, at) = self.guest(id, secret)?;
        door.guests.remove(at);
        door.bump();
        self.guest_door.remove(id);
        Ok(())
    }

    // -------------------------------------------------------------- clean-up

    /// Whether somebody may be in this call as a guest right now.
    pub fn is_in(&self, room: &str, identity: &str) -> bool {
        let Some(id) = identity.strip_prefix(GUEST_PREFIX) else { return false };
        let door = self.guest_door.get(id).and_then(|link| self.doors.get(link));
        door.is_some_and(|d| d.room == room && d.guests.iter().any(|g| g.id == id && g.state == GuestState::In))
    }

    /// Forgets who is gone.
    pub fn sweep(&mut self, now: Instant) {
        for door in self.doors.values_mut() {
            if now.duration_since(door.host_seen) > HOST_GONE {
                end_door(door, now);
            }
            let before = door.guests.len();
            door.guests.retain(|g| {
                let quiet = now.duration_since(g.seen);
                quiet
                    < match g.state {
                        GuestState::Waiting => WAITING_GONE,
                        GuestState::In => IN_GONE,
                        _ => ANSWER_KEPT,
                    }
            });
            if door.guests.len() != before {
                door.bump();
            }
        }
        self.doors.retain(|_, d| now.duration_since(d.host_seen) < DOOR_FORGOTTEN);
        let doors = &self.doors;
        self.guest_door.retain(|id, link| doors.get(link).is_some_and(|d| d.guests.iter().any(|g| &g.id == id)));
    }
}

fn end_door(door: &mut Door, now: Instant) -> Vec<Eviction> {
    let mut evictions = Vec::new();
    for at in 0..door.guests.len() {
        let state = door.guests[at].state;
        if state == GuestState::In {
            evictions.push(Eviction { room: door.room.clone(), identity: guest_identity(&door.guests[at].id) });
        }
        if state.open() {
            door.set_state(at, GuestState::Over, now);
        }
    }
    evictions
}

fn host_view(door: &Door) -> HostView {
    let of = |state: GuestState| {
        door.guests.iter().filter(|g| g.state == state).map(|g| Person { id: g.id.clone(), name: g.name.clone() }).collect()
    };
    HostView { rev: door.rev, open: door.open, has_key: door.key.is_some(), waiting: of(GuestState::Waiting), guests: of(GuestState::In) }
}

/// The id of a link says which meeting it is for: 16 random bytes, then 8
/// bytes of a hash of those and the room. The whole team can read the ids of
/// its meetings' links. This way nobody can put such a link's door in front of
/// a call of their own. The app makes them (GuestLink.fresh in guest_link.dart).
pub fn link_id(random: &[u8; 16], room: &str) -> String {
    let hash = Sha256::new().chain_update("wren-guest-door:1:").chain_update(random).chain_update(room).finalize();
    URL_SAFE_NO_PAD.encode([&random[..], &hash[..8]].concat())
}

fn belongs(link: &str, room: &str) -> bool {
    let bytes = URL_SAFE_NO_PAD.decode(link).ok().filter(|b| b.len() == 24);
    bytes.and_then(|b| b[..16].try_into().ok()).is_some_and(|random: [u8; 16]| link_id(&random, room) == link)
}

/// A name people can trust to look at: one line, not too long, and without
/// the invisible characters that can turn text around or hide part of it.
pub fn clean_name(name: &str) -> Option<String> {
    let kept: String = name.chars().take(400).map(|c| if c.is_whitespace() { ' ' } else { c }).filter(|c| !c.is_control() && !invisible(*c)).collect();
    let words = kept.split(' ').filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ");
    let short: String = words.chars().take(MAX_NAME).collect();
    let short = short.trim_end().to_owned();
    (!short.is_empty()).then_some(short)
}

fn invisible(c: char) -> bool {
    matches!(c,
        '\u{00AD}' | '\u{034F}' | '\u{061C}' | '\u{115F}' | '\u{1160}' | '\u{17B4}' | '\u{17B5}' | '\u{180B}'..='\u{180F}'
        | '\u{200B}' | '\u{200E}' | '\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2060}'..='\u{206F}' | '\u{3164}' | '\u{FEFF}' | '\u{FFA0}'
        | '\u{FFF0}'..='\u{FFFB}' | '\u{1D173}'..='\u{1D17A}' | '\u{E0000}'..='\u{E0FFF}')
}

pub fn random_id(bytes: usize) -> String {
    let mut buf = vec![0u8; bytes];
    getrandom::fill(&mut buf).expect("the system gives random numbers");
    URL_SAFE_NO_PAD.encode(buf)
}

/// Compares two secrets without telling, by the time it takes, how much of
/// them is the same.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |d, (x, y)| d | (x ^ y)) == 0
}

#[cfg(test)]
mod tests {
    use super::*;

    const ROOM: &str = "room-1";
    /// Made for ROOM. The same sample is in app/test/features/guest_link_test.dart.
    const LINK: &str = "AAECAwQFBgcICQoLDA0OD8NhL8qwTn2L";
    const HOME: &str = "198.51.100.7";

    fn key(made: u64) -> LockedKey {
        LockedKey { locked: format!("locked-{made}"), made }
    }

    fn open(now: Instant) -> Doors {
        let mut d = Doors::default();
        d.put(LINK, ROOM, true, now).unwrap();
        d
    }

    #[test]
    fn a_guest_waits_until_someone_lets_them_in() {
        let now = Instant::now();
        let mut d = open(now);
        d.set_key(LINK, ROOM, key(1), now).unwrap();
        let (id, secret) = d.knock(LINK, "  Sam   Lee ", HOME, now).unwrap();
        let (view, _) = d.guest_view(&id, &secret, now).unwrap();
        assert_eq!((view.state, view.key), (GuestState::Waiting, None), "a waiting guest does not get the key");
        assert_eq!(d.seat(&id, &secret, now), Err(Refusal::NotFound), "and no seat");

        let host = d.let_in(LINK, ROOM, &id, now).unwrap();
        assert!(host.waiting.is_empty());
        assert_eq!(host.guests[0].name, "Sam Lee");
        let (view, _) = d.guest_view(&id, &secret, now).unwrap();
        assert_eq!((view.state, view.key), (GuestState::In, Some(key(1))));
        let seat = d.seat(&id, &secret, now).unwrap();
        assert_eq!(seat, Seat { room: ROOM.into(), identity: format!("guest:{id}"), name: "Sam Lee".into() });
    }

    #[test]
    fn the_secret_is_needed_to_look_or_sit() {
        let now = Instant::now();
        let mut d = open(now);
        let (id, _) = d.knock(LINK, "Sam", HOME, now).unwrap();
        d.let_in(LINK, ROOM, &id, now).unwrap();
        assert_eq!(d.guest_view(&id, "wrong", now).err(), Some(Refusal::NotFound));
        assert_eq!(d.seat(&id, "", now), Err(Refusal::NotFound));
        assert_eq!(d.leave(&id, "wrong"), Err(Refusal::NotFound));
    }

    #[test]
    fn taking_out_works_whichever_link_they_came_by() {
        let now = Instant::now();
        let mut d = open(now);
        let (id, secret) = d.knock(LINK, "Sam", HOME, now).unwrap();
        d.let_in(LINK, ROOM, &id, now).unwrap();

        // Two teammates made a link at the same moment: both doors are open.
        let other = link_id(&[7; 16], ROOM);
        d.put(&other, ROOM, true, now).unwrap();
        assert!(d.is_in(ROOM, &format!("guest:{id}")), "an open link keeps its guests");
        let out = d.send_away(&other, ROOM, &id, now).unwrap();
        assert_eq!(out, Some(Eviction { room: ROOM.into(), identity: format!("guest:{id}") }));
        assert!(!d.is_in(ROOM, &format!("guest:{id}")));
        assert_eq!(d.seat(&id, &secret, now), Err(Refusal::NotFound), "and they do not get back in");
        assert_eq!(d.guest_view(&id, &secret, now).unwrap().0.state, GuestState::Removed);

        // Another meeting cannot do that to them.
        let (id, _) = d.knock(LINK, "Ann", HOME, now).unwrap();
        d.let_in(LINK, ROOM, &id, now).unwrap();
        let far = link_id(&[8; 16], "room-2");
        d.put(&far, "room-2", true, now).unwrap();
        d.send_away(&far, "room-2", &id, now).unwrap();
        assert!(d.is_in(ROOM, &format!("guest:{id}")));
    }

    #[test]
    fn a_new_link_ends_the_one_that_was_turned_off() {
        let now = Instant::now();
        let mut d = open(now);
        let (id, secret) = d.knock(LINK, "Sam", HOME, now).unwrap();
        d.let_in(LINK, ROOM, &id, now).unwrap();
        d.put(LINK, ROOM, false, now).unwrap();
        assert!(d.seat(&id, &secret, now).is_ok(), "turned off: who is in stays");
        d.put(&link_id(&[7; 16], ROOM), ROOM, true, now).unwrap();
        assert_eq!(d.seat(&id, &secret, now), Err(Refusal::NotFound), "replaced: the old link is over");
    }

    #[test]
    fn another_meeting_cannot_touch_the_door() {
        let now = Instant::now();
        let mut d = open(now);
        let (id, _) = d.knock(LINK, "Sam", HOME, now).unwrap();
        assert_eq!(d.put(LINK, "room-2", true, now).err(), Some(Refusal::Bad));
        let mut later = Doors::default();
        assert_eq!(later.put(LINK, "room-2", true, now).err(), Some(Refusal::Bad), "also when the door is not there yet");
        assert_eq!(d.host_view(LINK, "room-2", now).err(), Some(Refusal::NotFound));
        assert_eq!(d.let_in(LINK, "room-2", &id, now).err(), Some(Refusal::NotFound));
        assert_eq!(d.send_away(LINK, "room-2", &id, now).err(), Some(Refusal::NotFound));
        assert_eq!(d.set_key(LINK, "room-2", key(9), now), Err(Refusal::NotFound));
        assert_eq!(d.end(LINK, "room-2", now), Err(Refusal::NotFound));
    }

    #[test]
    fn saying_no_and_taking_out() {
        let now = Instant::now();
        let mut d = open(now);
        let (a, a_secret) = d.knock(LINK, "Ann", HOME, now).unwrap();
        let (b, b_secret) = d.knock(LINK, "Bob", HOME, now).unwrap();
        let none = d.send_away(LINK, ROOM, &a, now).unwrap();
        assert_eq!(none, None, "someone who waits is not on the call server");
        assert_eq!(d.send_away(LINK, ROOM, &a, now), Ok(None), "two people can say no");
        assert_eq!(d.guest_view(&a, &a_secret, now).unwrap().0.state, GuestState::Refused);
        assert_eq!(d.let_in(LINK, ROOM, &a, now).err(), Some(Refusal::NotFound), "no is no");

        d.set_key(LINK, ROOM, key(1), now).unwrap();
        d.let_in(LINK, ROOM, &b, now).unwrap();
        assert!(d.is_in(ROOM, &guest_identity(&b)));
        assert!(!d.is_in("room-2", &guest_identity(&b)), "only in this one call");
        let out = d.send_away(LINK, ROOM, &b, now).unwrap();
        assert!(d.host_view(LINK, ROOM, now).unwrap().0.guests.is_empty());
        assert_eq!(out, Some(Eviction { room: ROOM.into(), identity: format!("guest:{b}") }));
        let (view, _) = d.guest_view(&b, &b_secret, now).unwrap();
        assert_eq!((view.state, view.key), (GuestState::Removed, None));
        assert_eq!(d.seat(&b, &b_secret, now), Err(Refusal::NotFound), "and gets no new pass");
        assert!(!d.is_in(ROOM, &guest_identity(&b)), "so they are taken out again if they come back with the old one");
        // A guest this service forgot can still be taken out.
        assert!(d.send_away(LINK, ROOM, "forgotten", now).unwrap().is_some());
    }

    #[test]
    fn a_closed_door_keeps_who_is_in_and_turns_away_who_waits() {
        let now = Instant::now();
        let mut d = open(now);
        let (a, a_secret) = d.knock(LINK, "Ann", HOME, now).unwrap();
        let (b, b_secret) = d.knock(LINK, "Bob", HOME, now).unwrap();
        d.let_in(LINK, ROOM, &a, now).unwrap();
        let view = d.put(LINK, ROOM, false, now).unwrap();
        assert!(!view.open);
        assert_eq!(d.guest_view(&a, &a_secret, now).unwrap().0.state, GuestState::In);
        assert_eq!(d.guest_view(&b, &b_secret, now).unwrap().0.state, GuestState::Over);
        assert!(!d.is_open(LINK, now));
        assert_eq!(d.knock(LINK, "Cy", HOME, now), Err(Refusal::NotFound));
        d.put(LINK, ROOM, true, now).unwrap();
        assert!(d.knock(LINK, "Cy", HOME, now).is_ok());
    }

    #[test]
    fn only_a_newer_key_reaches_the_guests() {
        let now = Instant::now();
        let mut d = open(now);
        let (id, secret) = d.knock(LINK, "Sam", HOME, now).unwrap();
        d.set_key(LINK, ROOM, key(5), now).unwrap();
        d.let_in(LINK, ROOM, &id, now).unwrap();
        let rev = d.guest_view(&id, &secret, now).unwrap().0.rev;
        d.set_key(LINK, ROOM, LockedKey { locked: "same key, locked again".into(), made: 5 }, now).unwrap();
        d.set_key(LINK, ROOM, key(4), now).unwrap();
        let (view, _) = d.guest_view(&id, &secret, now).unwrap();
        assert_eq!((view.rev, view.key), (rev, Some(key(5))));
        d.set_key(LINK, ROOM, key(6), now).unwrap();
        let (view, _) = d.guest_view(&id, &secret, now).unwrap();
        assert!(view.rev > rev);
        assert_eq!(view.key, Some(key(6)));
        assert_eq!(d.set_key(LINK, ROOM, LockedKey { locked: "x".repeat(2000), made: 7 }, now), Err(Refusal::Bad));
    }

    #[test]
    fn another_guest_does_not_wake_a_page() {
        let now = Instant::now();
        let mut d = open(now);
        let (id, secret) = d.knock(LINK, "Sam", HOME, now).unwrap();
        let rev = d.guest_view(&id, &secret, now).unwrap().0.rev;
        d.knock(LINK, "Ann", HOME, now).unwrap();
        assert_eq!(d.guest_view(&id, &secret, now).unwrap().0.rev, rev);
    }

    #[test]
    fn nobody_of_the_team_left_means_everyone_out() {
        let now = Instant::now();
        let mut d = open(now);
        let (id, secret) = d.knock(LINK, "Sam", HOME, now).unwrap();
        d.let_in(LINK, ROOM, &id, now).unwrap();
        let later = now + Duration::from_secs(60);
        d.guest_view(&id, &secret, later).unwrap();
        assert!(!d.is_open(LINK, later), "no knocking while nobody can answer");
        d.sweep(later);
        assert!(d.is_in(ROOM, &guest_identity(&id)), "a short gap does not throw people out");
        assert_eq!(d.guest_view(&id, &secret, later).unwrap().0.state, GuestState::In);

        let gone = now + Duration::from_secs(100);
        d.guest_view(&id, &secret, gone).unwrap();
        d.sweep(gone);
        assert!(!d.is_in(ROOM, &guest_identity(&id)));
        assert_eq!(d.guest_view(&id, &secret, gone).unwrap().0.state, GuestState::Over);

        let forgotten = now + Duration::from_secs(400);
        d.sweep(forgotten);
        assert_eq!(d.guest_view(&id, &secret, forgotten).err(), Some(Refusal::NotFound));
        assert!(d.doors.is_empty() && d.guest_door.is_empty(), "nothing is kept");
    }

    #[test]
    fn the_end_is_told_at_once() {
        let now = Instant::now();
        let mut d = open(now);
        let (a, a_secret) = d.knock(LINK, "Ann", HOME, now).unwrap();
        let (b, b_secret) = d.knock(LINK, "Bob", HOME, now).unwrap();
        d.let_in(LINK, ROOM, &a, now).unwrap();
        assert_eq!(d.end(LINK, ROOM, now).unwrap().len(), 1);
        for (id, secret) in [(a, a_secret), (b, b_secret)] {
            assert_eq!(d.guest_view(&id, &secret, now).unwrap().0.state, GuestState::Over);
        }
        assert!(!d.is_open(LINK, now));
    }

    #[test]
    fn a_page_that_closed_stops_waiting() {
        let now = Instant::now();
        let mut d = open(now);
        d.knock(LINK, "Sam", HOME, now).unwrap();
        let later = now + Duration::from_secs(41);
        assert!(d.host_view(LINK, ROOM, later).unwrap().0.waiting.len() == 1);
        d.sweep(later);
        assert!(d.host_view(LINK, ROOM, later).unwrap().0.waiting.is_empty());

        let (id, secret) = d.knock(LINK, "Sam", HOME, later).unwrap();
        d.leave(&id, &secret).unwrap();
        assert!(d.host_view(LINK, ROOM, later).unwrap().0.waiting.is_empty());

        // Saying "I left" ends the right to be in the call, true or not.
        let (id, secret) = d.knock(LINK, "Sam", HOME, later).unwrap();
        d.let_in(LINK, ROOM, &id, later).unwrap();
        d.leave(&id, &secret).unwrap();
        assert!(!d.is_in(ROOM, &guest_identity(&id)));
        // So does a page that is quiet for very long.
        let (id, _) = d.knock(LINK, "Sam", HOME, later).unwrap();
        d.let_in(LINK, ROOM, &id, later).unwrap();
        let much_later = later + IN_GONE + Duration::from_secs(1);
        d.host_view(LINK, ROOM, much_later).unwrap();
        d.sweep(much_later);
        assert!(!d.is_in(ROOM, &guest_identity(&id)));
    }

    #[test]
    fn one_visitor_cannot_take_all_the_places() {
        let now = Instant::now();
        let mut d = open(now);
        for i in 0..MAX_WAITING_PER_VISITOR {
            d.knock(LINK, &format!("G{i}"), HOME, now).unwrap();
        }
        assert_eq!(d.knock(LINK, "One more", HOME, now), Err(Refusal::Full));
        d.knock(LINK, "Sam", "203.0.113.5", now).expect("somebody else still can ask");
        for i in 0..MAX_WAITING {
            let _ = d.knock(LINK, "Many", &format!("192.0.2.{i}"), now);
        }
        assert_eq!(d.host_view(LINK, ROOM, now).unwrap().0.waiting.len(), MAX_WAITING);
        assert_eq!(d.knock(LINK, "One more", "203.0.113.6", now), Err(Refusal::Full));
    }

    #[test]
    fn nobody_can_knock_over_and_over() {
        let now = Instant::now();
        let mut d = open(now);
        for _ in 0..MAX_KNOCKS_PER_VISITOR {
            let (id, secret) = d.knock(LINK, "Sam", HOME, now).unwrap();
            d.leave(&id, &secret).unwrap();
        }
        assert_eq!(d.knock(LINK, "Sam", HOME, now), Err(Refusal::Full));
        assert!(d.knock(LINK, "Ann", "203.0.113.5", now).is_ok());
        let later = now + KNOCKS_COUNTED;
        d.put(LINK, ROOM, true, later).unwrap();
        assert!(d.knock(LINK, "Sam", HOME, later).is_ok(), "after a while it works again");
    }

    #[test]
    fn doors() {
        let now = Instant::now();
        let mut d = open(now);
        let link = |i: u8| link_id(&[i; 16], ROOM);
        for i in 1..MAX_DOORS_PER_ROOM as u8 {
            d.put(&link(i), ROOM, true, now).unwrap();
        }
        assert_eq!(d.put(&link(9), ROOM, true, now).err(), Some(Refusal::Full));
        d.put(&link(1), ROOM, false, now).unwrap();
        assert!(d.put(&link(9), ROOM, true, now).is_ok(), "a link that was turned off makes room");
        for bad in ["short", "has space aaaaaaaaaaaaaaaaaaaaaa", "../../../../../../etc/passwd/////", &"x".repeat(32), &link(2)[1..]] {
            assert_eq!(d.put(bad, ROOM, true, now).err(), Some(Refusal::Bad), "{bad}");
        }
    }

    #[test]
    fn names() {
        assert_eq!(clean_name(" Sam\n\tLee "), Some("Sam Lee".into()));
        assert_eq!(clean_name("Zoë 田中 👩‍🚀"), Some("Zoë 田中 👩‍🚀".into()));
        assert_eq!(clean_name("evil\u{202E}txt.exe\u{200B}"), Some("eviltxt.exe".into()));
        assert_eq!(clean_name("\u{3164}\u{200B} \n"), None);
        assert_eq!(clean_name(&"a".repeat(500)).unwrap().len(), MAX_NAME);
    }
}
