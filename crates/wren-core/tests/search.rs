//! Search against a real homeserver: the index is fed from real chats,
//! encrypted end to end, and stays true through edits, deletes, leaving a
//! room and restarts.
//!
//! Server: `WREN_TEST_HOMESERVER` (default `http://127.0.0.1:8008`).
//! Sign-up token: `WREN_TEST_REG_TOKEN` (default `wren-dev-token`).
//! Every run makes fresh users and temp data folders. Finding by meaning
//! uses the fake embedder of `wren-index`, so nothing is downloaded.
//!
//! One test (`s12`) uses the real language model. It is marked ignore: it
//! needs `WREN_TEST_MODEL_DIR`, a folder where the model (479 MB) is kept
//! or may be downloaded to.

mod common;

use std::{
    path::{Path, PathBuf},
    sync::{atomic::AtomicBool, Arc},
    time::{Duration, Instant},
};

use common::*;
use futures::StreamExt;
use wren_core::{
    DocFeed, DocStamp, SearchHit, SearchQuery, SearchSetup, SearchStatus, SmartStep, WrenCore,
};
use wren_index::{download_model, FakeEmbedder, Index, PieceKind, MINILM};

fn setup(key: &[u8], model_dir: &Path) -> SearchSetup {
    SearchSetup {
        key: key.to_vec(),
        model_dir: model_dir.to_path_buf(),
        embedder: None,
        page_size: 0,
    }
}

/// Starts search with a new key. Gives back the key.
async fn start_search(device: &Device) -> Vec<u8> {
    let key = random_bytes(32);
    let model_dir = device.dir.path().join("models");
    t(
        "search start",
        device.core.search_start(setup(&key, &model_dir)),
    )
    .await
    .expect("search start");
    key
}

async fn status(core: &WrenCore, what: &str, ok: impl Fn(&SearchStatus) -> bool) -> SearchStatus {
    let mut seen = Seen::new(core.search_status());
    seen.wait_latest(what, |s| ok(s).then(|| s.clone())).await
}

/// Waits until every chat was read to its first message.
async fn all_read(core: &WrenCore) -> SearchStatus {
    status(core, "all chats read", |s| {
        s.chats > 0 && s.chats_done == s.chats
    })
    .await
}

async fn find(core: &WrenCore, text: &str) -> Vec<SearchHit> {
    t(
        "search",
        core.search(SearchQuery {
            text: text.to_owned(),
            ..SearchQuery::default()
        }),
    )
    .await
    .expect("search")
    .hits
}

/// Searches again and again until `ok` says yes. Gives back the hits and
/// how long it took.
async fn find_until(
    core: &WrenCore,
    text: &str,
    what: &str,
    ok: impl Fn(&[SearchHit]) -> bool,
) -> (Vec<SearchHit>, Duration) {
    let start = Instant::now();
    loop {
        let hits = find(core, text).await;
        if ok(&hits) {
            return (hits, start.elapsed());
        }
        if start.elapsed() > TIMEOUT {
            panic!("timed out: {what}. Found for {text:?}: {hits:?}");
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

/// A word nobody else uses, so tests on a shared server never mix.
fn word(tag: &str) -> String {
    format!("{tag}{}", random_hex(4))
}

async fn timeline_of(device: &Device, room_id: &str) -> Seen<Vec<wren_core::TimelineEntry>> {
    Seen::new(
        t("timeline", device.core.watch_timeline(room_id))
            .await
            .expect("timeline"),
    )
}

// ---------------------------------------------------------------------------
// 1. Old messages, new messages, encrypted rooms
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s01_old_messages_are_found_after_history_is_read_and_new_ones_at_once() {
    run(async {
        let a = register("sa1").await;
        let b = register("sb1").await;
        t("name", a.core.set_display_name("Ana Search"))
            .await
            .unwrap();
        let room_name = format!("Launch {}", random_hex(3));
        // `shared_room` makes an end-to-end encrypted room.
        let room_id = shared_room(&a, &b, &room_name).await;
        let mut a_timeline = timeline_of(&a, &room_id).await;

        // Written before B has any index.
        let (old1, old2, old3) = (word("papaya"), word("durian"), word("rambutan"));
        let id1 = send_and_wait(
            &a,
            &mut a_timeline,
            &room_id,
            &format!("We ship the {old1} build on Friday."),
        )
        .await;
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{old2} is ready")).await;
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("and {old3} too")).await;

        // The status starts with "on" and nothing in it.
        start_search(&b).await;
        // (A key may come a moment after its message. Then the message is
        // read as soon as the key is there.)
        let done = status(&b.core, "all read, nothing unreadable", |s| {
            s.chats > 0 && s.chats_done == s.chats && s.unreadable == 0
        })
        .await;
        assert!(done.on && !done.paused);
        assert_eq!(done.chats, 1, "{done:?}");
        assert_eq!(done.smart.step, SmartStep::Off);
        assert_eq!(done.problem, None);

        let (hits, _) = find_until(&b.core, &old1, "the first old message", |h| h.len() == 1).await;
        let hit = &hits[0];
        assert_eq!(hit.id, id1);
        assert_eq!(hit.anchor, id1, "the anchor is the event id");
        assert!(!hit.is_doc);
        assert_eq!(hit.source_id, room_id);
        assert_eq!(hit.source_title, room_name);
        assert_eq!(hit.author_id, a.user_id());
        assert_eq!(hit.author_name, "Ana Search");
        assert!(hit.time_ms > 1_600_000_000_000);
        assert!(!hit.by_meaning);
        let marked: Vec<&str> = hit
            .snippet
            .iter()
            .filter(|p| p.hit)
            .map(|p| p.text.as_str())
            .collect();
        assert_eq!(marked, [old1.as_str()], "{:?}", hit.snippet);
        assert_eq!(find(&b.core, &old2).await.len(), 1);
        assert_eq!(find(&b.core, &old3).await.len(), 1);
        let counted = status(&b.core, "three messages counted", |s| s.messages == 3).await;
        assert!(counted.bytes > 0);

        // Only in this chat, only by this person, only messages.
        let narrow = t(
            "narrow search",
            b.core.search(SearchQuery {
                text: old2.clone(),
                messages: true,
                source_ids: vec![room_id.clone()],
                author_ids: vec![a.user_id().to_owned()],
                ..SearchQuery::default()
            }),
        )
        .await
        .unwrap();
        assert_eq!(narrow.hits.len(), 1);
        assert!(!narrow.used_meaning, "smart search is off");
        let elsewhere = t(
            "search in another chat",
            b.core.search(SearchQuery {
                text: old2.clone(),
                source_ids: vec!["!nowhere:example.org".into()],
                ..SearchQuery::default()
            }),
        )
        .await
        .unwrap();
        assert!(elsewhere.hits.is_empty());
        // No text, no hits.
        assert!(find(&b.core, "   ").await.is_empty());

        // A new message is found within a couple of seconds.
        let new = word("mangosteen");
        let sent = Instant::now();
        let new_id = send_and_wait(&a, &mut a_timeline, &room_id, &format!("fresh {new}")).await;
        let (hits, _) = find_until(&b.core, &new, "the new message", |h| h.len() == 1).await;
        let took = sent.elapsed();
        assert_eq!(hits[0].id, new_id);
        assert!(
            took < Duration::from_secs(5),
            "a new message took {took:?} to be found"
        );
        println!("s01: a new message was found {took:?} after it was sent");

        // A's own index finds what A wrote, too.
        start_search(&a).await;
        all_read(&a.core).await;
        find_until(&a.core, &new, "A finds its own message", |h| h.len() == 1).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 2. Edits and deletes
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s02_an_edit_is_found_by_its_new_words_and_a_deleted_message_is_gone() {
    run(async {
        let a = register("sa2").await;
        let b = register("sb2").await;
        let room_id = shared_room(&a, &b, "Edits").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;

        // Before B has an index: one message edited, one deleted, one
        // edited and then deleted.
        let (was, now) = (word("kiwi"), word("mango"));
        let edited = send_and_wait(&a, &mut a_timeline, &room_id, &format!("old {was}")).await;
        t(
            "edit",
            a.core.edit_text(&room_id, &edited, &format!("new {now}")),
        )
        .await
        .unwrap();
        let secret = word("password");
        let deleted = send_and_wait(&a, &mut a_timeline, &room_id, &format!("my {secret}")).await;
        t("delete", a.core.redact(&room_id, &deleted, None))
            .await
            .unwrap();
        let (secret2, secret3) = (word("pin"), word("code"));
        let both = send_and_wait(&a, &mut a_timeline, &room_id, &format!("the {secret2}")).await;
        t(
            "edit",
            a.core.edit_text(&room_id, &both, &format!("the {secret3}")),
        )
        .await
        .unwrap();
        a_timeline
            .wait_latest("the edit is sent", |entries| {
                find_text(entries, &format!("the {secret3}")).map(|_| ())
            })
            .await;
        t("delete", a.core.redact(&room_id, &both, None))
            .await
            .unwrap();
        let last = word("last");
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("the {last} one")).await;

        start_search(&b).await;
        all_read(&b.core).await;
        find_until(&b.core, &last, "history is in", |h| h.len() == 1).await;

        let (hits, _) = find_until(&b.core, &now, "the edited text", |h| h.len() == 1).await;
        assert_eq!(hits[0].id, edited, "an edit is found as its message");
        assert_eq!(hits[0].anchor, edited);
        assert!(
            find(&b.core, &was).await.is_empty(),
            "the old words are gone"
        );
        for gone in [&secret, &secret2, &secret3] {
            assert!(
                find(&b.core, gone).await.is_empty(),
                "a deleted message was found by {gone}"
            );
        }
        status(&b.core, "two messages", |s| {
            s.messages == 2 && s.unreadable == 0
        })
        .await;

        // The same, live: an edit and a delete while the index runs.
        let (was, now) = (word("plum"), word("peach"));
        let live = send_and_wait(&a, &mut a_timeline, &room_id, &format!("ripe {was}")).await;
        find_until(&b.core, &was, "the live message", |h| h.len() == 1).await;
        t(
            "edit",
            a.core.edit_text(&room_id, &live, &format!("ripe {now}")),
        )
        .await
        .unwrap();
        let (hits, took) = find_until(&b.core, &now, "the live edit", |h| h.len() == 1).await;
        assert_eq!(hits[0].id, live);
        println!("s02: an edit was found by its new words after {took:?}");
        find_until(&b.core, &was, "the old words leave", |h| h.is_empty()).await;

        t("delete", a.core.redact(&room_id, &live, None))
            .await
            .unwrap();
        let (_, took) = find_until(&b.core, &now, "the deleted message leaves", |h| {
            h.is_empty()
        })
        .await;
        println!("s02: a deleted message was gone after {took:?}");
        assert!(find(&b.core, &was).await.is_empty());
    })
    .await;
}

// ---------------------------------------------------------------------------
// 3. Leaving a room
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s03_leaving_a_room_takes_its_messages_out() {
    run(async {
        let a = register("sa3").await;
        let b = register("sb3").await;
        let stay = shared_room(&a, &b, "Stay").await;
        let leave = shared_room(&a, &b, "Leave").await;
        let mut stay_timeline = timeline_of(&a, &stay).await;
        let mut leave_timeline = timeline_of(&a, &leave).await;
        let (kept, lost) = (word("kept"), word("lost"));
        send_and_wait(&a, &mut stay_timeline, &stay, &format!("this is {kept}")).await;
        send_and_wait(&a, &mut leave_timeline, &leave, &format!("this is {lost}")).await;

        start_search(&b).await;
        let both = all_read(&b.core).await;
        assert_eq!(both.chats, 2, "{both:?}");
        find_until(&b.core, &kept, "the first room", |h| h.len() == 1).await;
        find_until(&b.core, &lost, "the second room", |h| h.len() == 1).await;

        t("leave", b.core.leave_room(&leave)).await.unwrap();
        let (_, took) = find_until(&b.core, &lost, "the room B left", |h| h.is_empty()).await;
        println!("s03: the messages of a room were gone {took:?} after leaving it");
        assert_eq!(find(&b.core, &kept).await.len(), 1);
        status(&b.core, "one chat left, with its message", |s| {
            s.chats == 1 && s.messages == 1
        })
        .await;

        // What A writes there now never reaches B's index.
        let later = word("later");
        send_and_wait(&a, &mut leave_timeline, &leave, &format!("{later} on")).await;
        send_and_wait(&a, &mut stay_timeline, &stay, &format!("{later} too")).await;
        let (hits, _) = find_until(&b.core, &later, "the room B is in", |h| !h.is_empty()).await;
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].source_id, stay);
    })
    .await;
}

// ---------------------------------------------------------------------------
// 4. A restart goes on where it was
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s04_a_restart_goes_on_from_the_marks() {
    run(async {
        let a = register("sa4").await;
        let b = register("sb4").await;
        let room_id = shared_room(&a, &b, "Long").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("row");
        const COUNT: usize = 45;
        let mut ids = Vec::new();
        for i in 0..COUNT {
            let body = format!("{tag} number n{i}x");
            ids.push(send_and_wait(&a, &mut a_timeline, &room_id, &body).await);
        }

        // Small pages, so the chat is read in many steps. Pause at once,
        // then let it read a part only.
        let key = random_bytes(32);
        let model_dir = b.dir.path().join("models");
        let small_pages = || SearchSetup {
            page_size: 10,
            ..setup(&key, &model_dir)
        };
        t("search start", b.core.search_start(small_pages()))
            .await
            .unwrap();
        t("pause", b.core.search_set_paused(true)).await.unwrap();
        let waiting = status(&b.core, "paused with one chat", |s| {
            s.paused && s.chats == 1
        })
        .await;
        assert_eq!(waiting.chats_done, 0, "{waiting:?}");
        // Paused means that the server is not asked for old messages. (A
        // request that was under way when the pause came may still end.)
        tokio::time::sleep(Duration::from_millis(300)).await;
        let asked = b.core.search_page_requests();
        tokio::time::sleep(Duration::from_millis(800)).await;
        assert_eq!(
            b.core.search_page_requests(),
            asked,
            "pages were asked for while paused"
        );
        // What the sync itself brings (the newest messages, when they
        // reach this device late) still goes in. That is never much.
        let while_paused = find_all(&b.core, &tag).await.len();
        assert!(
            while_paused < COUNT / 2,
            "{while_paused} messages were read while paused"
        );

        t("go on", b.core.search_set_paused(false)).await.unwrap();
        status(&b.core, "a part is read", |s| s.messages >= 8).await;
        t("pause", b.core.search_set_paused(true)).await.unwrap();
        let part = status(&b.core, "paused again", |s| s.paused).await;
        tokio::time::sleep(Duration::from_millis(500)).await;
        let part_count = find_all(&b.core, &tag).await.len();
        assert!(
            (8..COUNT).contains(&part_count),
            "expected a part of {COUNT}, got {part_count} ({part:?})"
        );
        println!("s04: stopped with {part_count} of {COUNT} messages read");

        // While the app is closed: A writes one more, and (to prove that
        // nothing is read twice) the newest message of the part that was
        // read is taken out of the index file by hand.
        t("shutdown", b.core.shutdown()).await;
        let while_closed = word("closed");
        send_and_wait(
            &a,
            &mut a_timeline,
            &room_id,
            &format!("{while_closed} door"),
        )
        .await;
        let newest = ids.last().unwrap().clone();
        {
            let index = Index::open(
                b.dir.path().join("search"),
                &key.clone().try_into().unwrap(),
            )
            .expect("the index opens with the same key");
            assert!(!index.started_empty());
            assert_eq!(index.stats().unwrap().messages as usize, part_count);
            let mark = index.get_mark(&room_id).unwrap().expect("the room's mark");
            assert!(mark.contains("\"back\""), "{mark}");
            assert!(mark.contains("\"done\":false"), "{mark}");
            assert_eq!(index.delete(std::slice::from_ref(&newest)).unwrap(), 1);
            index.close().unwrap();
        }

        // Start again on the same folder.
        let core = WrenCore::new(config(b.dir.path(), "sb4 device 1")).unwrap();
        t("restore", core.restore()).await.unwrap().expect("saved");
        t("search start", core.search_start(small_pages()))
            .await
            .unwrap();
        all_read(&core).await;
        find_until(&core, &while_closed, "what came while closed", |h| {
            h.len() == 1
        })
        .await;
        let found = find_all(&core, &tag).await;
        assert_eq!(
            found.len(),
            COUNT - 1,
            "all but the one taken out by hand: pages that were read are not read again"
        );
        assert!(!found.iter().any(|h| h.id == newest));
        // The oldest message is there: history went on to the very start.
        assert!(found.iter().any(|h| h.id == ids[0]));
        let done = status(&core, "counted", |s| s.messages as usize == COUNT).await;
        assert_eq!((done.chats, done.chats_done), (1, 1));
        t("shutdown", core.shutdown()).await;
    })
    .await;
}

/// Every hit for a word, not only the best 20.
async fn find_all(core: &WrenCore, text: &str) -> Vec<SearchHit> {
    t(
        "search",
        core.search(SearchQuery {
            text: text.to_owned(),
            limit: 200,
            ..SearchQuery::default()
        }),
    )
    .await
    .expect("search")
    .hits
}

// ---------------------------------------------------------------------------
// 5. Rooms with app data
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s05_rooms_with_app_data_are_not_read() {
    run(async {
        let a = register("sa5").await;
        let b = register("sb5").await;
        let chat = shared_room(&a, &b, "Chat").await;
        // A task list, a calendar, a meeting: rooms with a Wren type.
        let mut data_rooms = Vec::new();
        for kind in ["tasks", "meeting"] {
            let room_id = t(
                "create data room",
                a.core.create_room(
                    kind,
                    vec![b.user_id().to_owned()],
                    Some(wren_core::app_type(kind)),
                ),
            )
            .await
            .unwrap();
            let mut b_rooms = Seen::new(b.core.watch_rooms());
            b_rooms
                .wait_latest("B sees the invite", |rooms| {
                    rooms
                        .iter()
                        .any(|r| r.id == room_id && r.is_invite)
                        .then_some(())
                })
                .await;
            t("accept", b.core.accept_invite(&room_id)).await.unwrap();
            b_rooms
                .wait_latest("B is in", |rooms| {
                    rooms
                        .iter()
                        .any(|r| r.id == room_id && !r.is_invite)
                        .then_some(())
                })
                .await;
            data_rooms.push(room_id);
        }

        let secret = word("budget");
        let open = word("hello");
        for room_id in &data_rooms {
            // App data, and even a plain text message in such a room.
            t(
                "app event",
                a.core.send_app_event(
                    room_id,
                    &wren_core::app_type("task.item"),
                    &format!(r#"{{"title":"{secret} review"}}"#),
                ),
            )
            .await
            .unwrap();
            let mut timeline = timeline_of(&a, room_id).await;
            send_and_wait(&a, &mut timeline, room_id, &format!("{secret} note")).await;
        }
        let mut chat_timeline = timeline_of(&a, &chat).await;
        send_and_wait(&a, &mut chat_timeline, &chat, &format!("{open} team")).await;

        start_search(&b).await;
        let done = all_read(&b.core).await;
        find_until(&b.core, &open, "the chat message", |h| h.len() == 1).await;
        assert_eq!(done.chats, 1, "only the chat counts: {done:?}");
        assert!(find(&b.core, &secret).await.is_empty());

        // Also live: new things in a data room stay out.
        let live = word("payroll");
        let mut timeline = timeline_of(&a, &data_rooms[0]).await;
        send_and_wait(&a, &mut timeline, &data_rooms[0], &format!("{live} run")).await;
        send_and_wait(
            &a,
            &mut chat_timeline,
            &chat,
            &format!("{live} is not here"),
        )
        .await;
        let (hits, _) = find_until(&b.core, &live, "the chat message", |h| !h.is_empty()).await;
        tokio::time::sleep(Duration::from_millis(800)).await;
        let hits_later = find(&b.core, &live).await;
        assert_eq!(hits.len(), 1);
        assert_eq!(hits_later.len(), 1);
        assert_eq!(hits_later[0].source_id, chat);
        let after = status(&b.core, "two messages", |s| s.messages == 2).await;
        assert_eq!(after.chats, 1);
    })
    .await;
}

// ---------------------------------------------------------------------------
// 6. Messages without a key
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s06_messages_without_a_key_are_counted_and_read_when_the_key_comes() {
    run(async {
        let a = register("sa6").await;
        let b = register("sb6").await;
        let room_id = shared_room(&a, &b, "Keys").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let (one, two) = (word("first"), word("second"));
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{one} thing")).await;
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{two} thing")).await;

        // B's first device reads them and puts its keys into the backup.
        start_search(&b).await;
        all_read(&b.core).await;
        find_until(&b.core, &two, "the first device reads", |h| h.len() == 1).await;
        let recovery_key = t("enable recovery", b.core.enable_recovery())
            .await
            .unwrap();
        // The keys go up in the background.
        tokio::time::sleep(Duration::from_secs(3)).await;

        // A second device of B has no keys: nothing can be read. It says
        // how many messages that is.
        let b2 = login(&b.username, "sb6 device 2").await;
        start_search(&b2).await;
        let blind = status(&b2.core, "the second device counts", |s| {
            s.chats == 1 && s.chats_done == 1 && s.unreadable >= 2
        })
        .await;
        assert_eq!(blind.messages, 0, "{blind:?}");
        assert!(find(&b2.core, &one).await.is_empty());

        // The recovery key brings the keys, and the messages are read.
        t("recover", b2.core.recover(&recovery_key)).await.unwrap();
        let (_, took) =
            find_until(&b2.core, &one, "read after the key came", |h| h.len() == 1).await;
        println!("s06: old messages were found {took:?} after the recovery key");
        find_until(&b2.core, &two, "the other one too", |h| h.len() == 1).await;
        status(&b2.core, "nothing unreadable", |s| {
            s.unreadable == 0 && s.messages == 2
        })
        .await;

        // New messages on the second device are read at once.
        let three = word("third");
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{three} thing")).await;
        find_until(&b2.core, &three, "a new message", |h| h.len() == 1).await;
    })
    .await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s07_someone_who_joins_later_finds_only_what_their_device_can_read() {
    run(async {
        let a = register("sa7").await;
        let b = register("sb7").await;
        let room_id = t("create room", a.core.create_room("Before", vec![], None))
            .await
            .unwrap();
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let before = word("before");
        for i in 0..3 {
            send_and_wait(&a, &mut a_timeline, &room_id, &format!("{before} {i}")).await;
        }

        // B comes in later.
        t("invite", a.core.invite(&room_id, b.user_id()))
            .await
            .unwrap();
        let mut b_rooms = Seen::new(b.core.watch_rooms());
        b_rooms
            .wait_latest("B sees the invite", |rooms| {
                rooms
                    .iter()
                    .any(|r| r.id == room_id && r.is_invite)
                    .then_some(())
            })
            .await;
        t("accept", b.core.accept_invite(&room_id)).await.unwrap();
        let mut a_rooms = Seen::new(a.core.watch_rooms());
        a_rooms
            .wait_latest("A sees B joined", |rooms| {
                rooms
                    .iter()
                    .any(|r| r.id == room_id && r.joined_members == 2)
                    .then_some(())
            })
            .await;
        let after = word("after");
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{after} joining")).await;

        start_search(&b).await;
        find_until(&b.core, &after, "what was said after", |h| h.len() == 1).await;

        // What was said before B joined: B's device can read it only when
        // A's app handed the old keys over with the invitation. (The SDK
        // does that for a room whose history new people may see. With
        // this server it works only some of the time: it needs B's device
        // to know who invited it at the moment it joins.) Search follows
        // the device. Either all three old messages are found, or none of
        // them is, and then they are counted as unreadable.
        let with_keys = |s: &SearchStatus| s.messages == 4 && s.unreadable == 0;
        let without = |s: &SearchStatus| s.messages == 1 && s.unreadable == 3;
        let mut tries = 0;
        loop {
            let settled = status(&b.core, "the old messages are in, or counted", |s| {
                s.chats == 1 && s.chats_done == 1 && (with_keys(s) || without(s))
            })
            .await;
            let found = find(&b.core, &before).await.len();
            if with_keys(&settled) && found == 3 {
                println!("s07: the old keys came with the invitation: all is found");
                break;
            }
            if without(&settled) && found == 0 {
                println!("s07: no old keys: nothing from before is found, 3 are counted");
                break;
            }
            // The keys came between the two looks. Look again.
            tries += 1;
            assert!(tries < 20, "found {found} old messages with {settled:?}");
            tokio::time::sleep(Duration::from_millis(250)).await;
        }
    })
    .await;
}

// ---------------------------------------------------------------------------
// 7. Docs, meaning, sources for AI
// ---------------------------------------------------------------------------

fn doc_json(blocks: &[(&str, &str, &str)]) -> String {
    let children: Vec<serde_json::Value> = blocks
        .iter()
        .map(|(id, kind, text)| {
            let mut data = serde_json::json!({ "delta": [{ "insert": text }] });
            if *kind == "heading" {
                data["level"] = serde_json::json!(1);
            }
            serde_json::json!({ "id": id, "type": kind, "data": data })
        })
        .collect();
    serde_json::json!({ "document": { "type": "page", "children": children } }).to_string()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s08_docs_meaning_and_sources_for_ai() {
    run(async {
        let a = register("sa8").await;
        let b = register("sb8").await;
        let room_name = format!("Office {}", random_hex(3));
        let room_id = shared_room(&a, &b, &room_name).await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("zq");
        send_and_wait(
            &a,
            &mut a_timeline,
            &room_id,
            &format!("{tag} The office closes at six on Fridays."),
        )
        .await;
        send_and_wait(
            &a,
            &mut a_timeline,
            &room_id,
            &format!("{tag} Bring your own cup."),
        )
        .await;

        // The fake model knows one thing: "holiday" means "leave".
        let key = random_bytes(32);
        let model_dir = b.dir.path().join("models");
        // Many numbers per text, so two words never share one by chance.
        let fake = FakeEmbedder::new(4096).same_meaning("holiday", "leave");
        t(
            "search start",
            b.core.search_start(SearchSetup {
                embedder: Some(Arc::new(fake)),
                ..setup(&key, &model_dir)
            }),
        )
        .await
        .unwrap();
        all_read(&b.core).await;

        // A doc goes in.
        let doc_id = format!("doc-{}", random_hex(6));
        let stamp = "v1".to_owned();
        let need = t(
            "docs to feed",
            b.core.search_docs_to_feed(vec![DocStamp {
                id: doc_id.clone(),
                stamp: stamp.clone(),
            }]),
        )
        .await
        .unwrap();
        assert_eq!(need, std::slice::from_ref(&doc_id));
        let body = doc_json(&[
            ("h1", "heading", "Leave"),
            (
                "p1",
                "paragraph",
                &format!("{tag} Everyone gets fourteen days of leave a year."),
            ),
            ("h2", "heading", "Parking"),
            (
                "p2",
                "paragraph",
                &format!("{tag} The car park opens at seven."),
            ),
        ]);
        let feed = |stamp: &str, body: &str| DocFeed {
            id: doc_id.clone(),
            title: "Handbook".into(),
            author_id: a.user_id().to_owned(),
            author_name: "Ana".into(),
            time_ms: 1_772_590_500_000,
            stamp: stamp.to_owned(),
            body_json: body.to_owned(),
        };
        t("feed doc", b.core.search_feed_doc(feed(&stamp, &body)))
            .await
            .unwrap();
        // The same version is not asked for again.
        let need = t(
            "docs to feed",
            b.core.search_docs_to_feed(vec![DocStamp {
                id: doc_id.clone(),
                stamp: stamp.clone(),
            }]),
        )
        .await
        .unwrap();
        assert!(need.is_empty());

        let (hits, _) = find_until(&b.core, "fourteen", "the doc part", |h| h.len() == 1).await;
        let hit = &hits[0];
        assert!(hit.is_doc);
        assert_eq!(hit.source_id, doc_id);
        assert_eq!(hit.source_title, "Handbook");
        assert_eq!(hit.anchor, "p1", "the anchor is the editor's block id");
        status(&b.core, "one doc and two messages", |s| {
            s.docs == 1 && s.messages == 2
        })
        .await;

        // Only docs, only messages.
        let only = |messages: bool, docs: bool| SearchQuery {
            text: tag.clone(),
            messages,
            docs,
            ..SearchQuery::default()
        };
        let docs_only = t("docs only", b.core.search(only(false, true)))
            .await
            .unwrap();
        assert_eq!(docs_only.hits.len(), 2);
        assert!(docs_only.hits.iter().all(|h| h.is_doc));
        let messages_only = t("messages only", b.core.search(only(true, false)))
            .await
            .unwrap();
        assert_eq!(messages_only.hits.len(), 2);
        assert!(messages_only.hits.iter().all(|h| !h.is_doc));

        // Smart search on: with the fake model there is nothing to
        // download. A second "on" while it runs changes nothing.
        t("smart on", b.core.search_set_smart(true)).await.unwrap();
        t("smart on again", b.core.search_set_smart(true))
            .await
            .unwrap();
        let ready = status(&b.core, "smart search ready", |s| {
            s.smart.step == SmartStep::Ready && s.smart.waiting == 0 && s.smart.done >= 4
        })
        .await;
        assert_eq!(ready.smart.problem, None);
        let results = t(
            "search by meaning",
            b.core.search(SearchQuery {
                text: "holiday".into(),
                ..SearchQuery::default()
            }),
        )
        .await
        .unwrap();
        assert!(results.used_meaning);
        assert_eq!(results.waiting, 0);
        let best = results.hits.first().expect("found by meaning");
        assert_eq!(best.anchor, "p1", "{:?}", results.hits);
        assert!(best.by_meaning, "none of the words are in it");

        // Sources for Ask AI: numbered from 1, each with where it is from.
        let sources = t(
            "sources",
            b.core.search_sources(
                SearchQuery {
                    text: format!("{tag} when does the office close"),
                    ..SearchQuery::default()
                },
                480,
            ),
        )
        .await
        .unwrap();
        assert!(sources.len() >= 2, "{sources:?}");
        for (i, source) in sources.iter().enumerate() {
            assert_eq!(source.number as usize, i + 1);
            assert!(!source.text.is_empty() && !source.title.is_empty());
        }
        let chat = sources
            .iter()
            .find(|s| s.kind == "chat")
            .expect("a chat source");
        assert!(chat.text.contains("closes at six"), "{chat:?}");
        assert!(chat.title.starts_with(&room_name), "{chat:?}");
        assert_eq!(chat.hit.source_id, room_id);
        assert!(chat.hit.anchor.starts_with('$'));
        let doc = sources
            .iter()
            .find(|s| s.kind == "doc")
            .expect("a doc source");
        assert_eq!(doc.hit.source_id, doc_id);
        assert!(doc.hit.is_doc && !doc.hit.anchor.is_empty());
        // Only from the doc.
        let from_doc = t(
            "sources from the doc",
            b.core.search_sources(
                SearchQuery {
                    text: tag.clone(),
                    source_ids: vec![doc_id.clone()],
                    ..SearchQuery::default()
                },
                0,
            ),
        )
        .await
        .unwrap();
        assert!(!from_doc.is_empty());
        assert!(from_doc.iter().all(|s| s.hit.source_id == doc_id));

        // The doc changes: the old text goes, the new one is found.
        let body2 = doc_json(&[
            ("h1", "heading", "Leave"),
            (
                "p1",
                "paragraph",
                &format!("{tag} Everyone gets twenty days of leave a year."),
            ),
        ]);
        t("feed doc", b.core.search_feed_doc(feed("v2", &body2)))
            .await
            .unwrap();
        find_until(&b.core, "twenty", "the new text", |h| h.len() == 1).await;
        let old_text = find(&b.core, "fourteen").await;
        assert!(old_text.is_empty(), "{old_text:?}");
        let old_part = find(&b.core, "seven").await;
        assert!(old_part.is_empty(), "{old_part:?}");

        // The doc is deleted (it is not among the docs B can open).
        let removed = t("keep docs", b.core.search_keep_docs(vec![]))
            .await
            .unwrap();
        assert_eq!(removed, 1);
        assert!(find(&b.core, "twenty").await.is_empty());
        status(&b.core, "no doc", |s| s.docs == 0).await;
        // It would be fed again if it came back.
        let need = t(
            "docs to feed",
            b.core.search_docs_to_feed(vec![DocStamp {
                id: doc_id.clone(),
                stamp: "v2".into(),
            }]),
        )
        .await
        .unwrap();
        assert_eq!(need, std::slice::from_ref(&doc_id));

        // Smart search off: words still work, and it says so.
        t("smart off", b.core.search_set_smart(false))
            .await
            .unwrap();
        status(&b.core, "smart search off", |s| {
            s.smart.step == SmartStep::Off
        })
        .await;
        let results = t(
            "search by words",
            b.core.search(SearchQuery {
                text: "cup".into(),
                ..SearchQuery::default()
            }),
        )
        .await
        .unwrap();
        assert!(!results.used_meaning);
        assert_eq!(results.hits.len(), 1);
    })
    .await;
}

// ---------------------------------------------------------------------------
// 8. Off, on, rebuild, sign-out
// ---------------------------------------------------------------------------

fn index_files(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir.join("search"))
        .map(|entries| {
            entries
                .filter_map(|e| e.ok())
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .filter(|name| name.starts_with("wren-index"))
                .collect()
        })
        .unwrap_or_default();
    names.sort();
    names
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s09_off_deletes_the_index_and_sign_out_leaves_nothing() {
    run(async {
        let a = register("sa9").await;
        let b = register("sb9").await;
        let room_id = shared_room(&a, &b, "Switch").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("switch");
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{tag} one")).await;

        let key = start_search(&b).await;
        all_read(&b.core).await;
        find_until(&b.core, &tag, "found", |h| h.len() == 1).await;
        assert!(!index_files(b.dir.path()).is_empty());
        // The file holds no readable text.
        let file = std::fs::read(b.dir.path().join("search").join("wren-index.db")).unwrap();
        assert!(!file.windows(tag.len()).any(|w| w == tag.as_bytes()));

        // Off: the files are gone, search finds nothing, the status says off.
        t("off", b.core.search_set_on(false)).await.unwrap();
        assert_eq!(index_files(b.dir.path()), Vec::<String>::new());
        let off = status(&b.core, "off", |s| !s.on).await;
        assert_eq!((off.messages, off.chats, off.bytes), (0, 0, 0), "{off:?}");
        assert!(find(&b.core, &tag).await.is_empty());
        // A message that comes while it is off.
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{tag} two")).await;

        // The choice is remembered over a restart.
        t("shutdown", b.core.shutdown()).await;
        let core = WrenCore::new(config(b.dir.path(), "sb9 device 1")).unwrap();
        t("restore", core.restore()).await.unwrap().expect("saved");
        let model_dir = b.dir.path().join("models");
        t("search start", core.search_start(setup(&key, &model_dir)))
            .await
            .unwrap();
        status(&core, "still off", |s| !s.on).await;
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(index_files(b.dir.path()), Vec::<String>::new());

        // On: it is built again from the chats, with a new key. (The app
        // forgot the old one when search was turned off.)
        assert!(!core.search_is_on());
        assert!(core.search_new_key(vec![1, 2, 3]).await.is_err());
        let new_key = random_bytes(32);
        t("new key", core.search_new_key(new_key.clone()))
            .await
            .unwrap();
        t("on", core.search_set_on(true)).await.unwrap();
        let on = all_read(&core).await;
        assert!(on.on && core.search_is_on());
        find_until(&core, &tag, "both messages", |h| h.len() == 2).await;
        // The file is locked with the new key, not with the old one.
        let search_dir = b.dir.path().join("search");
        let with = |key: &[u8]| {
            let key: [u8; 32] = key.try_into().unwrap();
            wren_index::Index::open(&search_dir, &key).map(|_| ())
        };
        assert!(with(&new_key).is_ok(), "the new key opens the file");
        assert!(with(&key).is_err(), "the old key does not");
        // While search is on the key stays: the same one is fine.
        assert!(core.search_new_key(key.clone()).await.is_err());
        t("the same key", core.search_new_key(new_key.clone()))
            .await
            .unwrap();

        // Rebuild: thrown away and read again.
        t("rebuild", core.search_rebuild()).await.unwrap();
        all_read(&core).await;
        find_until(&core, &tag, "both messages again", |h| h.len() == 2).await;
        status(&core, "two messages", |s| s.messages == 2).await;

        // Sign-out: no index file, no folder, nothing.
        t("logout", core.logout()).await.unwrap();
        assert!(!b.dir.path().join("search").exists());
        assert!(
            core.search(SearchQuery {
                text: tag.clone(),
                ..SearchQuery::default()
            })
            .await
            .is_err(),
            "no search without an account"
        );
    })
    .await;
}

// ---------------------------------------------------------------------------
// 9. Jumping to a found message
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s10_load_until_brings_an_old_message_into_the_timeline() {
    run(async {
        let a = register("sa10").await;
        let b = register("sb10").await;
        let room_id = shared_room(&a, &b, "Jump").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("jump");
        let first = send_and_wait(&a, &mut a_timeline, &room_id, &format!("{tag} first")).await;
        let gone = send_and_wait(&a, &mut a_timeline, &room_id, &format!("{tag} gone")).await;
        // More than the first page of a timeline holds.
        for i in 0..45 {
            send_and_wait(&a, &mut a_timeline, &room_id, &format!("filler {i}")).await;
        }
        t("delete", a.core.redact(&room_id, &gone, None))
            .await
            .unwrap();

        start_search(&b).await;
        all_read(&b.core).await;
        let (hits, _) = find_until(&b.core, &tag, "the old message", |h| h.len() == 1).await;
        let anchor = hits[0].anchor.clone();
        assert_eq!(anchor, first);

        // B opens the chat: the first page does not reach that far.
        let mut b_timeline = timeline_of(&b, &room_id).await;
        b_timeline
            .wait_latest("the newest message", |entries| {
                find_text(entries, "filler 44").map(|_| ())
            })
            .await;
        assert!(find_event(&b_timeline.latest().unwrap(), &anchor).is_none());

        let there = t("load until", b.core.load_until(&room_id, &anchor))
            .await
            .unwrap();
        assert!(there);
        let item = b_timeline
            .wait_latest("the old message is in the timeline", |entries| {
                find_event(entries, &anchor).cloned()
            })
            .await;
        assert_eq!(text_of(&item), Some(format!("{tag} first").as_str()));
        // Asking again is quick and still true.
        assert!(t("load until", b.core.load_until(&room_id, &anchor))
            .await
            .unwrap());

        // A deleted message and a message that never was: not there.
        assert!(!t("deleted", b.core.load_until(&room_id, &gone))
            .await
            .unwrap());
        assert!(!t(
            "unknown",
            b.core
                .load_until(&room_id, "$nothing-like-this:example.org")
        )
        .await
        .unwrap());
    })
    .await;
}

// What the index holds is what a search can find. This reads the index
// file itself, with the key, to check that only chat messages went in.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s11_the_index_file_holds_only_the_chats() {
    run(async {
        let a = register("sa11").await;
        let b = register("sb11").await;
        let chat = shared_room(&a, &b, "Only chats").await;
        let mut timeline = timeline_of(&a, &chat).await;
        let tag = word("only");
        send_and_wait(&a, &mut timeline, &chat, &format!("{tag} message")).await;
        // The team room: a room everyone is in, with a Wren type.
        let team = t(
            "team room",
            b.core.open_shared_room(
                &format!("team-{}", random_hex(4)),
                "Team",
                Some(wren_core::app_type("team")),
            ),
        )
        .await
        .unwrap();
        t(
            "app event",
            b.core.send_app_event(
                &team,
                &wren_core::app_type("doc"),
                &format!(r#"{{"title":"{tag} doc"}}"#),
            ),
        )
        .await
        .unwrap();

        let key = start_search(&b).await;
        all_read(&b.core).await;
        find_until(&b.core, &tag, "the chat message", |h| h.len() == 1).await;
        t("shutdown", b.core.shutdown()).await;

        let index = Index::open(b.dir.path().join("search"), &key.try_into().unwrap()).unwrap();
        assert_eq!(
            index.source_ids(PieceKind::Message).unwrap(),
            std::slice::from_ref(&chat)
        );
        assert!(index.source_ids(PieceKind::Doc).unwrap().is_empty());
        assert!(index.get_mark(&team).unwrap().is_none());
        assert!(index.get_mark(&chat).unwrap().is_some());
        index.close().unwrap();
    })
    .await;
}

// ---------------------------------------------------------------------------
// 12. The real language model
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "needs the 479 MB model: set WREN_TEST_MODEL_DIR to a folder for it"]
async fn s12_the_real_model_finds_by_meaning_in_three_languages() {
    let kept = PathBuf::from(
        std::env::var("WREN_TEST_MODEL_DIR")
            .expect("set WREN_TEST_MODEL_DIR to the folder where the model is kept"),
    );
    // Get the model before the clock of the test starts. When it is in the
    // folder already this only checks the files.
    {
        let kept = kept.clone();
        tokio::task::spawn_blocking(move || {
            download_model(&MINILM, &kept, &AtomicBool::new(false), &mut |_| {})
        })
        .await
        .unwrap()
        .expect("the model");
    }

    run(async {
        let a = register("sa12").await;
        let b = register("sb12").await;
        let room_id = shared_room(&a, &b, "Three languages").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        // English, Malay ("the team meets on Monday at ten in the morning")
        // and Chinese ("lunch is at half past twelve in the canteen").
        let lines = [
            "The car needs new tyres before winter.",
            "Mesyuarat pasukan pada hari Isnin pukul sepuluh pagi.",
            "午饭在十二点半，地点是三楼的食堂。",
            "Remember to water the plants on the balcony.",
        ];
        let mut ids = Vec::new();
        for line in lines {
            ids.push(send_and_wait(&a, &mut a_timeline, &room_id, line).await);
        }

        let model_dir = b.dir.path().join("models").join("minilm");
        let key = random_bytes(32);
        t("search start", b.core.search_start(setup(&key, &model_dir)))
            .await
            .unwrap();
        all_read(&b.core).await;

        // This device gets a copy of its own, as if it had just been
        // downloaded: turning smart search off deletes the model, and the
        // kept one must stay. (It goes in after the start, because a start
        // with smart search off clears the folder.)
        for file in MINILM.files() {
            let to = model_dir.join(file.path);
            std::fs::create_dir_all(to.parent().unwrap()).unwrap();
            std::fs::copy(kept.join(file.path), &to).unwrap();
        }

        let start = Instant::now();
        t("smart on", b.core.search_set_smart(true)).await.unwrap();
        // Loading the model is slow in a test build, so wait longer here.
        let ready = {
            let end = Instant::now() + Duration::from_secs(200);
            let mut seen = b.core.search_status();
            loop {
                let now = tokio::time::timeout_at(end.into(), seen.next())
                    .await
                    .expect("the real model was not ready in time")
                    .expect("the status goes on");
                assert_ne!(now.smart.step, SmartStep::Downloading, "it is here");
                if now.smart.step == SmartStep::Ready
                    && now.smart.waiting == 0
                    && now.smart.done >= 4
                {
                    break now;
                }
                assert_eq!(now.smart.problem, None);
            }
        };
        assert_eq!(ready.smart.problem, None);
        assert_eq!(ready.smart.bytes_done, ready.smart.bytes_total);
        println!(
            "s12: the model was loaded and 4 messages were ready in {:?}",
            start.elapsed()
        );

        // None of these words are in the messages.
        let questions = [
            ("automobile wheels", 0),
            ("team meeting day", 1),
            ("lunch time", 2),
        ];
        for (question, line) in questions {
            let start = Instant::now();
            let results = t(
                "search by meaning",
                b.core.search(SearchQuery {
                    text: question.into(),
                    ..SearchQuery::default()
                }),
            )
            .await
            .unwrap();
            println!("s12: {question:?} answered in {:?}", start.elapsed());
            assert!(results.used_meaning);
            let best = results.hits.first().expect("found by meaning");
            assert_eq!(
                best.anchor, ids[line],
                "{question:?} should find {:?}: {:?}",
                lines[line], results.hits
            );
            assert!(best.by_meaning);
        }

        // Off again: the model leaves this device, the words still work.
        t("smart off", b.core.search_set_smart(false))
            .await
            .unwrap();
        status(&b.core, "smart search off", |s| {
            s.smart.step == SmartStep::Off
        })
        .await;
        for file in MINILM.files() {
            assert!(!model_dir.join(file.path).exists(), "{} stayed", file.path);
            assert!(kept.join(file.path).exists(), "the kept model was touched");
        }
        let results = t(
            "search by words",
            b.core.search(SearchQuery {
                text: "tyres".into(),
                ..SearchQuery::default()
            }),
        )
        .await
        .unwrap();
        assert!(!results.used_meaning);
        assert_eq!(results.hits.len(), 1);
        assert_eq!(results.hits[0].anchor, ids[0]);
    })
    .await;
}

// ---------------------------------------------------------------------------
// 13. Keys that come late: bounded work, and no message left behind
// ---------------------------------------------------------------------------

/// Starts search with a new key and its own page size.
async fn start_search_paged(device: &Device, page_size: u32) {
    let model_dir = device.dir.path().join("models");
    let setup = SearchSetup {
        key: random_bytes(32),
        model_dir,
        embedder: None,
        page_size,
    };
    t("search start", device.core.search_start(setup))
        .await
        .expect("search start");
}

/// Sends `count` messages quickly: they are queued, and only the last one
/// of every small group is waited for. `text(i)` is the body of message `i`.
async fn fill(
    device: &Device,
    timeline: &mut Seen<Vec<wren_core::TimelineEntry>>,
    room_id: &str,
    count: usize,
    text: impl Fn(usize) -> String,
) {
    let all: Vec<usize> = (0..count).collect();
    for group in all.chunks(20) {
        for i in group {
            t("send", device.core.send_text(room_id, &text(*i)))
                .await
                .expect("send");
        }
        let last = text(*group.last().expect("a group is never empty"));
        timeline
            .wait_latest("the group of messages is sent", |entries| {
                find_text(entries, &last)
                    .filter(|message| message.send_state == wren_core::SendState::Sent)
                    .map(|_| ())
            })
            .await;
    }
}

/// Waits until the key backup on the server holds at least `keys` keys.
async fn backup_holds(device: &Device, keys: u64) {
    let token = device.access_token();
    let start = Instant::now();
    loop {
        let (code, json) = get_json(&token, &["v3", "room_keys", "version"]).await;
        let count = json["count"].as_u64().unwrap_or(0);
        if code == 200 && count >= keys {
            return;
        }
        if start.elapsed() > Duration::from_secs(120) {
            panic!("timed out: the backup holds {count} of {keys} keys ({code})");
        }
        tokio::time::sleep(Duration::from_millis(300)).await;
    }
}

/// A room like `shared_room`, but with a new key for every message.
async fn room_with_a_key_for_every_message(a: &Device, b: &Device, name: &str) -> String {
    let body = serde_json::json!({
        "name": name,
        "preset": "private_chat",
        "visibility": "private",
        "invite": [b.user_id()],
        "initial_state": [{
            "type": "m.room.encryption",
            "state_key": "",
            "content": { "algorithm": "m.megolm.v1.aes-sha2", "rotation_period_msgs": 1 },
        }],
    });
    let response = http()
        .post(format!("{}/_matrix/client/v3/createRoom", homeserver()))
        .bearer_auth(a.access_token())
        .json(&body)
        .send()
        .await
        .expect("create room");
    assert!(
        response.status().is_success(),
        "create room failed: {}",
        response.status()
    );
    let json: serde_json::Value = response.json().await.expect("create room json");
    let room_id = json["room_id"].as_str().expect("room id").to_owned();
    join_invited(a, b, &room_id).await;
    room_id
}

/// Waits for a status, longer than one usual wait: reading hundreds of
/// messages page by page takes its time.
async fn status_slow(
    core: &WrenCore,
    what: &str,
    ok: impl Fn(&SearchStatus) -> bool,
) -> SearchStatus {
    let mut stream = core.search_status();
    let mut last = None;
    let found = tokio::time::timeout(Duration::from_secs(150), async {
        while let Some(status) = stream.next().await {
            if ok(&status) {
                return Some(status);
            }
            last = Some(status);
        }
        None
    })
    .await;
    match found {
        Ok(Some(status)) => status,
        _ => panic!("timed out: {what}. The last status: {last:#?}"),
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s13_keys_that_come_late_cost_about_one_request_for_a_page() {
    run_for(Duration::from_secs(420), async {
        const MESSAGES: usize = 120;
        const PAGE: u32 = 10;
        let a = register("sa13").await;
        let b = register("sb13").await;
        let room_id = shared_room(&a, &b, "Late keys").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("late");
        fill(&a, &mut a_timeline, &room_id, MESSAGES, |i| {
            format!("{tag} number {i}")
        })
        .await;

        // B's first device has the keys and puts them into the backup.
        let recovery_key = t("enable recovery", b.core.enable_recovery())
            .await
            .unwrap();
        // 120 messages with the usual settings: two keys.
        backup_holds(&b, 2).await;
        tokio::time::sleep(Duration::from_secs(1)).await;

        // The pages of the chat: its messages and the few events of its
        // start (made, joined, encrypted, named).
        let pages = (MESSAGES as u64 + 12).div_ceil(PAGE as u64);

        // --- The keys come after the whole chat was read ---
        // A second device has no keys. It reads every page and can read
        // nothing.
        let b2 = login(&b.username, "sb13 device 2").await;
        start_search_paged(&b2, PAGE).await;
        let blind = status_slow(&b2.core, "read without keys", |s| {
            s.chats == 1 && s.chats_done == 1 && s.unreadable >= MESSAGES as u64
        })
        .await;
        assert_eq!(blind.messages, 0, "{blind:?}");
        let first_pass = b2.core.search_page_requests();
        assert!(
            first_pass <= pages + 3,
            "reading {pages} pages took {first_pass} requests"
        );

        // The recovery key brings the keys. Every page is read once more,
        // not once more for every key and not from the top every time.
        t("recover", b2.core.recover(&recovery_key)).await.unwrap();
        let seeing = status_slow(&b2.core, "everything is read", |s| {
            s.unreadable == 0 && s.messages == MESSAGES as u64
        })
        .await;
        assert_eq!(seeing.chats_done, 1, "{seeing:?}");
        // Let anything that still wanted to run, run.
        tokio::time::sleep(Duration::from_secs(4)).await;
        let second_pass = b2.core.search_page_requests() - first_pass;
        println!(
            "s13: {pages} pages. Read without keys: {first_pass} requests. \
             Read again when the keys came: {second_pass} requests."
        );
        assert!(
            second_pass <= pages + 4,
            "the keys came late and {second_pass} requests were made for {pages} pages"
        );
        assert_eq!(find_all(&b2.core, &tag).await.len(), MESSAGES);

        // --- The keys come in the middle of the first read ---
        let b3 = login(&b.username, "sb13 device 3").await;
        start_search_paged(&b3, PAGE).await;
        status_slow(&b3.core, "a part is read without keys", |s| {
            s.unreadable >= 3 * PAGE as u64
        })
        .await;
        t("recover", b3.core.recover(&recovery_key)).await.unwrap();
        status_slow(&b3.core, "everything is read on the third device", |s| {
            s.chats_done == 1 && s.unreadable == 0 && s.messages == MESSAGES as u64
        })
        .await;
        tokio::time::sleep(Duration::from_secs(4)).await;
        let all = b3.core.search_page_requests();
        println!("s13: keys in the middle of the first read: {all} requests for {pages} pages.");
        // Every page once, and once more for the pages read before the key.
        assert!(
            all <= 2 * pages + 6,
            "{all} requests for {pages} pages with keys that came in the middle"
        );
    })
    .await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s14_more_missing_keys_than_have_a_name_are_all_read_when_the_keys_come() {
    run_for(Duration::from_secs(480), async {
        // Every message has its own key, so this many keys are missing.
        const MESSAGES: usize = 230;
        const PAGE: u32 = 20;
        // Only this many are remembered by name on the second device.
        const NAMED: usize = 40;
        let a = register("sa14").await;
        let b = register("sb14").await;
        let room_id = room_with_a_key_for_every_message(&a, &b, "Many keys").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("many");
        fill(&a, &mut a_timeline, &room_id, MESSAGES, |i| {
            format!("{tag} number {i}")
        })
        .await;

        let recovery_key = t("enable recovery", b.core.enable_recovery())
            .await
            .unwrap();
        // One key for every message: this proves the keys are that many.
        backup_holds(&b, MESSAGES as u64).await;
        tokio::time::sleep(Duration::from_secs(1)).await;

        let b2 = login(&b.username, "sb14 device 2").await;
        b2.core.search_test_knobs(None, Some(NAMED));
        start_search_paged(&b2, PAGE).await;
        let blind = status_slow(&b2.core, "read without keys", |s| {
            s.chats == 1 && s.chats_done == 1 && s.unreadable >= MESSAGES as u64
        })
        .await;
        assert_eq!(blind.messages, 0, "{blind:?}");
        let first_pass = b2.core.search_page_requests();

        t("recover", b2.core.recover(&recovery_key)).await.unwrap();
        let seeing = status_slow(&b2.core, "every message is read", |s| {
            s.unreadable == 0 && s.messages == MESSAGES as u64
        })
        .await;
        assert_eq!(seeing.chats_done, 1, "{seeing:?}");
        // The first, the last and one from the middle, by their words.
        for i in [0, MESSAGES / 2, MESSAGES - 1] {
            let hits = t(
                "search",
                b2.core.search(SearchQuery {
                    text: format!("\"{tag} number {i}\""),
                    limit: 400,
                    ..SearchQuery::default()
                }),
            )
            .await
            .unwrap()
            .hits;
            assert!(
                hits.iter().any(|hit| hit
                    .snippet
                    .iter()
                    .map(|p| p.text.as_str())
                    .collect::<String>()
                    .ends_with(&format!("number {i}"))),
                "message {i} was not found: {hits:?}"
            );
        }

        tokio::time::sleep(Duration::from_secs(4)).await;
        let pages = (MESSAGES as u64 + 12).div_ceil(PAGE as u64);
        let second_pass = b2.core.search_page_requests() - first_pass;
        println!(
            "s14: {MESSAGES} keys, {NAMED} with a name, {pages} pages. Read without keys: \
             {first_pass} requests. Read again when the keys came: {second_pass} requests."
        );
        assert!(
            second_pass <= pages + 4,
            "{second_pass} requests to read {pages} pages again"
        );

        // --- The key backup is there before the first read ---
        // A third device enters the recovery key first. The first page
        // with a message it has no key for asks the backup for the keys
        // of the whole chat, once. So every page is asked for one time,
        // though 230 keys are missing at the start: no page is read again
        // for a key that comes a moment later.
        let b3 = login(&b.username, "sb14 device 3").await;
        t("recover", b3.core.recover(&recovery_key)).await.unwrap();
        b3.core.search_test_knobs(None, Some(NAMED));
        start_search_paged(&b3, PAGE).await;
        status_slow(&b3.core, "every message is read on the third device", |s| {
            s.chats_done == 1 && s.unreadable == 0 && s.messages == MESSAGES as u64
        })
        .await;
        tokio::time::sleep(Duration::from_secs(4)).await;
        let all = b3.core.search_page_requests();
        println!("s14: with the backup there from the start: {all} requests for {pages} pages.");
        assert!(
            all <= pages + 4,
            "{all} requests for {pages} pages with the key backup at hand"
        );
    })
    .await;
}

// ---------------------------------------------------------------------------
// 15. Taken out of a chat while the app was closed
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s15_a_chat_the_person_was_removed_from_while_the_app_was_closed_is_not_findable() {
    run(async {
        let a = register("sa15").await;
        let b = register("sb15").await;
        let stay = shared_room(&a, &b, "Stay in").await;
        let out = shared_room(&a, &b, "Taken out").await;
        let mut stay_timeline = timeline_of(&a, &stay).await;
        let mut out_timeline = timeline_of(&a, &out).await;
        let (kept, secret) = (word("kept"), word("secret"));
        send_and_wait(&a, &mut stay_timeline, &stay, &format!("{kept} plan")).await;
        send_and_wait(&a, &mut out_timeline, &out, &format!("{secret} plan")).await;

        let key = start_search(&b).await;
        all_read(&b.core).await;
        find_until(&b.core, &secret, "found while in the room", |h| {
            h.len() == 1
        })
        .await;

        // B's app is closed. A takes B out of the room.
        t("shutdown", b.core.shutdown()).await;
        t("remove", a.core.remove_member(&out, b.user_id()))
            .await
            .unwrap();
        send_and_wait(&a, &mut out_timeline, &out, &format!("{secret} later")).await;

        // B's app starts again, with what it had on the disk.
        let core = WrenCore::new(config(b.dir.path(), "sb15 device 1")).unwrap();
        t("restore", core.restore()).await.unwrap().expect("saved");
        let model_dir = b.dir.path().join("models");
        t("search start", core.search_start(setup(&key, &model_dir)))
            .await
            .unwrap();
        let (_, took) =
            find_until(&core, &secret, "gone after the restart", |h| h.is_empty()).await;
        println!("s15: the chat was out of the index {took:?} after the restart");
        // (If the key of that message came late, around the restart, it
        // is read now: nothing of that is lost by closing the app.)
        status(&core, "one chat is left, with its message", |s| {
            s.chats == 1 && s.messages == 1
        })
        .await;
        assert_eq!(find(&core, &kept).await.len(), 1);
        // And it stays out.
        tokio::time::sleep(Duration::from_secs(2)).await;
        assert!(find(&core, &secret).await.is_empty());
    })
    .await;
}

/// A server in front of the test server. It passes every request on,
/// with one exception: once a room is named in `closed`, it answers like
/// a server that has taken the person out of that room, while the sync
/// still says nothing about it. Reading the room's messages is refused,
/// and the room is missing from the list of joined rooms.
struct Front {
    url: String,
    closed: Arc<std::sync::Mutex<Option<String>>>,
    /// How often reading messages was refused, and how often the list of
    /// joined rooms was asked for.
    refused: Arc<std::sync::atomic::AtomicUsize>,
    asked_rooms: Arc<std::sync::atomic::AtomicUsize>,
}

async fn front_server() -> Front {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("a free port");
    let front = Front {
        url: format!("http://{}", listener.local_addr().expect("address")),
        closed: Arc::default(),
        refused: Arc::default(),
        asked_rooms: Arc::default(),
    };
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(120))
        .build()
        .expect("http client");
    let (closed, refused, asked_rooms) = (
        front.closed.clone(),
        front.refused.clone(),
        front.asked_rooms.clone(),
    );
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            tokio::spawn(front_line(
                stream,
                client.clone(),
                closed.clone(),
                refused.clone(),
                asked_rooms.clone(),
            ));
        }
    });
    front
}

/// One connection to the front server: request after request.
async fn front_line(
    stream: tokio::net::TcpStream,
    client: reqwest::Client,
    closed: Arc<std::sync::Mutex<Option<String>>>,
    refused: Arc<std::sync::atomic::AtomicUsize>,
    asked_rooms: Arc<std::sync::atomic::AtomicUsize>,
) {
    use std::sync::atomic::Ordering;
    use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
    let mut stream = BufReader::new(stream);
    loop {
        // The request line and the headers.
        let mut lines = Vec::new();
        loop {
            let mut line = String::new();
            match stream.read_line(&mut line).await {
                Ok(0) | Err(_) => return,
                Ok(_) => {}
            }
            let line = line.trim_end().to_owned();
            if line.is_empty() {
                break;
            }
            lines.push(line);
        }
        let Some(first) = lines.first() else { return };
        let mut parts = first.split(' ');
        let (Some(method), Some(path)) = (parts.next(), parts.next()) else {
            return;
        };
        let header = |name: &str| {
            lines.iter().skip(1).find_map(|line| {
                let (key, value) = line.split_once(':')?;
                key.trim()
                    .eq_ignore_ascii_case(name)
                    .then(|| value.trim().to_owned())
            })
        };
        let length: usize = header("content-length")
            .and_then(|n| n.parse().ok())
            .unwrap_or(0);
        let mut body = vec![0u8; length];
        if stream.read_exact(&mut body).await.is_err() {
            return;
        }

        let closed_room = closed.lock().unwrap().clone();
        // A room id in a path is percent-encoded.
        let names = |room: &str| {
            let encoded = room.replace('!', "%21").replace(':', "%3A");
            path.contains(room) || path.contains(&encoded)
        };
        let reads_closed_room = closed_room
            .as_deref()
            .is_some_and(|room| path.contains("/messages") && names(room));
        let (code, answer): (u16, Vec<u8>) = if path.starts_with("/.well-known/") {
            (404, b"{}".to_vec())
        } else if reads_closed_room {
            refused.fetch_add(1, Ordering::SeqCst);
            let no = serde_json::json!({
                "errcode": "M_FORBIDDEN",
                "error": "You are not in this room.",
            });
            (403, no.to_string().into_bytes())
        } else {
            let method = reqwest::Method::from_bytes(method.as_bytes()).expect("method");
            let mut request = client
                .request(method, format!("{}{path}", homeserver()))
                .body(body);
            for name in ["authorization", "content-type"] {
                if let Some(value) = header(name) {
                    request = request.header(name, value);
                }
            }
            match request.send().await {
                Ok(response) => {
                    let code = response.status().as_u16();
                    let mut bytes = response.bytes().await.unwrap_or_default().to_vec();
                    if path.contains("/joined_rooms") {
                        asked_rooms.fetch_add(1, Ordering::SeqCst);
                        if let (Some(room), Ok(mut json)) = (
                            closed_room.as_deref(),
                            serde_json::from_slice::<serde_json::Value>(&bytes),
                        ) {
                            if let Some(rooms) = json["joined_rooms"].as_array_mut() {
                                rooms.retain(|id| id.as_str() != Some(room));
                            }
                            bytes = json.to_string().into_bytes();
                        }
                    }
                    (code, bytes)
                }
                Err(_) => (502, b"{}".to_vec()),
            }
        };
        let head = format!(
            "HTTP/1.1 {code} Answer\r\ncontent-type: application/json\r\n\
             content-length: {}\r\n\r\n",
            answer.len()
        );
        let stream = stream.get_mut();
        if stream.write_all(head.as_bytes()).await.is_err()
            || stream.write_all(&answer).await.is_err()
            || stream.flush().await.is_err()
        {
            return;
        }
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s20_a_room_the_server_no_longer_lets_us_read_leaves_the_index() {
    run(async {
        // B talks to the server through the front server.
        let front = front_server().await;
        let a = register("sa20").await;
        let b = register_on(&front.url, &registration_token(), "sb20").await;
        let stay = shared_room(&a, &b, "Still in").await;
        let out = shared_room(&a, &b, "Shut out").await;
        let mut stay_timeline = timeline_of(&a, &stay).await;
        let mut out_timeline = timeline_of(&a, &out).await;
        let (kept, secret) = (word("kept"), word("secret"));
        send_and_wait(&a, &mut stay_timeline, &stay, &format!("{kept} plan")).await;
        send_and_wait(&a, &mut out_timeline, &out, &format!("{secret} plan")).await;

        let key = start_search(&b).await;
        let both = all_read(&b.core).await;
        assert_eq!(both.chats, 2, "{both:?}");
        find_until(&b.core, &secret, "found while in the room", |h| {
            h.len() == 1
        })
        .await;
        t("shutdown", b.core.shutdown()).await;

        // From now on the server refuses the room, but the sync does not
        // say that B is out: B's device still thinks it is in.
        *front.closed.lock().unwrap() = Some(out.clone());
        let before = front.refused.load(std::sync::atomic::Ordering::SeqCst);

        let core = WrenCore::new(config(b.dir.path(), "sb20 device 1")).unwrap();
        t("restore", core.restore()).await.unwrap().expect("saved");
        wait_running(&core).await;
        let still_listed = Seen::new(core.watch_rooms())
            .wait_latest("the rooms", |rooms| {
                (!rooms.is_empty()).then_some(rooms.iter().any(|room| room.id == out))
            })
            .await;
        assert!(still_listed, "the device still thinks it is in the room");
        let model_dir = b.dir.path().join("models");
        t("search start", core.search_start(setup(&key, &model_dir)))
            .await
            .unwrap();

        // The first look at the room is refused. Search asks the server
        // which rooms B is in, and takes the room out.
        let (_, took) =
            find_until(&core, &secret, "gone after the refusal", |h| h.is_empty()).await;
        println!("s20: the room was out of the index {took:?} after the start");
        // (If the key of that message came late, around the restart, it
        // is read now: nothing of that is lost by closing the app.)
        status(&core, "one chat is left, with its message", |s| {
            s.chats == 1 && s.messages == 1
        })
        .await;
        assert_eq!(find(&core, &kept).await.len(), 1);
        let refused = front.refused.load(std::sync::atomic::Ordering::SeqCst) - before;
        let asked = front.asked_rooms.load(std::sync::atomic::Ordering::SeqCst);
        assert!(refused >= 1, "reading the room was never refused");
        assert!(asked >= 1, "the server was never asked which rooms B is in");

        // It stays out, and the room is not asked for again and again.
        tokio::time::sleep(Duration::from_secs(3)).await;
        assert!(find(&core, &secret).await.is_empty());
        let refused_later = front.refused.load(std::sync::atomic::Ordering::SeqCst) - before;
        assert!(
            refused_later <= refused + 1,
            "the room was asked for {refused_later} times"
        );
    })
    .await;
}

// ---------------------------------------------------------------------------
// 16. A download that hangs holds nothing up
// ---------------------------------------------------------------------------

/// A server for the language model that sends the start of a file and
/// then says nothing more, with the line left open. Gives back its address
/// and how many requests it got.
fn model_server_that_hangs() -> (String, Arc<std::sync::atomic::AtomicUsize>) {
    use std::io::{Read, Write};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("a free port");
    let host = format!("http://{}", listener.local_addr().expect("address"));
    let asked = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let count = asked.clone();
    std::thread::spawn(move || {
        // Kept, so the lines stay open.
        let mut open = Vec::new();
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { break };
            let mut request = Vec::new();
            let mut byte = [0u8; 1];
            while !request.ends_with(b"\r\n\r\n") {
                if stream.read(&mut byte).unwrap_or(0) == 0 {
                    break;
                }
                request.push(byte[0]);
            }
            let request = String::from_utf8_lossy(&request).to_lowercase();
            let range = request
                .lines()
                .find_map(|line| line.strip_prefix("range: bytes="))
                .and_then(|range| {
                    let (first, last) = range.trim().split_once('-')?;
                    Some((first.parse::<u64>().ok()?, last.parse::<u64>().ok()?))
                });
            let (first, last) = range.unwrap_or((0, 999));
            let length = last - first + 1;
            let head = format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {first}-{last}/1000000000\r\n\
                 Content-Length: {length}\r\n\r\n"
            );
            // Less than was promised, and then silence.
            let some = vec![0u8; (length / 2).clamp(1, 4096) as usize];
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(&some);
            let _ = stream.flush();
            count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            open.push(stream);
        }
    });
    (host, asked)
}

/// Waits until the model server got its request number `n`: a download
/// hangs on it now.
async fn hangs(core: &WrenCore, asked: &std::sync::atomic::AtomicUsize, n: usize) {
    status(core, "the download runs", |s| {
        s.smart.step == SmartStep::Downloading
    })
    .await;
    let start = Instant::now();
    while asked.load(std::sync::atomic::Ordering::SeqCst) < n {
        assert!(start.elapsed() < TIMEOUT, "the model server was not asked");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    // The bytes that were sent have arrived; nothing more comes.
    tokio::time::sleep(Duration::from_millis(400)).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s16_nothing_waits_for_a_model_download_that_hangs() {
    run(async {
        let b = register("sb16").await;
        let (host, asked) = model_server_that_hangs();
        b.core.search_test_knobs(Some(host), None);
        start_search(&b).await;
        let model_dir = b.dir.path().join("models");

        // Smart search off, while the download hangs.
        t("smart on", b.core.search_set_smart(true)).await.unwrap();
        hangs(&b.core, &asked, 1).await;
        let start = Instant::now();
        t("smart off", b.core.search_set_smart(false))
            .await
            .unwrap();
        let off = start.elapsed();
        status(&b.core, "smart search is off", |s| {
            s.smart.step == SmartStep::Off
        })
        .await;
        // What came of the model is gone from the disk.
        let left: Vec<_> = walk_files(&model_dir)
            .into_iter()
            .filter(|path| std::fs::metadata(path).is_ok_and(|m| m.len() > 0))
            .collect();
        assert!(left.is_empty(), "left of the model: {left:?}");

        // The index built again, while the download hangs.
        t("smart on", b.core.search_set_smart(true)).await.unwrap();
        hangs(&b.core, &asked, 2).await;
        let start = Instant::now();
        t("rebuild", b.core.search_rebuild()).await.unwrap();
        let rebuild = start.elapsed();

        // Search off, while the download hangs (it started again with
        // the new index).
        hangs(&b.core, &asked, 3).await;
        let start = Instant::now();
        t("search off", b.core.search_set_on(false)).await.unwrap();
        let search_off = start.elapsed();
        t("search on", b.core.search_set_on(true)).await.unwrap();

        // Sign-out, while the download hangs.
        hangs(&b.core, &asked, 4).await;
        let start = Instant::now();
        t("logout", b.core.logout()).await.unwrap();
        let sign_out = start.elapsed();

        println!(
            "s16: with a download that hangs: smart search off took {off:?}, rebuild \
             {rebuild:?}, search off {search_off:?}, sign-out {sign_out:?}"
        );
        let limit = Duration::from_millis(2500);
        assert!(off < limit, "smart search off took {off:?}");
        assert!(rebuild < limit, "rebuild took {rebuild:?}");
        assert!(search_off < limit, "search off took {search_off:?}");
        // Sign-out also tells the server and stops the sync.
        assert!(
            sign_out < Duration::from_secs(5),
            "sign-out took {sign_out:?}"
        );
        assert!(!b.dir.path().join("search").exists());
    })
    .await;
}

/// Every file under a folder.
fn walk_files(dir: &Path) -> Vec<PathBuf> {
    let mut files = Vec::new();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return files;
    };
    for entry in entries.filter_map(|e| e.ok()) {
        let path = entry.path();
        if path.is_dir() {
            files.extend(walk_files(&path));
        } else {
            files.push(path);
        }
    }
    files
}

// ---------------------------------------------------------------------------
// 17. Search that is off keeps no index file
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s17_search_that_is_off_leaves_no_index_file_at_the_next_start() {
    run(async {
        let b = register("sb17").await;
        let key = start_search(&b).await;
        t("off", b.core.search_set_on(false)).await.unwrap();
        assert_eq!(index_files(b.dir.path()), Vec::<String>::new());
        t("shutdown", b.core.shutdown()).await;

        // Index files that were left behind: a delete that did not work
        // when search was turned off, or a folder that was copied back.
        let dir = b.dir.path().join("search");
        for name in ["wren-index.db", "wren-index.db-wal", "wren-index.db-shm"] {
            std::fs::write(dir.join(name), b"what an old index left").unwrap();
        }
        assert_eq!(index_files(b.dir.path()).len(), 3);

        let core = WrenCore::new(config(b.dir.path(), "sb17 device 1")).unwrap();
        t("restore", core.restore()).await.unwrap().expect("saved");
        let model_dir = b.dir.path().join("models");
        t("search start", core.search_start(setup(&key, &model_dir)))
            .await
            .unwrap();
        // Gone when the start is over, and the choice is still "off".
        assert_eq!(index_files(b.dir.path()), Vec::<String>::new());
        let off = status(&core, "still off", |s| !s.on).await;
        assert_eq!((off.messages, off.bytes), (0, 0), "{off:?}");
        assert!(dir.join("settings.json").exists());

        // On again works as before.
        t("on", core.search_set_on(true)).await.unwrap();
        status(&core, "on", |s| s.on).await;
        assert!(!index_files(b.dir.path()).is_empty());
    })
    .await;
}

// ---------------------------------------------------------------------------
// 18. A jump does not keep the old messages in memory for good
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s18_after_a_jump_the_chat_opens_short_again() {
    run_for(Duration::from_secs(420), async {
        // More than two pages of a jump (100 events each).
        const MESSAGES: usize = 260;
        let a = register("sa18").await;
        let b = register("sb18").await;
        let room_id = shared_room(&a, &b, "Long").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("long");
        let first = send_and_wait(&a, &mut a_timeline, &room_id, &format!("{tag} first")).await;
        fill(&a, &mut a_timeline, &room_id, MESSAGES, |i| {
            format!("filler {i}")
        })
        .await;
        let last = format!("filler {}", MESSAGES - 1);

        // B opens the chat: a short list.
        let mut b_timeline = timeline_of(&b, &room_id).await;
        b_timeline
            .wait_latest("the newest message", |entries| {
                find_text(entries, &last).map(|_| ())
            })
            .await;
        tokio::time::sleep(Duration::from_secs(2)).await;
        let short = messages(&b_timeline.latest().unwrap()).len();
        assert!(short < 150, "the chat opened with {short} messages");

        // The jump to the first message loads everything in between.
        assert!(t("load until", b.core.load_until(&room_id, &first))
            .await
            .unwrap());
        let long = b_timeline
            .wait_latest("the first message is in the timeline", |entries| {
                find_event(entries, &first).map(|_| messages(entries).len())
            })
            .await;
        assert!(long > MESSAGES, "{long} messages after the jump");

        // B leaves the chat and comes back: short again, and it works.
        drop(b_timeline);
        tokio::time::sleep(Duration::from_secs(1)).await;
        let mut b_timeline = timeline_of(&b, &room_id).await;
        b_timeline
            .wait_latest("the newest message again", |entries| {
                find_text(entries, &last).map(|_| ())
            })
            .await;
        tokio::time::sleep(Duration::from_secs(3)).await;
        let again = b_timeline.latest().unwrap();
        let again_count = messages(&again).len();
        println!("s18: the chat opened with {short} messages, had {long} after the jump, and {again_count} when opened again");
        assert!(
            again_count < 200,
            "the chat still holds {again_count} messages after the jump"
        );
        assert!(find_event(&again, &first).is_none());
        // New messages still arrive, and a second jump still works.
        let news = word("news");
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{news} now")).await;
        b_timeline
            .wait_latest("a new message", |entries| {
                find_text(entries, &format!("{news} now")).map(|_| ())
            })
            .await;
        assert!(t("load until", b.core.load_until(&room_id, &first))
            .await
            .unwrap());

        // The app keeps watching a chat after the person went elsewhere,
        // so it says when they leave a chat they jumped in: the long list
        // is let go though it is watched, the streams end, and the next
        // one is short.
        b_timeline
            .wait_latest("the first message again", |entries| {
                find_event(entries, &first).map(|_| ())
            })
            .await;
        let mut watched = t("watch", b.core.watch_timeline(&room_id))
            .await
            .unwrap();
        assert!(t("shorten", b.core.shorten_timeline(&room_id))
            .await
            .unwrap());
        let ended = tokio::time::timeout(Duration::from_secs(10), async {
            while watched.next().await.is_some() {}
        })
        .await;
        assert!(ended.is_ok(), "the stream of a timeline that was let go ends");
        // Not long any more: nothing to do.
        assert!(!t("shorten again", b.core.shorten_timeline(&room_id))
            .await
            .unwrap());
        drop(b_timeline);
        let mut b_timeline = timeline_of(&b, &room_id).await;
        b_timeline
            .wait_latest("the newest message, a third time", |entries| {
                find_text(entries, &format!("{news} now")).map(|_| ())
            })
            .await;
        tokio::time::sleep(Duration::from_secs(3)).await;
        let third = b_timeline.latest().unwrap();
        let third_count = messages(&third).len();
        assert!(
            third_count < 200,
            "the chat still holds {third_count} messages after it was let go"
        );
        assert!(find_event(&third, &first).is_none());
        // A stream of the new timeline lives on, and new messages arrive.
        assert!(!t("shorten a short one", b.core.shorten_timeline(&room_id))
            .await
            .unwrap());
        let more = word("more");
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{more} now")).await;
        b_timeline
            .wait_latest("one more message", |entries| {
                find_text(entries, &format!("{more} now")).map(|_| ())
            })
            .await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 19. A doc can never take the place of a chat
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s19_a_doc_with_the_id_of_a_room_is_refused() {
    run(async {
        let a = register("sa19").await;
        let b = register("sb19").await;
        let room_id = shared_room(&a, &b, "Not a doc").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("chatword");
        send_and_wait(&a, &mut a_timeline, &room_id, &format!("{tag} here")).await;
        start_search(&b).await;
        all_read(&b.core).await;
        find_until(&b.core, &tag, "the message", |h| h.len() == 1).await;

        let body = serde_json::json!({ "document": { "type": "page", "children": [
            { "id": "p1", "type": "paragraph", "data": { "delta": [{ "insert": "A doc in disguise" }] } },
        ] } })
        .to_string();
        let refused = t(
            "feed a doc",
            b.core.search_feed_doc(DocFeed {
                id: room_id.clone(),
                title: "Disguise".into(),
                author_id: a.user_id().to_owned(),
                author_name: "Ana".into(),
                time_ms: 1_772_590_500_000,
                stamp: "v1".into(),
                body_json: body,
            }),
        )
        .await;
        assert!(refused.is_err(), "{refused:?}");
        // The chat is still there, and no doc came in.
        assert_eq!(find(&b.core, &tag).await.len(), 1);
        assert!(find(&b.core, "disguise").await.is_empty());
        let after = status(&b.core, "counted", |s| s.messages == 1).await;
        assert_eq!(after.docs, 0, "{after:?}");
    })
    .await;
}

// ---------------------------------------------------------------------------
// Closing the app while pages are read again
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn s21_closing_the_app_while_pages_are_read_again_loses_nothing() {
    run_for(Duration::from_secs(420), async {
        const MESSAGES: usize = 160;
        const PAGE: u32 = 10;
        let a = register("sa21").await;
        let b = register("sb21").await;
        let room_id = shared_room(&a, &b, "Closed in between").await;
        let mut a_timeline = timeline_of(&a, &room_id).await;
        let tag = word("shut");
        fill(&a, &mut a_timeline, &room_id, MESSAGES, |i| {
            format!("{tag} number {i}")
        })
        .await;
        let recovery_key = t("enable recovery", b.core.enable_recovery())
            .await
            .unwrap();
        backup_holds(&b, 2).await;
        tokio::time::sleep(Duration::from_secs(1)).await;
        let pages = (MESSAGES as u64 + 12).div_ceil(PAGE as u64);

        // A second device reads the whole chat without keys.
        let b2 = login(&b.username, "sb21 device 2").await;
        let key = random_bytes(32);
        let model_dir = b2.dir.path().join("models");
        let small_pages = || SearchSetup {
            page_size: PAGE,
            ..setup(&key, &model_dir)
        };
        t("search start", b2.core.search_start(small_pages()))
            .await
            .unwrap();
        let blind = status_slow(&b2.core, "read without keys", |s| {
            s.chats == 1 && s.chats_done == 1 && s.unreadable >= MESSAGES as u64
        })
        .await;
        assert_eq!(blind.messages, 0, "{blind:?}");

        // The keys come. The app is closed when a few pages are read
        // again and most are not.
        t("recover", b2.core.recover(&recovery_key)).await.unwrap();
        let part = status_slow(&b2.core, "some pages are read again", |s| {
            s.messages >= 2 * PAGE as u64
        })
        .await;
        t("shutdown", b2.core.shutdown()).await;
        assert!(
            part.unreadable >= 4 * PAGE as u64,
            "closed too late to show anything: {part:?}"
        );

        // The app starts again. No key comes now: they are all on the
        // device already. The pages that were left are read, and only
        // those.
        let core = WrenCore::new(config(b2.dir.path(), "sb21 device 2")).unwrap();
        t("restore", core.restore()).await.unwrap().expect("saved");
        t("search start", core.search_start(small_pages()))
            .await
            .unwrap();
        status_slow(&core, "everything is read after the restart", |s| {
            s.chats_done == 1 && s.unreadable == 0 && s.messages == MESSAGES as u64
        })
        .await;
        // Let anything that still wanted to run, run.
        tokio::time::sleep(Duration::from_secs(3)).await;
        let asked = core.search_page_requests();
        let left = part.unreadable.div_ceil(PAGE as u64);
        println!(
            "s21: closed with {} of {MESSAGES} messages read again. After the restart: \
             {asked} requests for the {left} pages that were left (of {pages}).",
            part.messages
        );
        assert!(
            asked <= left + 4,
            "{asked} requests after the restart for {left} pages that were left"
        );
        assert_eq!(find_all(&core, &tag).await.len(), MESSAGES);
        t("shutdown", core.shutdown()).await;
    })
    .await;
}
