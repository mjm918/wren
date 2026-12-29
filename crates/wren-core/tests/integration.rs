//! End-to-end tests against a real homeserver (Tuwunel in the dev setup).
//!
//! Server: `WREN_TEST_HOMESERVER` (default `http://127.0.0.1:8008`).
//! Sign-up token: `WREN_TEST_REG_TOKEN` (default `wren-dev-token`).
//! Every run makes fresh users (`wren_<tag>_<random>`) and temp data folders.
//!
//! One test (call tickets) needs the full local stack with LiveKit:
//! `WREN_TEST_CALL_HOMESERVER` (default `http://localhost:8009`) and
//! `WREN_TEST_CALL_REG_TOKEN` (default: read from
//! `wren/server/.local/secrets.env`).

mod common;

use std::os::unix::fs::PermissionsExt;

use common::*;
use wren_core::{
    AppEventUpdate, MessageContent, RecoveryState, SendState, SyncState, TimelineEntry,
    VerificationEvent, VerificationState, WrenCore, WrenError,
};

// ---------------------------------------------------------------------------
// 1. Register, sign in, restore
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t01_register_login_restore() {
    run(async {
        let hs = homeserver();
        let (core, dir) = new_core("first device");

        // Nothing saved yet.
        assert_eq!(t("restore", core.restore()).await.unwrap(), None);
        assert_eq!(core.account(), None);

        let methods = t("login methods", core.login_methods(&hs)).await.unwrap();
        assert!(methods.password, "the dev server offers password sign-in");

        // Sign up.
        let username = random_username("reg");
        let account = t(
            "register",
            core.register_with_token(&hs, &username, PASSWORD, &registration_token()),
        )
        .await
        .unwrap();
        assert!(
            account.user_id.starts_with(&format!("@{username}:")),
            "{account:?}"
        );
        assert!(!account.device_id.is_empty());
        assert!(account.homeserver.starts_with("http"));
        assert_eq!(core.account(), Some(account.clone()));
        wait_running(&core).await;

        // The session file is there and private.
        let session_file = dir.path().join("session.json");
        let mode = std::fs::metadata(&session_file)
            .unwrap()
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o600);
        assert!(dir.path().join("store").is_dir());

        // A second sign-in on the same core is refused.
        let again = t(
            "second login",
            core.login_password(&hs, &username, PASSWORD),
        )
        .await;
        assert_eq!(again, Err(WrenError::AlreadyLoggedIn));

        // The display name can be set and is remembered.
        t("set name", core.set_display_name("Reg Tester"))
            .await
            .unwrap();
        assert_eq!(
            core.account().unwrap().display_name.as_deref(),
            Some("Reg Tester")
        );

        // OpenID token for other services.
        let openid = t("openid", core.request_openid_token()).await.unwrap();
        assert!(!openid.access_token.is_empty());
        assert_eq!(openid.token_type, "Bearer");
        assert!(account
            .user_id
            .ends_with(&format!(":{}", openid.matrix_server_name)));
        assert!(openid.expires_in_secs > 0);

        // Stop, then come back from disk with a new core.
        t("shutdown after register", core.shutdown()).await;
        assert_eq!(core.account(), None);
        drop(core);

        let core = WrenCore::new(config(dir.path(), "first device")).unwrap();
        let restored = t("restore", core.restore())
            .await
            .unwrap()
            .expect("a saved session");
        assert_eq!(restored.user_id, account.user_id);
        assert_eq!(restored.device_id, account.device_id);
        assert_eq!(restored.display_name.as_deref(), Some("Reg Tester"));
        wait_running(&core).await;
        // Restoring twice is harmless.
        assert_eq!(
            t("restore again", core.restore()).await.unwrap(),
            Some(restored.clone())
        );
        t("shutdown after restore", core.shutdown()).await;

        // Password sign-in on a second device.
        let second = login(&username, "second device").await;
        assert_eq!(second.account.user_id, account.user_id);
        assert_ne!(second.account.device_id, account.device_id);
        assert_eq!(second.account.display_name.as_deref(), Some("Reg Tester"));
        t("shutdown second device", second.core.shutdown()).await;

        // Wrong password.
        let (other, other_dir) = new_core("wrong password");
        let wrong = t(
            "wrong password",
            other.login_password(&hs, &username, "nope-nope"),
        )
        .await;
        assert_eq!(wrong, Err(WrenError::WrongCredentials));
        assert_eq!(wrong.unwrap_err().to_string(), "Wrong name or password.");
        assert_eq!(other.account(), None);
        assert!(!other_dir.path().join("session.json").exists());
        assert!(!other_dir.path().join("store").exists());

        // Name already taken.
        let taken = t(
            "taken name",
            other.register_with_token(&hs, &username, PASSWORD, &registration_token()),
        )
        .await;
        assert_eq!(taken, Err(WrenError::UserNameTaken));

        // Wrong sign-up token.
        let bad_token = t(
            "bad token",
            other.register_with_token(&hs, &random_username("reg"), PASSWORD, "not-the-token"),
        )
        .await;
        assert_eq!(bad_token, Err(WrenError::BadRegistrationToken));

        // After the failures the same core can still sign in.
        let ok = t(
            "login after failures",
            other.login_password(&hs, &username, PASSWORD),
        )
        .await;
        assert_eq!(ok.unwrap().user_id, account.user_id);
        t("shutdown after failures", other.shutdown()).await;

        // A server that is not there.
        let (offline, _offline_dir) = new_core("offline");
        let unreachable = t(
            "unreachable",
            offline.login_password("http://127.0.0.1:9", "x", "y"),
        )
        .await;
        assert!(
            matches!(unreachable, Err(WrenError::Network { .. })),
            "{unreachable:?}"
        );
    })
    .await;
}

// ---------------------------------------------------------------------------
// 2. Two users, encrypted room
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t02_encrypted_room_between_two_users() {
    run(async {
        let a = register("a2").await;
        let b = register("b2").await;

        let mut b_rooms = Seen::new(b.core.watch_rooms());
        // The room list starts with what is there now: nothing.
        b_rooms
            .wait_any("first (empty) room list", |rooms| {
                rooms.is_empty().then_some(())
            })
            .await;

        let room_name = format!("Team {}", random_hex(3));
        let room_id = t(
            "create room",
            a.core
                .create_room(&room_name, vec![b.user_id().to_owned()], None),
        )
        .await
        .unwrap();

        // B sees the invite in its room list.
        let invite = b_rooms
            .wait_latest("B sees the invite", |rooms| {
                rooms
                    .iter()
                    // The invite can show up a moment before its details.
                    .find(|room| room.id == room_id && room.is_invite && room.name == room_name)
                    .cloned()
            })
            .await;
        assert_eq!(invite.name, room_name);
        assert!(!invite.is_direct);

        // A's own list has the room: encrypted, not an invite.
        let mut a_rooms = Seen::new(a.core.watch_rooms());
        let mine = a_rooms
            .wait_latest("A sees its room", |rooms| {
                rooms
                    .iter()
                    .find(|room| room.id == room_id && room.is_encrypted)
                    .cloned()
            })
            .await;
        assert_eq!(mine.name, room_name);
        assert!(!mine.is_invite);
        assert_eq!(mine.room_type, None);

        // B accepts.
        t("accept", b.core.accept_invite(&room_id)).await.unwrap();
        let joined = b_rooms
            .wait_latest("B joined", |rooms| {
                rooms
                    .iter()
                    .find(|room| room.id == room_id && !room.is_invite && room.is_encrypted)
                    .cloned()
            })
            .await;
        assert_eq!(joined.name, room_name);
        a_rooms
            .wait_latest("A sees two members", |rooms| {
                rooms
                    .iter()
                    .any(|room| room.id == room_id && room.joined_members == 2)
                    .then_some(())
            })
            .await;

        // A sends. Its own timeline shows "sending", then "sent".
        let mut a_timeline = Seen::new(
            t("timeline", a.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let mut b_timeline = Seen::new(
            t("timeline", b.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let body = format!("hello B {}", random_hex(4));
        t("send", a.core.send_text(&room_id, &body)).await.unwrap();

        let (item_id, event_id) = a_timeline
            .wait_latest("A's message is sent", |entries| {
                find_text(entries, &body)
                    .filter(|m| m.send_state == SendState::Sent)
                    .and_then(|m| m.event_id.clone().map(|event_id| (m.id.clone(), event_id)))
            })
            .await;
        let states: Vec<SendState> = a_timeline
            .all()
            .iter()
            .filter_map(|entries| {
                find_text(entries, &body).map(|m| (m.id.clone(), m.send_state.clone()))
            })
            .map(|(id, state)| {
                assert_eq!(id, item_id, "the item keeps its id from sending to sent");
                state
            })
            .collect();
        assert_eq!(states.first(), Some(&SendState::Sending), "{states:?}");
        assert_eq!(states.last(), Some(&SendState::Sent), "{states:?}");
        let first_sent = states.iter().position(|s| *s == SendState::Sent).unwrap();
        assert!(
            states[first_sent..].iter().all(|s| *s == SendState::Sent),
            "{states:?}"
        );
        let own = a_timeline.latest().unwrap();
        let own = find_text(&own, &body).unwrap();
        assert!(own.is_own);
        assert_eq!(own.sender_id, a.user_id());

        // B can read it.
        let received = b_timeline
            .wait_latest("B reads the message", |entries| {
                find_text(entries, &body).cloned()
            })
            .await;
        assert_eq!(received.event_id.as_deref(), Some(event_id.as_str()));
        assert_eq!(received.sender_id, a.user_id());
        assert!(!received.is_own);
        assert_eq!(received.send_state, SendState::Sent);
        assert!(received.timestamp_ms > 1_600_000_000_000);

        // On the server the event is encrypted and the text is not in it.
        let raw = raw_event(&a.access_token(), &room_id, &event_id).await;
        assert_eq!(raw["type"], "m.room.encrypted", "{raw}");
        assert_eq!(raw["content"]["algorithm"], "m.megolm.v1.aes-sha2");
        assert!(!raw.to_string().contains(&body));

        // And B answers; A can read that too.
        let answer = format!("hello A {}", random_hex(4));
        send_and_wait(&b, &mut b_timeline, &room_id, &answer).await;
        a_timeline
            .wait_latest("A reads the answer", |entries| {
                find_text(entries, &answer).map(|_| ())
            })
            .await;

        // The room list shows the last message.
        a_rooms
            .wait_latest("last message preview", |rooms| {
                rooms
                    .iter()
                    .find(|room| room.id == room_id)
                    .and_then(|room| room.last_message.clone())
                    .filter(|preview| preview.text == answer && preview.sender_id == b.user_id())
            })
            .await;

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 3. Reactions, edit, redact, reply, read receipts, typing, unread counts
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t03_reactions_edit_redact_reply_receipts_typing_unread() {
    run(async {
        let a = register("a3").await;
        let b = register("b3").await;
        t("name", a.core.set_display_name("Ana Three"))
            .await
            .unwrap();
        t("name", b.core.set_display_name("Ben Three"))
            .await
            .unwrap();
        let room_id = shared_room(&a, &b, "Reactions").await;

        let mut a_timeline = Seen::new(
            t("timeline", a.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let mut b_rooms = Seen::new(b.core.watch_rooms());

        // --- unread counts and the room list preview (B has not opened the room)
        let one = send_and_wait(&a, &mut a_timeline, &room_id, "one").await;
        let two = send_and_wait(&a, &mut a_timeline, &room_id, "two").await;
        let unread = b_rooms
            .wait_latest("B has unread messages", |rooms| {
                rooms
                    .iter()
                    .find(|room| room.id == room_id)
                    .filter(|room| {
                        room.unread_messages >= 1
                            && room.last_message.as_ref().is_some_and(|m| m.text == "two")
                    })
                    .cloned()
            })
            .await;
        let preview = unread.last_message.unwrap();
        assert_eq!(preview.sender_id, a.user_id());
        assert_eq!(preview.sender_name, "Ana Three");
        assert!(preview.timestamp_ms > 1_600_000_000_000);

        // --- B opens the room and reads
        let mut b_timeline = Seen::new(
            t("timeline", b.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let b_two_item = b_timeline
            .wait_latest("B sees both messages", |entries| {
                find_text(entries, "one")?;
                find_text(entries, "two").map(|m| m.id.clone())
            })
            .await;
        // Oldest first.
        let snapshot = b_timeline.latest().unwrap();
        let bodies: Vec<&str> = messages(&snapshot)
            .into_iter()
            .filter_map(text_of)
            .collect();
        assert_eq!(bodies, vec!["one", "two"]);
        assert_eq!(
            find_text(&snapshot, "one").unwrap().sender_name,
            "Ana Three"
        );
        // The timeline also has a day divider.
        assert!(snapshot
            .iter()
            .any(|e| matches!(e, TimelineEntry::DayDivider { .. })));

        t("mark read", b.core.mark_read(&room_id)).await.unwrap();
        b_rooms
            .wait_latest("B has nothing unread", |rooms| {
                rooms
                    .iter()
                    .any(|room| {
                        room.id == room_id && room.unread_messages == 0 && room.unread_mentions == 0
                    })
                    .then_some(())
            })
            .await;
        // A sees B's read receipt on the newest message.
        a_timeline
            .wait_latest("A sees B's read receipt", |entries| {
                find_event(entries, &two)
                    .filter(|m| m.read_by == vec![b.user_id().to_owned()])
                    .map(|_| ())
            })
            .await;
        assert!(find_event(&a_timeline.latest().unwrap(), &one)
            .unwrap()
            .read_by
            .is_empty());

        // --- reactions
        let b_one_item = find_text(&b_timeline.latest().unwrap(), "one")
            .unwrap()
            .id
            .clone();
        t("react", b.core.toggle_reaction(&room_id, &b_one_item, "👍"))
            .await
            .unwrap();
        a_timeline
            .wait_latest("A sees B's reaction", |entries| {
                let m = find_event(entries, &one)?;
                (m.reactions.len() == 1
                    && m.reactions[0].key == "👍"
                    && m.reactions[0].count == 1
                    && !m.reactions[0].by_me)
                    .then_some(())
            })
            .await;
        b_timeline
            .wait_latest("B sees its own reaction", |entries| {
                let m = find_event(entries, &one)?;
                (m.reactions.len() == 1 && m.reactions[0].count == 1 && m.reactions[0].by_me)
                    .then_some(())
            })
            .await;
        // A adds the same one (by event id this time).
        t("react", a.core.toggle_reaction(&room_id, &one, "👍"))
            .await
            .unwrap();
        b_timeline
            .wait_latest("two people reacted", |entries| {
                let m = find_event(entries, &one)?;
                (m.reactions.len() == 1 && m.reactions[0].count == 2 && m.reactions[0].by_me)
                    .then_some(())
            })
            .await;
        // B takes its reaction back.
        t(
            "unreact",
            b.core.toggle_reaction(&room_id, &b_one_item, "👍"),
        )
        .await
        .unwrap();
        a_timeline
            .wait_latest("only A's reaction is left", |entries| {
                let m = find_event(entries, &one)?;
                (m.reactions.len() == 1 && m.reactions[0].count == 1 && m.reactions[0].by_me)
                    .then_some(())
            })
            .await;
        b_timeline
            .wait_latest("B's reaction is gone", |entries| {
                let m = find_event(entries, &one)?;
                (m.reactions.len() == 1 && m.reactions[0].count == 1 && !m.reactions[0].by_me)
                    .then_some(())
            })
            .await;

        // --- edit
        let a_one_item = find_event(&a_timeline.latest().unwrap(), &one)
            .unwrap()
            .id
            .clone();
        t(
            "edit",
            a.core.edit_text(&room_id, &a_one_item, "one (edited)"),
        )
        .await
        .unwrap();
        for (who, timeline) in [("A", &mut a_timeline), ("B", &mut b_timeline)] {
            timeline
                .wait_latest(&format!("{who} sees the edit"), |entries| {
                    let m = find_event(entries, &one)?;
                    (text_of(m) == Some("one (edited)") && m.is_edited).then_some(())
                })
                .await;
        }
        assert!(
            !find_event(&b_timeline.latest().unwrap(), &two)
                .unwrap()
                .is_edited
        );
        // Only the author can edit.
        let not_mine = t(
            "edit by B",
            b.core.edit_text(&room_id, &b_one_item, "hacked"),
        )
        .await;
        assert!(not_mine.is_err());

        // --- reply
        t("reply", b.core.send_reply(&room_id, &two, "reply to two"))
            .await
            .unwrap();
        let reply = a_timeline
            .wait_latest("A sees the reply with its preview", |entries| {
                find_text(entries, "reply to two")
                    .filter(|m| m.reply_to.as_ref().is_some_and(|r| !r.text.is_empty()))
                    .cloned()
            })
            .await;
        let quoted = reply.reply_to.unwrap();
        assert_eq!(quoted.event_id, two);
        assert_eq!(quoted.sender_name, "Ana Three");
        assert_eq!(quoted.text, "two");
        assert_eq!(reply.sender_name, "Ben Three");
        assert!(find_text(&a_timeline.latest().unwrap(), "one (edited)")
            .unwrap()
            .reply_to
            .is_none());

        // --- redact
        t("redact", a.core.redact(&room_id, &two, Some("oops".into())))
            .await
            .unwrap();
        for (who, timeline) in [("A", &mut a_timeline), ("B", &mut b_timeline)] {
            timeline
                .wait_latest(&format!("{who} sees the deleted message"), |entries| {
                    (find_event(entries, &two)?.content == MessageContent::Redacted).then_some(())
                })
                .await;
        }
        assert_eq!(
            find_event(&b_timeline.latest().unwrap(), &two).unwrap().id,
            b_two_item,
            "a deleted message keeps its place"
        );

        // --- typing
        let mut a_typing = Seen::new(t("typing", a.core.watch_typing(&room_id)).await.unwrap());
        a_typing
            .wait_any("typing starts empty", |names| {
                names.is_empty().then_some(())
            })
            .await;
        t("typing on", b.core.set_typing(&room_id, true))
            .await
            .unwrap();
        a_typing
            .wait_latest("A sees B typing", |names| {
                (names == &["Ben Three".to_owned()]).then_some(())
            })
            .await;
        t("typing off", b.core.set_typing(&room_id, false))
            .await
            .unwrap();
        a_typing
            .wait_latest("B stopped typing", |names| names.is_empty().then_some(()))
            .await;
        // Nobody sees themself typing.
        let mut b_typing = Seen::new(t("typing", b.core.watch_typing(&room_id)).await.unwrap());
        t("typing on", b.core.set_typing(&room_id, true))
            .await
            .unwrap();
        a_typing
            .wait_latest("A sees B typing again", |names| {
                (!names.is_empty()).then_some(())
            })
            .await;
        assert!(b_typing.all().iter().all(|names| names.is_empty()));
        t("typing off", b.core.set_typing(&room_id, false))
            .await
            .unwrap();
        a_typing
            .wait_latest("B stopped typing", |names| names.is_empty().then_some(()))
            .await;
        b_typing
            .wait_any("B's own list", |names| names.is_empty().then_some(()))
            .await;

        // --- bad input
        assert!(matches!(
            a.core.send_text(&room_id, "   ").await,
            Err(WrenError::InvalidInput { .. })
        ));
        assert!(matches!(
            a.core.send_text("not a room", "hi").await,
            Err(WrenError::InvalidInput { .. })
        ));
        assert!(matches!(
            a.core.send_text("!nope:localhost", "hi").await,
            Err(WrenError::NotFound { .. })
        ));
        assert!(matches!(
            a.core.toggle_reaction(&room_id, "no-such-item", "👍").await,
            Err(WrenError::NotFound { .. })
        ));

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 4. Direct chats, people search, members
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t04_dm_search_members() {
    run(async {
        let a = register("a4").await;
        let b = register("b4").await;
        let b_name = format!("Ben {}", random_hex(3));
        t("name", b.core.set_display_name(&b_name)).await.unwrap();

        let mut a_rooms = Seen::new(a.core.watch_rooms());
        let mut b_rooms = Seen::new(b.core.watch_rooms());

        // --- a new direct chat
        let dm = t("create dm", a.core.create_dm(b.user_id())).await.unwrap();
        let summary = a_rooms
            .wait_latest("A sees the direct chat", |rooms| {
                rooms
                    .iter()
                    .find(|room| room.id == dm && room.is_direct && room.is_encrypted)
                    .cloned()
            })
            .await;
        assert_eq!(summary.dm_user_id.as_deref(), Some(b.user_id()));
        assert!(!summary.is_invite);

        // --- asking again gives the same room
        assert_eq!(
            t("create dm again", a.core.create_dm(b.user_id()))
                .await
                .unwrap(),
            dm
        );

        // --- B sees the invite as a direct chat from A
        let invite = b_rooms
            .wait_latest("B sees the invite", |rooms| {
                // The invite can show up a moment before its details.
                rooms
                    .iter()
                    .find(|room| room.id == dm && room.is_invite && room.is_direct)
                    .cloned()
            })
            .await;
        assert!(invite.is_direct, "{invite:?}");
        assert_eq!(invite.dm_user_id.as_deref(), Some(a.user_id()));

        // --- B "starts" a chat with A: it takes the invite, no second room
        assert_eq!(
            t("B create dm", b.core.create_dm(a.user_id()))
                .await
                .unwrap(),
            dm
        );
        let joined = b_rooms
            .wait_latest("B is in the direct chat", |rooms| {
                rooms
                    .iter()
                    .find(|room| room.id == dm && !room.is_invite && room.is_direct)
                    .cloned()
            })
            .await;
        assert_eq!(joined.dm_user_id.as_deref(), Some(a.user_id()));
        assert_eq!(
            t("B create dm again", b.core.create_dm(a.user_id()))
                .await
                .unwrap(),
            dm
        );
        a_rooms
            .wait_latest("A sees B joined", |rooms| {
                rooms
                    .iter()
                    .any(|room| room.id == dm && room.joined_members == 2)
                    .then_some(())
            })
            .await;
        assert_eq!(
            t("A create dm again", a.core.create_dm(b.user_id()))
                .await
                .unwrap(),
            dm
        );
        // Exactly one direct chat on both sides.
        for rooms in [a_rooms.latest().unwrap(), b_rooms.latest().unwrap()] {
            assert_eq!(
                rooms.iter().filter(|room| room.is_direct).count(),
                1,
                "{rooms:?}"
            );
        }
        // No chat with yourself.
        assert!(matches!(
            a.core.create_dm(a.user_id()).await,
            Err(WrenError::InvalidInput { .. })
        ));

        // --- the direct chat works and is encrypted
        let mut a_timeline = Seen::new(t("timeline", a.core.watch_timeline(&dm)).await.unwrap());
        let mut b_timeline = Seen::new(t("timeline", b.core.watch_timeline(&dm)).await.unwrap());
        let event_id = send_and_wait(&a, &mut a_timeline, &dm, "psst").await;
        b_timeline
            .wait_latest("B reads the DM", |entries| {
                find_text(entries, "psst").map(|_| ())
            })
            .await;
        let raw = raw_event(&a.access_token(), &dm, &event_id).await;
        assert_eq!(raw["type"], "m.room.encrypted");

        // --- members
        let members = t("members", a.core.room_members(&dm)).await.unwrap();
        assert_eq!(members.len(), 2, "{members:?}");
        let me = members.iter().find(|m| m.user_id == a.user_id()).unwrap();
        let other = members.iter().find(|m| m.user_id == b.user_id()).unwrap();
        assert!(me.is_joined && !me.is_invited);
        assert!(other.is_joined && !other.is_invited);
        assert_eq!(other.display_name.as_deref(), Some(b_name.as_str()));
        assert!(me.power_level >= 100, "{me:?}");

        // --- people search
        let found = t("search", a.core.search_users(&b.username, 10))
            .await
            .unwrap();
        let hit = found.iter().find(|user| user.user_id == b.user_id());
        assert!(hit.is_some(), "search for {} gave {found:?}", b.username);
        assert_eq!(hit.unwrap().display_name.as_deref(), Some(b_name.as_str()));
        let by_name = t("search by name", a.core.search_users(&b_name, 10))
            .await
            .unwrap();
        assert!(
            by_name.iter().any(|user| user.user_id == b.user_id()),
            "{by_name:?}"
        );
        let nobody = t("search", a.core.search_users("zz-nobody-zz-91827", 10))
            .await
            .unwrap();
        assert!(nobody.is_empty());

        // --- a typed room, a later invite, join by id, leave
        let room_type = wren_core::app_type("tasks");
        let room = t(
            "create room",
            a.core.create_room("Tasks", vec![], Some(room_type.clone())),
        )
        .await
        .unwrap();
        let typed = a_rooms
            .wait_latest("A sees the typed room", |rooms| {
                rooms
                    .iter()
                    .find(|r| r.id == room && r.is_encrypted)
                    .cloned()
            })
            .await;
        assert_eq!(typed.room_type.as_deref(), Some(room_type.as_str()));
        assert_eq!(typed.name, "Tasks");
        assert!(!typed.is_direct);
        assert_eq!(typed.dm_user_id, None);
        assert_eq!(typed.joined_members, 1);

        t("invite", a.core.invite(&room, b.user_id()))
            .await
            .unwrap();
        let invited = t("members", a.core.room_members(&room)).await.unwrap();
        let b_member = invited.iter().find(|m| m.user_id == b.user_id()).unwrap();
        assert!(b_member.is_invited && !b_member.is_joined, "{invited:?}");

        let seen = b_rooms
            .wait_latest("B sees the second invite", |rooms| {
                rooms
                    .iter()
                    .find(|r| r.id == room && r.is_invite && r.room_type.is_some())
                    .cloned()
            })
            .await;
        assert!(!seen.is_direct);
        assert_eq!(seen.room_type.as_deref(), Some(room_type.as_str()));
        assert_eq!(t("join", b.core.join_room(&room)).await.unwrap(), room);
        b_rooms
            .wait_latest("B joined the typed room", |rooms| {
                rooms
                    .iter()
                    .any(|r| r.id == room && !r.is_invite)
                    .then_some(())
            })
            .await;
        a_rooms
            .wait_latest("A sees two members", |rooms| {
                rooms
                    .iter()
                    .any(|r| r.id == room && r.joined_members == 2)
                    .then_some(())
            })
            .await;

        t("leave", b.core.leave_room(&room)).await.unwrap();
        b_rooms
            .wait_latest("the room is gone from B's list", |rooms| {
                rooms.iter().all(|r| r.id != room).then_some(())
            })
            .await;
        a_rooms
            .wait_latest("A sees one member", |rooms| {
                rooms
                    .iter()
                    .any(|r| r.id == room && r.joined_members == 1)
                    .then_some(())
            })
            .await;
        let after = t("members", a.core.room_members(&room)).await.unwrap();
        assert_eq!(after.len(), 1, "{after:?}");
        assert_eq!(after[0].user_id, a.user_id());

        // B can say no to an invite the same way.
        let third = t(
            "create",
            a.core
                .create_room("No thanks", vec![b.user_id().to_owned()], None),
        )
        .await
        .unwrap();
        b_rooms
            .wait_latest("B sees the third invite", |rooms| {
                rooms
                    .iter()
                    .any(|r| r.id == third && r.is_invite)
                    .then_some(())
            })
            .await;
        t("decline", b.core.leave_room(&third)).await.unwrap();
        b_rooms
            .wait_latest("the invite is gone", |rooms| {
                rooms.iter().all(|r| r.id != third).then_some(())
            })
            .await;

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 5. Files and voice messages
// ---------------------------------------------------------------------------

/// A real 1x1 PNG.
const TINY_PNG: &[u8] = &[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
];

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t05_files_and_voice_round_trip() {
    run(async {
        let a = register("a5").await;
        let b = register("b5").await;
        let room_id = shared_room(&a, &b, "Files").await;
        let mut a_timeline = Seen::new(t("timeline", a.core.watch_timeline(&room_id)).await.unwrap());
        let mut b_timeline = Seen::new(t("timeline", b.core.watch_timeline(&room_id)).await.unwrap());
        let scratch = tempfile::tempdir().unwrap();

        // --- a plain file with a caption
        let file_name = format!("notes-{}.bin", random_hex(3));
        let file_bytes = random_bytes(70_000);
        let file_path = scratch.path().join(&file_name);
        std::fs::write(&file_path, &file_bytes).unwrap();
        t("send file", a.core.send_file(&room_id, file_path.to_str().unwrap(), Some("the notes".into())))
            .await
            .unwrap();

        // A sees its own upload go from sending to sent.
        a_timeline
            .wait_latest("A's file is sent", |entries| {
                messages(entries)
                    .into_iter()
                    .find(|m| matches!(&m.content, MessageContent::File { name, .. } if *name == file_name))
                    .filter(|m| m.send_state == SendState::Sent && m.event_id.is_some())
                    .map(|_| ())
            })
            .await;
        let was_sending = a_timeline.all().iter().any(|entries| {
            messages(entries).into_iter().any(|m| {
                matches!(&m.content, MessageContent::File { name, .. } if *name == file_name)
                    && m.send_state == SendState::Sending
            })
        });
        assert!(was_sending, "the upload showed up as sending first");

        let (file_event, source_json) = b_timeline
            .wait_latest("B sees the file", |entries| {
                messages(entries).into_iter().find_map(|m| match &m.content {
                    MessageContent::File { name, caption, mime, size, source_json }
                        if *name == file_name =>
                    {
                        assert_eq!(caption.as_deref(), Some("the notes"));
                        assert_eq!(mime.as_deref(), Some("application/octet-stream"));
                        assert_eq!(*size, Some(70_000));
                        Some((m.event_id.clone().unwrap(), source_json.clone()))
                    }
                    _ => None,
                })
            })
            .await;
        // The file itself is encrypted too: the source carries a key.
        let source: serde_json::Value = serde_json::from_str(&source_json).unwrap();
        assert!(source["file"]["key"].is_object(), "{source}");
        assert!(source["file"]["url"].as_str().unwrap().starts_with("mxc://"));
        let raw = raw_event(&b.access_token(), &room_id, &file_event).await;
        assert_eq!(raw["type"], "m.room.encrypted");
        assert!(!raw.to_string().contains(&file_name));

        let downloaded =
            t("download", b.core.download_media(&source_json, Some(file_name.clone()))).await.unwrap();
        assert_eq!(std::fs::read(&downloaded).unwrap(), file_bytes, "bytes are the same");
        let downloaded_path = std::path::PathBuf::from(&downloaded);
        assert!(downloaded_path.starts_with(b.dir.path().join("media")), "{downloaded}");
        assert_eq!(downloaded_path.file_name().unwrap().to_str().unwrap(), file_name);
        // A second call uses the file that is already there.
        let again = t("download again", b.core.download_media(&source_json, Some(file_name.clone())))
            .await
            .unwrap();
        assert_eq!(again, downloaded);
        // A nasty name hint cannot escape the media folder.
        let sneaky = t("download", b.core.download_media(&source_json, Some("../../../evil.sh".into())))
            .await
            .unwrap();
        assert!(std::path::Path::new(&sneaky).starts_with(b.dir.path().join("media")), "{sneaky}");
        assert_eq!(std::fs::read(&sneaky).unwrap(), file_bytes);

        // --- a picture
        let png_path = scratch.path().join("dot.png");
        std::fs::write(&png_path, TINY_PNG).unwrap();
        t("send image", a.core.send_file(&room_id, png_path.to_str().unwrap(), None)).await.unwrap();
        let image_source = b_timeline
            .wait_latest("B sees the picture", |entries| {
                messages(entries).into_iter().find_map(|m| match &m.content {
                    MessageContent::Image { name, caption, mxc_or_source_json, width, height, size } => {
                        assert_eq!(name, "dot.png");
                        assert_eq!(*caption, None);
                        assert_eq!((*width, *height), (Some(1), Some(1)));
                        assert_eq!(*size, Some(TINY_PNG.len() as u64));
                        Some(mxc_or_source_json.clone())
                    }
                    _ => None,
                })
            })
            .await;
        let image_file = t("download image", b.core.download_media(&image_source, None)).await.unwrap();
        assert_eq!(std::fs::read(&image_file).unwrap(), TINY_PNG);

        // --- a voice message
        let voice_bytes = random_bytes(12_345);
        let voice_path = scratch.path().join("voice.ogg");
        std::fs::write(&voice_path, &voice_bytes).unwrap();
        let waveform: Vec<u16> = vec![0, 1, 100, 512, 777, 1023, 1024, 3];
        t(
            "send voice",
            a.core.send_voice(&room_id, voice_path.to_str().unwrap(), 4321, waveform.clone()),
        )
        .await
        .unwrap();
        let voice_source = b_timeline
            .wait_latest("B sees the voice message", |entries| {
                messages(entries).into_iter().find_map(|m| match &m.content {
                    MessageContent::Voice {
                        duration_ms,
                        waveform: got,
                        is_voice_message,
                        name,
                        source_json,
                        mime,
                    } => {
                        assert_eq!(*duration_ms, 4321);
                        assert_eq!(*got, waveform);
                        assert!(*is_voice_message);
                        assert_eq!(name, "voice.ogg");
                        assert_eq!(mime.as_deref(), Some("audio/ogg"));
                        Some(source_json.clone())
                    }
                    _ => None,
                })
            })
            .await;
        let voice_file =
            t("download voice", b.core.download_media(&voice_source, Some("voice.ogg".into())))
                .await
                .unwrap();
        assert_eq!(std::fs::read(&voice_file).unwrap(), voice_bytes);
        // The sender can play its own message back as well.
        let own_voice = a_timeline
            .wait_latest("A sees its voice message", |entries| {
                messages(entries).into_iter().find_map(|m| match &m.content {
                    MessageContent::Voice { source_json, .. } if m.send_state == SendState::Sent => {
                        Some(source_json.clone())
                    }
                    _ => None,
                })
            })
            .await;
        let own_file = t("download own", a.core.download_media(&own_voice, None)).await.unwrap();
        assert_eq!(std::fs::read(&own_file).unwrap(), voice_bytes);

        // The room list previews say what was sent.
        let mut b_rooms = Seen::new(b.core.watch_rooms());
        b_rooms
            .wait_latest("voice preview", |rooms| {
                rooms
                    .iter()
                    .find(|room| room.id == room_id)
                    .and_then(|room| room.last_message.as_ref())
                    .filter(|preview| preview.text == "Voice message")
                    .map(|_| ())
            })
            .await;

        // --- bad input
        assert!(matches!(
            a.core.send_file(&room_id, "/definitely/not/here.txt", None).await,
            Err(WrenError::NotFound { .. })
        ));
        assert!(matches!(
            b.core.download_media("not a source", None).await,
            Err(WrenError::InvalidInput { .. })
        ));

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 6. App data events
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t06_app_events() {
    run(async {
        let a = register("a6").await;
        let b = register("b6").await;
        let room_id = shared_room(&a, &b, "App data").await;
        let prefix = wren_core::app_type("test.");
        assert_eq!(prefix, "app.wren.test.");

        // A keeps its chat timeline open the whole time.
        let mut a_timeline = Seen::new(t("timeline", a.core.watch_timeline(&room_id)).await.unwrap());

        // --- A stores three events and deletes the second
        let secret = format!("first-{}", random_hex(6));
        let contents = [
            serde_json::json!({ "n": 1, "title": secret, "nested": { "list": [1, 2, 3], "ok": true } }),
            serde_json::json!({ "n": 2, "title": "second" }),
            serde_json::json!({ "n": 3, "title": "third", "text": "ünïcödé ✓", "nothing": null }),
        ];
        let kinds = ["one", "two", "three"];
        let mut ids = Vec::new();
        for (kind, content) in kinds.iter().zip(&contents) {
            let event_type = format!("{prefix}{kind}");
            let id = t("send app event", a.core.send_app_event(&room_id, &event_type, &content.to_string()))
                .await
                .unwrap();
            assert!(id.starts_with('$'));
            ids.push(id);
        }
        // Something outside the prefix, to check the filter.
        let other_type = wren_core::app_type("other.thing");
        let other_id = t("send other", a.core.send_app_event(&room_id, &other_type, r#"{"x":1}"#))
            .await
            .unwrap();
        t("redact", a.core.redact_event(&room_id, &ids[1])).await.unwrap();

        // --- on the server they are encrypted
        let raw = raw_event(&a.access_token(), &room_id, &ids[0]).await;
        assert_eq!(raw["type"], "m.room.encrypted", "{raw}");
        assert!(!raw.to_string().contains(&secret));
        assert!(!raw.to_string().contains("app.wren"));

        // --- B loads them: the right two, in order, same JSON
        let loaded = t("load", async {
            loop {
                let events = b.core.load_app_events(&room_id, &prefix).await.unwrap();
                let got: Vec<&str> = events.iter().map(|e| e.event_id.as_str()).collect();
                if got == [ids[0].as_str(), ids[2].as_str()] {
                    break events;
                }
                // The keys or the deletion may still be on their way to B.
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        })
        .await;
        assert_eq!(loaded.len(), 2, "{loaded:#?}");
        assert_eq!(loaded[0].event_id, ids[0]);
        assert_eq!(loaded[1].event_id, ids[2]);
        assert_eq!(loaded[0].event_type, format!("{prefix}one"));
        assert_eq!(loaded[1].event_type, format!("{prefix}three"));
        for (event, expected) in loaded.iter().zip([&contents[0], &contents[2]]) {
            assert_eq!(event.sender_id, a.user_id());
            assert!(event.timestamp_ms > 1_600_000_000_000);
            let got: serde_json::Value = serde_json::from_str(&event.content_json).unwrap();
            assert_eq!(&got, expected);
        }
        assert!(loaded[0].timestamp_ms <= loaded[1].timestamp_ms);
        // A wider prefix also finds the other event; A itself loads the same.
        // (Asked again until it is there: an event whose key is still on its
        // way is left out of a load.)
        let wide = [ids[0].as_str(), ids[2].as_str(), other_id.as_str()];
        t("load all", async {
            loop {
                let all = b
                    .core
                    .load_app_events(&room_id, wren_core::NS)
                    .await
                    .unwrap();
                if all.iter().map(|e| e.event_id.as_str()).eq(wide) {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        })
        .await;
        let own = t("A loads", a.core.load_app_events(&room_id, &prefix)).await.unwrap();
        assert_eq!(own, loaded);
        // Loading twice gives the same answer (second time from the cache).
        assert_eq!(t("load again", b.core.load_app_events(&room_id, &prefix)).await.unwrap(), loaded);

        // --- live: a new event reaches B (and A itself) while they watch
        let mut b_live = Seen::new(t("watch", b.core.watch_app_events(&room_id, &prefix)).await.unwrap());
        let mut b_updates =
            Seen::new(t("watch", b.core.watch_app_event_updates(&room_id, &prefix)).await.unwrap());
        let mut a_live = Seen::new(t("watch", a.core.watch_app_events(&room_id, &prefix)).await.unwrap());
        let live_content = serde_json::json!({ "n": 4, "title": "live", "tags": ["x", "y"] });
        let live_id = t(
            "send live",
            a.core.send_app_event(&room_id, &format!("{prefix}four"), &live_content.to_string()),
        )
        .await
        .unwrap();
        t("send other", a.core.send_app_event(&room_id, &other_type, r#"{"x":2}"#)).await.unwrap();
        for (who, live) in [("B", &mut b_live), ("A", &mut a_live)] {
            let event = live
                .wait_any(&format!("{who} gets the live event"), |e| {
                    (e.event_id == live_id).then(|| e.clone())
                })
                .await;
            assert_eq!(event.event_type, format!("{prefix}four"));
            assert_eq!(event.sender_id, a.user_id());
            let got: serde_json::Value = serde_json::from_str(&event.content_json).unwrap();
            assert_eq!(got, live_content);
        }
        // A deletion is reported on the update stream.
        t("redact", a.core.redact_event(&room_id, &live_id)).await.unwrap();
        b_updates
            .wait_any("B hears about the deletion", |update| {
                matches!(update, AppEventUpdate::Redacted { event_id } if *event_id == live_id)
                    .then_some(())
            })
            .await;
        // Only matching, new events came through; nothing old was replayed.
        let live_ids: Vec<String> = b_live.all().into_iter().map(|e| e.event_id).collect();
        assert_eq!(live_ids, vec![live_id.clone()]);
        let added: Vec<String> = b_updates
            .all()
            .into_iter()
            .filter_map(|update| match update {
                AppEventUpdate::Added(event) => Some(event.event_id),
                AppEventUpdate::Redacted { .. } => None,
            })
            .collect();
        assert_eq!(added, vec![live_id.clone()]);
        let after = t("load after delete", b.core.load_app_events(&room_id, &prefix)).await.unwrap();
        assert_eq!(after, loaded, "the deleted live event is gone again");

        // --- none of it shows in the chat timeline
        let marker = format!("marker {}", random_hex(4));
        send_and_wait(&a, &mut a_timeline, &room_id, &marker).await;
        // B opens its timeline only now, after the deletions, and loads all
        // history: deleted app events must not come back as "deleted message".
        let mut b_timeline = Seen::new(t("timeline", b.core.watch_timeline(&room_id)).await.unwrap());
        b_timeline.wait_latest("B sees the marker", |entries| find_text(entries, &marker).map(|_| ())).await;
        t("paginate", async {
            while b.core.paginate_back(&room_id, 50).await.unwrap() {}
        })
        .await;
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        for (who, timeline) in [("A", &a_timeline), ("B", &b_timeline)] {
            for snapshot in timeline.all() {
                let shown: Vec<_> = messages(&snapshot).into_iter().map(|m| m.content.clone()).collect();
                assert!(
                    shown.iter().all(|c| matches!(c, MessageContent::Text { body, .. } if *body == marker)),
                    "{who}'s timeline shows something that is not the marker: {shown:#?}"
                );
            }
        }
        // The room list preview is the chat message, not app data.
        let mut b_rooms = Seen::new(b.core.watch_rooms());
        b_rooms
            .wait_latest("preview is the marker", |rooms| {
                rooms
                    .iter()
                    .find(|room| room.id == room_id)
                    .and_then(|room| room.last_message.as_ref())
                    .filter(|preview| preview.text == marker)
                    .map(|_| ())
            })
            .await;

        // --- bad input
        assert!(matches!(
            a.core.send_app_event(&room_id, "m.room.message", "{}").await,
            Err(WrenError::InvalidInput { .. })
        ));
        assert!(matches!(
            a.core.send_app_event(&room_id, &format!("{prefix}x"), "not json").await,
            Err(WrenError::InvalidInput { .. })
        ));
        assert!(matches!(
            a.core.send_app_event(&room_id, &format!("{prefix}x"), "[1,2]").await,
            Err(WrenError::InvalidInput { .. })
        ));
        assert!(matches!(
            a.core.load_app_events(&room_id, "m.room.").await,
            Err(WrenError::InvalidInput { .. })
        ));

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 7. Recovery key on a second, fresh device
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t07_recovery_on_a_fresh_device() {
    run(async {
        let a = register("a7").await;
        let b = register("b7").await;
        let room_id = shared_room(&a, &b, "Recovery").await;
        let prefix = wren_core::app_type("test.");

        // Some history from both sides, plus app data (one event deleted).
        let mut a_timeline = Seen::new(
            t("timeline", a.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let mut b_timeline = Seen::new(
            t("timeline", b.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let old_a = format!("old message from A {}", random_hex(4));
        let old_b = format!("old message from B {}", random_hex(4));
        send_and_wait(&a, &mut a_timeline, &room_id, &old_a).await;
        b_timeline
            .wait_latest("B reads A", |entries| {
                find_text(entries, &old_a).map(|_| ())
            })
            .await;
        send_and_wait(&b, &mut b_timeline, &room_id, &old_b).await;
        a_timeline
            .wait_latest("A reads B", |entries| {
                find_text(entries, &old_b).map(|_| ())
            })
            .await;
        let kept = t(
            "app event",
            a.core
                .send_app_event(&room_id, &format!("{prefix}kept"), r#"{"keep":true}"#),
        )
        .await
        .unwrap();
        let gone = t(
            "app event",
            a.core
                .send_app_event(&room_id, &format!("{prefix}gone"), r#"{"keep":false}"#),
        )
        .await
        .unwrap();
        t("redact", a.core.redact_event(&room_id, &gone))
            .await
            .unwrap();

        // --- set up recovery on the first device
        let mut a_recovery = Seen::new(a.core.recovery_state());
        a_recovery
            .wait_latest("recovery is off at first", |s| {
                (*s == RecoveryState::Disabled).then_some(())
            })
            .await;
        let mut a_verified = Seen::new(a.core.verification_state());
        a_verified
            .wait_latest("the first device trusts itself", |s| {
                (*s == VerificationState::Verified).then_some(())
            })
            .await;
        let key = t("enable recovery", a.core.enable_recovery())
            .await
            .unwrap();
        assert!(key.len() > 20, "a recovery key came back");
        a_recovery
            .wait_latest("recovery is on", |s| {
                (*s == RecoveryState::Enabled).then_some(())
            })
            .await;

        // The first device goes away, so the new one can only get keys from
        // the backup.
        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;

        // --- a fresh device signs in with the password
        let a2 = login(&a.username, "A recovered device").await;
        assert_ne!(a2.account.device_id, a.account.device_id);
        let mut recovery = Seen::new(a2.core.recovery_state());
        let mut verified = Seen::new(a2.core.verification_state());
        recovery
            .wait_latest("the new device needs the key", |s| {
                (*s == RecoveryState::Incomplete).then_some(())
            })
            .await;
        verified
            .wait_latest("the new device is not trusted yet", |s| {
                (*s == VerificationState::Unverified).then_some(())
            })
            .await;

        // Before the key: the old messages cannot be read.
        let mut timeline = Seen::new(
            t("timeline", a2.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        t("paginate", async {
            while a2.core.paginate_back(&room_id, 50).await.unwrap() {}
        })
        .await;
        timeline
            .wait_latest("old messages are there but locked", |entries| {
                let locked = messages(entries)
                    .iter()
                    .filter(|m| m.content == MessageContent::UnableToDecrypt)
                    .count();
                (locked >= 2).then_some(())
            })
            .await;
        assert!(find_text(&timeline.latest().unwrap(), &old_a).is_none());
        assert_eq!(
            t("load locked", a2.core.load_app_events(&room_id, &prefix))
                .await
                .unwrap(),
            vec![]
        );

        // A wrong key is refused.
        let wrong = t("wrong key", a2.core.recover("EsTc wrong wrong wrong wrong")).await;
        assert_eq!(wrong, Err(WrenError::WrongRecoveryKey));

        // --- the right key
        t("recover", a2.core.recover(&key)).await.unwrap();
        recovery
            .wait_latest("recovery is complete", |s| {
                (*s == RecoveryState::Enabled).then_some(())
            })
            .await;
        verified
            .wait_latest("the new device is trusted", |s| {
                (*s == VerificationState::Verified).then_some(())
            })
            .await;

        // The old messages from both people are readable now.
        timeline
            .wait_latest("old messages are readable", |entries| {
                find_text(entries, &old_a)?;
                find_text(entries, &old_b).map(|_| ())
            })
            .await;
        let snapshot = timeline.latest().unwrap();
        assert!(find_text(&snapshot, &old_a).unwrap().is_own);
        assert!(!find_text(&snapshot, &old_b).unwrap().is_own);

        // App data is back too, without the deleted event, and the deleted
        // one does not show up in the chat as "deleted message".
        let events = t("load after recovery", async {
            loop {
                let events = a2.core.load_app_events(&room_id, &prefix).await.unwrap();
                if !events.is_empty() {
                    break events;
                }
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        })
        .await;
        assert_eq!(events.len(), 1, "{events:#?}");
        assert_eq!(events[0].event_id, kept);
        assert_eq!(events[0].content_json, r#"{"keep":true}"#);
        timeline
            .wait_latest("nothing locked or deleted is left in the chat", |entries| {
                messages(entries)
                    .iter()
                    .all(|m| matches!(m.content, MessageContent::Text { .. }))
                    .then_some(())
            })
            .await;

        t("shutdown", a2.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 8. Emoji check between two devices of one user
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t08_sas_verification_between_own_devices() {
    run(async {
        let first = register("a8").await;
        let mut first_state = Seen::new(first.core.verification_state());
        first_state
            .wait_latest("the first device trusts itself", |s| {
                (*s == VerificationState::Verified).then_some(())
            })
            .await;

        let second = login(&first.username, "second device").await;
        let mut second_state = Seen::new(second.core.verification_state());
        second_state
            .wait_latest("the second device is not trusted", |s| {
                (*s == VerificationState::Unverified).then_some(())
            })
            .await;

        let mut first_events = Seen::new(first.core.verification_events());
        let mut second_events = Seen::new(second.core.verification_events());

        // The new device asks, the old one gets the request. Each device has
        // its own id for the check: they are the same, except when the old
        // device had not heard of the new one yet and the request was sent a
        // second time behind the scenes.
        let second_flow = t("request", second.core.request_self_verification())
            .await
            .unwrap();
        let second_device = second.account.device_id.clone();
        let first_flow = first_events
            .wait_any("the first device gets the request", |event| match event {
                VerificationEvent::Requested {
                    flow_id,
                    from_device,
                } if *from_device == second_device => Some(flow_id.clone()),
                _ => None,
            })
            .await;

        // The old device says yes; both get the same seven emojis.
        t("accept", first.core.accept_verification(&first_flow))
            .await
            .unwrap();
        let emojis_of = |flow: String| {
            move |event: &VerificationEvent| match event {
                VerificationEvent::Emojis { flow_id, emojis } if *flow_id == flow => {
                    Some(emojis.clone())
                }
                _ => None,
            }
        };
        let first_emojis = first_events
            .wait_any("emojis on the first device", emojis_of(first_flow.clone()))
            .await;
        let second_emojis = second_events
            .wait_any(
                "emojis on the second device",
                emojis_of(second_flow.clone()),
            )
            .await;
        assert_eq!(first_emojis.len(), 7);
        assert_eq!(first_emojis, second_emojis);
        assert!(first_emojis
            .iter()
            .all(|e| !e.symbol.is_empty() && !e.description.is_empty()));

        // Both say "they match".
        t("confirm", first.core.confirm_emojis(&first_flow))
            .await
            .unwrap();
        t("confirm", second.core.confirm_emojis(&second_flow))
            .await
            .unwrap();
        let is_done = |flow: String| {
            move |event: &VerificationEvent| {
                matches!(event, VerificationEvent::Done { flow_id } if *flow_id == flow)
                    .then_some(())
            }
        };
        first_events
            .wait_any("done on the first device", is_done(first_flow.clone()))
            .await;
        second_events
            .wait_any("done on the second device", is_done(second_flow.clone()))
            .await;
        for events in [first_events.all(), second_events.all()] {
            assert!(
                !events
                    .iter()
                    .any(|e| matches!(e, VerificationEvent::Cancelled { .. })),
                "{events:#?}"
            );
        }

        // Both devices end up trusted.
        second_state
            .wait_latest("the second device is trusted", |s| {
                (*s == VerificationState::Verified).then_some(())
            })
            .await;
        assert_eq!(first_state.latest(), Some(VerificationState::Verified));

        // A finished check cannot be confirmed again.
        assert!(first.core.confirm_emojis(&first_flow).await.is_err());

        // --- a second check, asked by the old device this time, then stopped
        let first_flow = t("request", first.core.request_self_verification())
            .await
            .unwrap();
        let first_device = first.account.device_id.clone();
        let second_flow = second_events
            .wait_any("the second device gets a request", |event| match event {
                VerificationEvent::Requested {
                    flow_id,
                    from_device,
                } if *from_device == first_device => Some(flow_id.clone()),
                _ => None,
            })
            .await;
        t("cancel", second.core.cancel_verification(&second_flow))
            .await
            .unwrap();
        let is_cancelled = |flow: String| {
            move |event: &VerificationEvent| {
                matches!(event, VerificationEvent::Cancelled { flow_id, .. } if *flow_id == flow)
                    .then_some(())
            }
        };
        first_events
            .wait_any("cancelled on the first device", is_cancelled(first_flow))
            .await;
        second_events
            .wait_any("cancelled on the second device", is_cancelled(second_flow))
            .await;

        t("shutdown", first.core.shutdown()).await;
        t("shutdown", second.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// 9. Sign-out wipes local data
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t09_logout_wipes_local_data() {
    run(async {
        let a = register("a9").await;
        let b = register("b9").await;
        let room_id = shared_room(&a, &b, "Logout").await;

        // Put real data on disk: messages, a downloaded file.
        let mut a_timeline = Seen::new(
            t("timeline", a.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let mut b_timeline = Seen::new(
            t("timeline", b.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        send_and_wait(&a, &mut a_timeline, &room_id, "before logout").await;
        let scratch = tempfile::tempdir().unwrap();
        let path = scratch.path().join("data.bin");
        std::fs::write(&path, random_bytes(2048)).unwrap();
        t(
            "send file",
            b.core.send_file(&room_id, path.to_str().unwrap(), None),
        )
        .await
        .unwrap();
        let source = a_timeline
            .wait_latest("A sees the file", |entries| {
                messages(entries)
                    .into_iter()
                    .find_map(|m| match &m.content {
                        MessageContent::File { source_json, .. } => Some(source_json.clone()),
                        _ => None,
                    })
            })
            .await;
        let file = t("download", a.core.download_media(&source, None))
            .await
            .unwrap();
        assert!(std::path::Path::new(&file).is_file());
        b_timeline
            .wait_latest("B reads A", |e| find_text(e, "before logout").map(|_| ()))
            .await;

        let data_dir = a.dir.path().to_path_buf();
        let token = a.access_token();
        assert!(data_dir.join("session.json").is_file());
        assert!(std::fs::read_dir(data_dir.join("store")).unwrap().count() > 0);
        assert_eq!(whoami_status(&token).await, 200);

        let mut sync = Seen::new(a.core.sync_state());
        let mut rooms = Seen::new(a.core.watch_rooms());
        rooms
            .wait_latest("A has a room", |list| (!list.is_empty()).then_some(()))
            .await;

        // --- sign out
        t("logout", a.core.logout()).await.unwrap();

        assert_eq!(a.core.account(), None);
        assert!(
            !data_dir.join("session.json").exists(),
            "the saved session is gone"
        );
        assert!(!data_dir.join("store").exists(), "the databases are gone");
        assert!(
            !std::path::Path::new(&file).exists(),
            "the downloaded file is gone"
        );
        let leftovers: Vec<_> = walk(&data_dir);
        assert!(
            leftovers.is_empty(),
            "files left after sign-out: {leftovers:?}"
        );
        // The server forgot the session too.
        assert_eq!(whoami_status(&token).await, 401);
        // The streams go back to "nothing".
        sync.wait_latest("sync is idle", |s| (*s == SyncState::Idle).then_some(()))
            .await;
        rooms
            .wait_latest("the room list is empty", |list| {
                list.is_empty().then_some(())
            })
            .await;
        // And it stays so: nothing of the old session comes in late.
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
        let late = Seen::new(a.core.watch_rooms())
            .wait_latest("the room list", |list| Some(list.len()))
            .await;
        assert_eq!(late, 0, "rooms came back after sign-out");
        // Calls that need a user say so, and there is nothing to restore.
        assert_eq!(
            a.core.send_text(&room_id, "hi").await,
            Err(WrenError::NotLoggedIn)
        );
        assert_eq!(
            a.core.create_dm(b.user_id()).await,
            Err(WrenError::NotLoggedIn)
        );
        assert_eq!(t("restore", a.core.restore()).await.unwrap(), None);
        // Signing out twice is fine.
        t("logout again", a.core.logout()).await.unwrap();

        // The same core can sign in again (as a new device) and works.
        let again = t(
            "login again",
            a.core.login_password(&homeserver(), &a.username, PASSWORD),
        )
        .await
        .unwrap();
        assert_eq!(again.user_id, a.account.user_id);
        assert_ne!(again.device_id, a.account.device_id);
        wait_running(&a.core).await;
        rooms
            .wait_latest("the room is back", |list| {
                list.iter().any(|r| r.id == room_id).then_some(())
            })
            .await;

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

/// All files below a folder.
fn walk(dir: &std::path::Path) -> Vec<std::path::PathBuf> {
    let mut files = Vec::new();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return files;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            files.extend(walk(&path));
        } else {
            files.push(path);
        }
    }
    files
}

// ---------------------------------------------------------------------------
// Extra: a device check that reaches a device which was offline
// ---------------------------------------------------------------------------

/// The old device is off while the new one signs in and asks for a check.
/// It gets the request when it comes back, and the check goes through.
///
/// The ids of the check can differ between the two devices here: when the
/// old device learns about the new device and gets its request at the same
/// moment, the Matrix SDK drops the request, and the core makes the new
/// device send it again (under a new id, silently).
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t10_verification_request_to_a_device_that_was_offline() {
    run(async {
        let first = register("a10").await;
        let mut first_state = Seen::new(first.core.verification_state());
        first_state
            .wait_latest("the first device trusts itself", |s| {
                (*s == VerificationState::Verified).then_some(())
            })
            .await;
        t("shutdown", first.core.shutdown()).await;

        let second = login(&first.username, "second device").await;
        let mut second_events = Seen::new(second.core.verification_events());
        let second_flow = t("request", second.core.request_self_verification())
            .await
            .unwrap();

        // The old device comes back.
        let mut first_events = Seen::new(first.core.verification_events());
        t("restore", first.core.restore())
            .await
            .unwrap()
            .expect("saved session");
        let second_device = second.account.device_id.clone();
        let first_flow = first_events
            .wait_any("the first device gets the request", |event| match event {
                VerificationEvent::Requested {
                    flow_id,
                    from_device,
                } if *from_device == second_device => Some(flow_id.clone()),
                _ => None,
            })
            .await;
        t("accept", first.core.accept_verification(&first_flow))
            .await
            .unwrap();
        let has_emojis = |flow: String| {
            move |event: &VerificationEvent| match event {
                VerificationEvent::Emojis { flow_id, emojis } if *flow_id == flow => {
                    Some(emojis.clone())
                }
                _ => None,
            }
        };
        let first_emojis = first_events
            .wait_any("emojis", has_emojis(first_flow.clone()))
            .await;
        let second_emojis = second_events
            .wait_any("emojis", has_emojis(second_flow.clone()))
            .await;
        assert_eq!(first_emojis, second_emojis);
        t("confirm", first.core.confirm_emojis(&first_flow))
            .await
            .unwrap();
        t("confirm", second.core.confirm_emojis(&second_flow))
            .await
            .unwrap();
        let is_done = |flow: String| {
            move |event: &VerificationEvent| {
                matches!(event, VerificationEvent::Done { flow_id } if *flow_id == flow)
                    .then_some(())
            }
        };
        first_events.wait_any("done", is_done(first_flow)).await;
        second_events.wait_any("done", is_done(second_flow)).await;
        // The retry was silent: the app never saw a "cancelled".
        assert!(
            !second_events
                .all()
                .iter()
                .any(|e| matches!(e, VerificationEvent::Cancelled { .. })),
            "{:#?}",
            second_events.all()
        );
        let mut second_state = Seen::new(second.core.verification_state());
        second_state
            .wait_latest("the second device is trusted", |s| {
                (*s == VerificationState::Verified).then_some(())
            })
            .await;

        t("shutdown", first.core.shutdown()).await;
        t("shutdown", second.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// Extra: single sign-on, with the browser part played by the test
// ---------------------------------------------------------------------------

/// The dev server has no identity provider, so the real browser round trip
/// cannot be tested. This test plays the browser: it takes the address the
/// core wants opened, and calls the local redirect address in it with a
/// login token (made through the server's "login token" API for an existing
/// user). Everything on our side of single sign-on runs for real: the local
/// web server, the token sign-in, saving the session, starting sync.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t11_sso_login_with_simulated_browser() {
    run(async {
        let existing = register("sso").await;
        let token = login_token(&existing.access_token(), &existing.username).await;

        let (core, dir) = new_core("sso device");
        let (url_tx, url_rx) = tokio::sync::oneshot::channel::<String>();
        let login = tokio::spawn({
            let core = core.clone();
            async move {
                core.sso_login(&homeserver(), None, move |url| {
                    let _ = url_tx.send(url);
                })
                .await
            }
        });

        // The address the app would open in the browser.
        let sso_url = t("sso url", url_rx)
            .await
            .expect("the open_url callback ran");
        let sso_url = url::Url::parse(&sso_url).unwrap();
        assert!(sso_url.as_str().starts_with(&homeserver()), "{sso_url}");
        assert!(sso_url.path().ends_with("/login/sso/redirect"), "{sso_url}");
        let redirect = sso_url
            .query_pairs()
            .find(|(key, _)| key == "redirectUrl")
            .map(|(_, value)| value.into_owned())
            .expect("a redirectUrl");
        let mut redirect = url::Url::parse(&redirect).unwrap();
        assert_eq!(redirect.host_str(), Some("127.0.0.1"));

        // The "browser" comes back with the login token.
        redirect.query_pairs_mut().append_pair("loginToken", &token);
        let response = http()
            .get(redirect)
            .send()
            .await
            .expect("call the local redirect");
        assert!(response.status().is_success(), "{}", response.status());

        let account = t("sso login", login).await.unwrap().expect("sso login");
        assert_eq!(account.user_id, existing.account.user_id);
        assert_ne!(account.device_id, existing.account.device_id);
        assert_eq!(core.account(), Some(account));
        assert!(dir.path().join("session.json").is_file());
        wait_running(&core).await;

        t("shutdown", core.shutdown()).await;
        t("shutdown", existing.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// Extra: history paging, and coming back from disk with history
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t12_pagination_and_restore_with_history() {
    run(async {
        let a = register("a12").await;
        let b = register("b12").await;
        let room_id = shared_room(&a, &b, "History").await;

        // 45 messages from A, sent while B is away.
        t("shutdown", b.core.shutdown()).await;
        let mut a_timeline = Seen::new(
            t("timeline", a.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let total = 45;
        for n in 0..total {
            t("send", a.core.send_text(&room_id, &format!("msg {n:02}")))
                .await
                .unwrap();
        }
        // All get sent, and they end up in the order they were written. (For
        // a moment the order can be off: the SDK shows a sent message right
        // away and moves it when the server's copy comes in with the sync.)
        let expected: Vec<String> = (0..total).map(|n| format!("msg {n:02}")).collect();
        a_timeline
            .wait_latest("all are sent, in the order they were written", |entries| {
                let all = messages(entries);
                let sent = all
                    .iter()
                    .filter(|m| m.send_state == SendState::Sent && m.event_id.is_some())
                    .count();
                let own: Vec<&str> = all.iter().filter_map(|m| text_of(m)).collect();
                (sent == total && own == expected).then_some(())
            })
            .await;

        // B comes back from disk. Its timeline starts with the newest part.
        t("restore", b.core.restore())
            .await
            .unwrap()
            .expect("saved session");
        wait_running(&b.core).await;
        let mut b_timeline = Seen::new(
            t("timeline", b.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        b_timeline
            .wait_latest("B sees the newest message", |entries| {
                find_text(entries, &format!("msg {:02}", total - 1)).map(|_| ())
            })
            .await;

        // Page back until the start of the room.
        let mut rounds = 0;
        t("paginate", async {
            while b.core.paginate_back(&room_id, 20).await.unwrap() {
                rounds += 1;
                assert!(rounds < 50, "paging never reached the start");
            }
        })
        .await;
        assert!(!t("paginate at start", b.core.paginate_back(&room_id, 20))
            .await
            .unwrap());
        b_timeline
            .wait_latest(
                "B has the whole history, readable and in order",
                |entries| {
                    let texts: Vec<String> = messages(entries)
                        .into_iter()
                        .filter_map(|m| text_of(m).map(ToOwned::to_owned))
                        .collect();
                    (texts == expected).then_some(())
                },
            )
            .await;
        let snapshot = b_timeline.latest().unwrap();
        assert!(messages(&snapshot)
            .iter()
            .all(|m| matches!(m.content, MessageContent::Text { .. })));
        // The start of the room shows who made it and who joined.
        let notices: Vec<&str> = snapshot
            .iter()
            .filter_map(|entry| match entry {
                TimelineEntry::Notice { text, .. } => Some(text.as_str()),
                _ => None,
            })
            .collect();
        assert!(
            notices
                .iter()
                .any(|text| text.ends_with("created the room.")),
            "{notices:?}"
        );
        assert!(
            notices.iter().any(|text| text.ends_with("joined.")),
            "{notices:?}"
        );

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// Extra: a room the whole team shares, found by its address
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t13_shared_room_by_alias() {
    run(async {
        let a = register("a13").await;
        let b = register("b13").await;
        let localpart = format!("wren-team-{}", random_hex(6));
        let room_type = wren_core::app_type("team");

        // Names that would not give everybody the same address are refused.
        for bad in ["", "  ", "Team Room", "team:localhost", "a/b"] {
            let result = a.core.open_shared_room(bad, "x", None).await;
            assert!(
                matches!(result, Err(WrenError::InvalidInput { .. })),
                "{bad:?}: {result:?}"
            );
        }

        // --- A opens it first: it gets made
        let room_id = t(
            "A opens",
            a.core
                .open_shared_room(&localpart, "Whole team", Some(room_type.clone())),
        )
        .await
        .unwrap();
        let mut a_rooms = Seen::new(a.core.watch_rooms());
        let summary = a_rooms
            .wait_latest("A has the shared room", |rooms| {
                rooms
                    .iter()
                    .find(|r| r.id == room_id && r.is_encrypted && r.room_type.is_some())
                    .cloned()
            })
            .await;
        assert_eq!(summary.name, "Whole team");
        assert_eq!(summary.room_type.as_deref(), Some(room_type.as_str()));
        assert!(!summary.is_invite && !summary.is_direct);
        // Opening again gives the same room (with or without the "#").
        for again in [localpart.clone(), format!("#{localpart}")] {
            let same = t(
                "A opens again",
                a.core.open_shared_room(&again, "Other", None),
            )
            .await;
            assert_eq!(same.unwrap(), room_id);
        }

        // --- what the server says about the room
        let token = a.access_token();
        let server_name = a.user_id().split_once(':').expect("a user id").1.to_owned();
        let alias = format!("#{localpart}:{server_name}");
        let state = |kind: &'static str| {
            let (token, room_id) = (token.clone(), room_id.clone());
            async move { get_json(&token, &["v3", "rooms", &room_id, "state", kind]).await }
        };
        let (status, found) = get_json(&token, &["v3", "directory", "room", &alias]).await;
        assert_eq!(
            (status, found["room_id"].as_str()),
            (200, Some(room_id.as_str())),
            "{found}"
        );
        assert_eq!(state("m.room.join_rules").await.1["join_rule"], "public");
        assert_eq!(
            state("m.room.history_visibility").await.1["history_visibility"],
            "shared"
        );
        assert_eq!(
            state("m.room.encryption").await.1["algorithm"],
            "m.megolm.v1.aes-sha2"
        );
        assert_eq!(
            state("m.room.canonical_alias").await.1["alias"],
            alias.as_str()
        );
        assert_eq!(state("m.room.create").await.1["type"], room_type.as_str());
        // Not in the public room list.
        let (status, listed) = get_json(&token, &["v3", "publicRooms"]).await;
        assert_eq!(status, 200);
        let listed = listed["chunk"].as_array().cloned().unwrap_or_default();
        assert!(
            !listed
                .iter()
                .any(|room| room["room_id"] == room_id.as_str()),
            "{listed:?}"
        );

        // A writes something before anybody else is in the room.
        let early_type = wren_core::app_type("test.shared");
        let early = t(
            "A sends early",
            a.core
                .send_app_event(&room_id, &early_type, r#"{"from":"a-early"}"#),
        )
        .await
        .unwrap();

        // --- B opens the same address: no invite needed, same room
        let b_room = t(
            "B opens",
            b.core.open_shared_room(&localpart, "ignored", None),
        )
        .await;
        assert_eq!(b_room.unwrap(), room_id);
        let mut b_rooms = Seen::new(b.core.watch_rooms());
        let both_in = |rooms: &Vec<wren_core::RoomSummary>| {
            rooms
                .iter()
                .any(|r| r.id == room_id && !r.is_invite && r.joined_members == 2)
                .then_some(())
        };
        b_rooms
            .wait_latest("B is in the shared room", both_in)
            .await;
        a_rooms
            .wait_latest("A sees B in the shared room", both_in)
            .await;
        assert_eq!(
            b_rooms
                .latest()
                .unwrap()
                .iter()
                .filter(|r| r.id == room_id)
                .count(),
            1
        );

        // --- both can send app data and read the other's
        let event_type = wren_core::app_type("test.shared");
        let mut a_watch = Seen::new(
            t("A watches", a.core.watch_app_events(&room_id, &event_type))
                .await
                .unwrap(),
        );
        let mut b_watch = Seen::new(
            t("B watches", b.core.watch_app_events(&room_id, &event_type))
                .await
                .unwrap(),
        );
        let from_a = t(
            "A sends",
            a.core
                .send_app_event(&room_id, &event_type, r#"{"from":"a"}"#),
        )
        .await
        .unwrap();
        let got = b_watch
            .wait_any("B gets A's event", |e| {
                (e.event_id == from_a).then(|| e.clone())
            })
            .await;
        assert_eq!(
            (got.sender_id.as_str(), got.content_json.as_str()),
            (a.user_id(), r#"{"from":"a"}"#)
        );
        let from_b = t(
            "B sends",
            b.core
                .send_app_event(&room_id, &event_type, r#"{"from":"b"}"#),
        )
        .await
        .unwrap();
        let got = a_watch
            .wait_any("A gets B's event", |e| {
                (e.event_id == from_b).then(|| e.clone())
            })
            .await;
        assert_eq!(
            (got.sender_id.as_str(), got.content_json.as_str()),
            (b.user_id(), r#"{"from":"b"}"#)
        );
        // Loading gives them in order on both sides. A also has what it
        // wrote before B came. B does not: in an encrypted room, somebody
        // who joins later cannot read what was sent before.
        let a_expects = vec![early.as_str(), from_a.as_str(), from_b.as_str()];
        let b_expects = vec![from_a.as_str(), from_b.as_str()];
        for (device, expected) in [(&a, &a_expects), (&b, &b_expects)] {
            t("load", async {
                loop {
                    let loaded = device
                        .core
                        .load_app_events(&room_id, &event_type)
                        .await
                        .unwrap();
                    let ids: Vec<&str> = loaded.iter().map(|e| e.event_id.as_str()).collect();
                    if ids == *expected {
                        break;
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(200)).await;
                }
            })
            .await;
        }
        // Encrypted on the wire.
        for event_id in [&from_a, &from_b] {
            assert_eq!(
                raw_event(&token, &room_id, event_id).await["type"],
                "m.room.encrypted"
            );
        }

        // --- after a restart B is still "already in it"
        t("shutdown", b.core.shutdown()).await;
        t("restore", b.core.restore())
            .await
            .unwrap()
            .expect("saved session");
        wait_running(&b.core).await;
        let again = t(
            "B opens after restart",
            b.core.open_shared_room(&localpart, "x", None),
        )
        .await;
        assert_eq!(again.unwrap(), room_id);

        // --- two people open a brand new address at the same moment, a
        // few times over: they always end up in one and the same room
        for round in 0..4 {
            let race = format!("wren-race-{}", random_hex(6));
            let (first, second) = t("race", async {
                tokio::join!(
                    a.core.open_shared_room(&race, "Race", None),
                    b.core.open_shared_room(&race, "Race", None)
                )
            })
            .await;
            let (first, second) = (first.unwrap(), second.unwrap());
            assert_eq!(first, second, "round {round}");
            let race_alias = format!("#{race}:{server_name}");
            let (_, found) = get_json(&token, &["v3", "directory", "room", &race_alias]).await;
            assert_eq!(found["room_id"], first.as_str(), "round {round}");
            // The spare room of the one who lost is gone from the list.
            for rooms in [&mut a_rooms, &mut b_rooms] {
                rooms
                    .wait_latest("one room named Race per round", |rooms| {
                        let named = rooms.iter().filter(|r| r.name == "Race").count();
                        (named == round + 1 && rooms.iter().any(|r| r.id == first)).then_some(())
                    })
                    .await;
            }
        }

        // After all that, sync is still healthy on both sides: a new event
        // in the shared room travels both ways.
        let mut b_watch = Seen::new(
            t("B watches", b.core.watch_app_events(&room_id, &event_type))
                .await
                .unwrap(),
        );
        for (sender, receiver, text) in [(&a, &mut b_watch, "a2"), (&b, &mut a_watch, "b2")] {
            let content = format!(r#"{{"from":"{text}"}}"#);
            let sent = t(
                "send",
                sender.core.send_app_event(&room_id, &event_type, &content),
            )
            .await
            .unwrap();
            let got = receiver
                .wait_any("the event arrives after the races", |e| {
                    (e.event_id == sent).then(|| e.content_json.clone())
                })
                .await;
            assert_eq!(got, content);
        }
        for device in [&a, &b] {
            let mut states = Seen::new(device.core.sync_state());
            let state = states
                .wait_latest("a sync state", |s| Some(s.clone()))
                .await;
            assert_eq!(state, SyncState::Running);
        }

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

/// What this device stored a moment ago is in its next load, also when the
/// sync has not brought it back yet.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t20_own_app_events_are_in_the_next_load() {
    run(async {
        let a = register("a20").await;
        let b = register("b20").await;
        let room_id = shared_room(&a, &b, "Own").await;
        let kind = wren_core::app_type("test.own");
        let load = || async {
            let events = t("load", a.core.load_app_events(&room_id, &kind))
                .await
                .unwrap();
            events.into_iter().map(|e| e.event_id).collect::<Vec<_>>()
        };

        let mut ids = Vec::new();
        for n in 0..10 {
            let content = format!(r#"{{"n":{n}}}"#);
            let id = t("send", a.core.send_app_event(&room_id, &kind, &content))
                .await
                .unwrap();
            ids.push(id);
            assert_eq!(load().await, ids, "right after sending {n}");
        }
        // One that is deleted right after it was sent does not come back.
        let gone = t("send", a.core.send_app_event(&room_id, &kind, "{}"))
            .await
            .unwrap();
        t("redact", a.core.redact_event(&room_id, &gone))
            .await
            .unwrap();
        assert_eq!(load().await, ids, "after a delete");

        // Later, when the sync has brought all of it: the same list, in the
        // same order, nothing twice. And the same for the other person.
        t("B loads", async {
            loop {
                let events = b.core.load_app_events(&room_id, &kind).await.unwrap();
                if events.iter().map(|e| &e.event_id).eq(ids.iter()) {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        })
        .await;
        assert_eq!(load().await, ids, "later");

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

/// Tuwunel can give one new address to two people who ask at the same
/// moment: both are told "yes", and the address ends up with the last one.
/// Here the address of A's new room moves to a room of B right after A got
/// it. A has to end up in B's room too.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t21_shared_room_whose_address_moves() {
    run(async {
        let a = register("a21").await;
        let b = register("b21").await;
        let server_name = a.user_id().split_once(':').unwrap().1.to_owned();
        let name = format!("wren-moves-{}", random_hex(6));
        let other = format!("wren-other-{}", random_hex(6));
        let theirs = t("B's room", b.core.open_shared_room(&other, "Moves", None))
            .await
            .unwrap();

        let path = format!(
            "{}/_matrix/client/v3/directory/room/{}",
            homeserver(),
            urlencode(&format!("#{name}:{server_name}"))
        );
        let move_it = async {
            // Wait until the address is there, then point it to B's room.
            loop {
                let found = http().get(&path).send().await.unwrap();
                if found.status().is_success() {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(3)).await;
            }
            let gone = http()
                .delete(&path)
                .bearer_auth(a.access_token())
                .send()
                .await
                .unwrap();
            assert!(gone.status().is_success(), "{gone:?}");
            let put = http()
                .put(&path)
                .bearer_auth(b.access_token())
                .json(&serde_json::json!({ "room_id": theirs }))
                .send()
                .await
                .unwrap();
            assert!(put.status().is_success(), "{put:?}");
        };
        let (mine, ()) = t("A opens", async {
            tokio::join!(a.core.open_shared_room(&name, "Moves", None), move_it)
        })
        .await;
        assert_eq!(mine.unwrap(), theirs);
        // A is in that one room only, and stays with it.
        let mut rooms = Seen::new(a.core.watch_rooms());
        rooms
            .wait_latest("A is in B's room only", |rooms| {
                let mut named = rooms.iter().filter(|r| r.name == "Moves");
                (named.next().is_some_and(|r| r.id == theirs) && named.next().is_none())
                    .then_some(())
            })
            .await;
        assert_eq!(
            t("A opens again", a.core.open_shared_room(&name, "x", None))
                .await
                .unwrap(),
            theirs
        );

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// Extra: call tickets
// ---------------------------------------------------------------------------

/// The dev server has no call service: a plain "no calls" error.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t14_call_ticket_without_a_call_service() {
    run(async {
        let a = register("a14").await;
        let room_id = t(
            "create room",
            a.core.create_room("No calls here", vec![], None),
        )
        .await
        .unwrap();
        let ticket = t("ticket", a.core.call_ticket(&room_id)).await;
        assert_eq!(ticket, Err(WrenError::CallsNotSetUp));
        assert_eq!(
            WrenError::CallsNotSetUp.to_string(),
            "This team's server has no calls set up."
        );
        // Not a room id at all.
        assert!(matches!(
            a.core.call_ticket("nope").await,
            Err(WrenError::InvalidInput { .. })
        ));
        t("shutdown", a.core.shutdown()).await;
    })
    .await;
}

/// On the full local stack (with LiveKit) two people in a room each get
/// their own ticket.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t15_call_tickets_on_the_full_stack() {
    run_on_call_stack(async {
        let (hs, reg_token) = (call_homeserver(), call_registration_token());
        let a = register_on(&hs, &reg_token, "a15").await;
        let b = register_on(&hs, &reg_token, "b15").await;
        let room_id = shared_room(&a, &b, "Call room").await;

        let ticket_a = t("A ticket", a.core.call_ticket(&room_id)).await.unwrap();
        let ticket_b = t("B ticket", b.core.call_ticket(&room_id)).await.unwrap();
        for ticket in [&ticket_a, &ticket_b] {
            assert!(
                ticket.url.starts_with("ws://") || ticket.url.starts_with("wss://"),
                "{}",
                ticket.url
            );
            assert!(!ticket.token.is_empty());
            // Printing a ticket never shows the token.
            assert!(!format!("{ticket:?}").contains(&ticket.token));

            // The token is a signed pass (JWT) that is still good, and not
            // for longer than a few hours.
            let parts: Vec<&str> = ticket.token.split('.').collect();
            assert_eq!(parts.len(), 3, "a token has three parts");
            let claims: serde_json::Value =
                serde_json::from_slice(&base64url_decode(parts[1])).expect("token claims");
            let now = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_secs() as i64;
            let expires = claims["exp"].as_i64().expect("exp");
            assert!(
                expires > now + 60 && expires <= now + 6 * 3600,
                "exp in {} s",
                expires - now
            );
            assert_eq!(
                claims["video"]["roomJoin"],
                true,
                "claims: {:?}",
                claim_names(&claims)
            );
        }
        assert_eq!(ticket_a.url, ticket_b.url);
        assert_ne!(ticket_a.token, ticket_b.token);
        // Both passes are for the same call room, each for its own person.
        let claims = |ticket: &wren_core::CallTicket| -> serde_json::Value {
            let payload = ticket.token.split('.').nth(1).unwrap();
            serde_json::from_slice(&base64url_decode(payload)).unwrap()
        };
        let (claims_a, claims_b) = (claims(&ticket_a), claims(&ticket_b));
        assert_eq!(claims_a["video"]["room"], claims_b["video"]["room"]);
        assert!(claims_a["video"]["room"]
            .as_str()
            .is_some_and(|room| !room.is_empty()));
        assert_ne!(claims_a["sub"], claims_b["sub"]);

        // Somebody who is not in the room gets no ticket.
        let c = register_on(&hs, &reg_token, "c15").await;
        let refused = t("C ticket", c.core.call_ticket(&room_id)).await;
        assert!(
            matches!(refused, Err(WrenError::Forbidden { .. })),
            "{refused:?}"
        );

        for device in [&a, &b, &c] {
            t("shutdown", device.core.shutdown()).await;
        }
    })
    .await;
}

/// The names of the fields of a token's claims (never the values).
fn claim_names(claims: &serde_json::Value) -> Vec<String> {
    claims
        .as_object()
        .map(|map| map.keys().cloned().collect())
        .unwrap_or_default()
}

// ---------------------------------------------------------------------------
// Extra: opening a room shows its recent messages without asking for more
// ---------------------------------------------------------------------------

/// While a room is not open, the sync only keeps its newest message up to
/// date. So after some time away a device knows just the last message of a
/// room. Opening the room must still show the recent ones: the core loads
/// a first page by itself.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t16_opening_a_room_loads_recent_messages() {
    run(async {
        let a = register("a16").await;
        let b = register("b16").await;
        let room_id = shared_room(&a, &b, "Burst").await;

        // A sends a burst while B is away.
        t("shutdown", b.core.shutdown()).await;
        let mut a_timeline = Seen::new(
            t("timeline", a.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let total = 12;
        let expected: Vec<String> = (0..total).map(|n| format!("burst {n:02}")).collect();
        for body in &expected {
            t("send", a.core.send_text(&room_id, body)).await.unwrap();
        }
        a_timeline
            .wait_latest("all are sent", |entries| {
                let sent = messages(entries)
                    .iter()
                    .filter(|m| m.send_state == SendState::Sent)
                    .count();
                (sent == total).then_some(())
            })
            .await;
        // B comes back; its room list catches up with the last one.
        t("restore", b.core.restore())
            .await
            .unwrap()
            .expect("saved session");
        wait_running(&b.core).await;
        let mut b_rooms = Seen::new(b.core.watch_rooms());
        b_rooms
            .wait_latest("B's room list shows the last message", |rooms| {
                rooms
                    .iter()
                    .find(|r| r.id == room_id)
                    .and_then(|r| r.last_message.as_ref())
                    .filter(|m| m.text == expected[total - 1])
                    .map(|_| ())
            })
            .await;

        // B opens the room and never asks for older messages.
        let mut b_timeline = Seen::new(
            t("timeline", b.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        b_timeline
            .wait_latest("B sees the whole burst, in order", |entries| {
                let texts: Vec<&str> = messages(entries).into_iter().filter_map(text_of).collect();
                (texts == expected).then_some(())
            })
            .await;

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

// ---------------------------------------------------------------------------
// Extra: stopping right after starting
// ---------------------------------------------------------------------------

/// Start the sync and stop it at once, again and again. Every stop must be
/// quick (the SDK can lose a "stop" that comes a moment after a start), and
/// the device must work normally afterwards.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t17_stop_right_after_start() {
    run(async {
        let a = register("a17").await;
        let b = register("b17").await;
        let room_id = shared_room(&a, &b, "Stop and go").await;

        for round in 0..12 {
            let started = std::time::Instant::now();
            t("shutdown", b.core.shutdown()).await;
            let took = started.elapsed();
            assert!(
                took < std::time::Duration::from_secs(5),
                "round {round}: stopping took {took:?}"
            );
            // No waiting for anything here: the next stop comes at once.
            t("restore", b.core.restore())
                .await
                .unwrap()
                .expect("saved session");
        }

        // Still one healthy device: a message from A arrives and is readable.
        wait_running(&b.core).await;
        let mut a_timeline = Seen::new(
            t("timeline", a.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        let mut b_timeline = Seen::new(
            t("timeline", b.core.watch_timeline(&room_id))
                .await
                .unwrap(),
        );
        send_and_wait(&a, &mut a_timeline, &room_id, "still there?").await;
        b_timeline
            .wait_latest("B reads the message", |entries| {
                find_text(entries, "still there?").map(|_| ())
            })
            .await;

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

/// Signals: short messages straight to the devices of a room's people,
/// encrypted, not stored in the room.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t18_signals_between_two_people() {
    run(async {
        let a = register("a18").await;
        let b = register("b18").await;
        let room_id = shared_room(&a, &b, "Signals").await;
        let kind = wren_core::app_type("test.cursor");

        // Sent before B listens: B still gets it (the last one of each
        // person is kept for a minute).
        let first = serde_json::json!({ "doc": "d1", "at": 3 });
        let sent = t(
            "send",
            a.core.send_signal(&room_id, &kind, &first.to_string()),
        )
        .await
        .unwrap();
        assert!(sent >= 1, "sent to {sent} devices");
        let mut b_signals = Seen::new(
            t(
                "watch",
                b.core
                    .watch_signals(&room_id, &wren_core::app_type("test.")),
            )
            .await
            .unwrap(),
        );
        let got = b_signals
            .wait("B gets the first signal", |all| all.last().cloned())
            .await;
        assert_eq!(got.sender_id, a.user_id());
        assert_eq!(got.room_id, room_id);
        assert_eq!(got.event_type, kind);
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&got.content_json).unwrap(),
            first
        );

        // And one sent while B listens.
        let second = serde_json::json!({ "doc": "d1", "at": 9 });
        t(
            "send again",
            a.core.send_signal(&room_id, &kind, &second.to_string()),
        )
        .await
        .unwrap();
        b_signals
            .wait("B gets the second signal", |all| {
                all.iter()
                    .any(|s| {
                        serde_json::from_str::<serde_json::Value>(&s.content_json).ok()
                            == Some(second.clone())
                    })
                    .then_some(())
            })
            .await;

        // Outside the Wren namespace: refused.
        assert!(a
            .core
            .send_signal(&room_id, "m.something", "{}")
            .await
            .is_err());

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

/// Someone taken out of a room of a "wipe when left" type: their device
/// deletes the room, and the server forgets it for them.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn t19_taken_out_of_a_room_wipes_it() {
    run(async {
        let a = register("a19").await;
        let b = register("b19").await;
        let room_type = wren_core::app_type("test.list");
        let room_id = t(
            "create room",
            a.core
                .create_room("", vec![b.user_id().to_owned()], Some(room_type.clone())),
        )
        .await
        .unwrap();
        let mut b_rooms = Seen::new(b.core.watch_rooms());
        b_rooms
            .wait_latest("B sees the invite", |rooms| {
                rooms.iter().any(|r| r.id == room_id).then_some(())
            })
            .await;
        t("accept", b.core.accept_invite(&room_id)).await.unwrap();
        let prefix = wren_core::app_type("rec");
        let secret = format!("secret-{}", random_hex(6));
        t(
            "send",
            a.core.send_app_event(
                &room_id,
                &prefix,
                &serde_json::json!({ "t": secret }).to_string(),
            ),
        )
        .await
        .unwrap();
        t("B reads it", async {
            loop {
                if let Ok(events) = b.core.load_app_events(&room_id, &prefix).await {
                    if events.iter().any(|e| e.content_json.contains(&secret)) {
                        break;
                    }
                }
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        })
        .await;

        let wiped = t(
            "wipe when left",
            b.core.forget_rooms_when_left(vec![room_type.clone()]),
        )
        .await
        .unwrap();
        assert!(wiped.is_empty(), "nothing to wipe yet: {wiped:?}");

        t("A takes B out", a.core.remove_member(&room_id, b.user_id()))
            .await
            .unwrap();
        b_rooms
            .wait_latest("the room is gone for B", |rooms| {
                (!rooms.iter().any(|r| r.id == room_id)).then_some(())
            })
            .await;
        t("B's device wipes the room", async {
            loop {
                if matches!(
                    b.core.load_app_events(&room_id, &prefix).await,
                    Err(WrenError::NotFound { .. })
                ) {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        })
        .await;

        // The server no longer gives B the room's history.
        let url = format!(
            "{}/_matrix/client/v3/rooms/{}/messages?dir=b&limit=50",
            homeserver(),
            urlencode(&room_id)
        );
        let res = http()
            .get(url)
            .bearer_auth(b.access_token())
            .send()
            .await
            .unwrap();
        let status = res.status();
        let body = res.text().await.unwrap_or_default();
        let events = serde_json::from_str::<serde_json::Value>(&body)
            .ok()
            .and_then(|v| v["chunk"].as_array().map(|c| c.len()))
            .unwrap_or(0);
        assert!(
            !status.is_success() || events == 0,
            "server still gives history: {status} {body}"
        );

        // Still wiped after a restart. The app asks for the wipe on every
        // start: the first sync may bring the left room back for a moment,
        // with nothing in it the server still gives.
        t("shutdown", b.core.shutdown()).await;
        t("restore", b.core.restore())
            .await
            .unwrap()
            .expect("session");
        t(
            "wipe on start",
            b.core.forget_rooms_when_left(vec![room_type.clone()]),
        )
        .await
        .unwrap();
        t("still wiped", async {
            loop {
                match b.core.load_app_events(&room_id, &prefix).await {
                    Err(WrenError::NotFound { .. }) => break,
                    Ok(events) => assert!(
                        !events.iter().any(|e| e.content_json.contains(&secret)),
                        "the old data came back after a restart"
                    ),
                    Err(_) => {}
                }
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        })
        .await;

        t("shutdown", a.core.shutdown()).await;
        t("shutdown", b.core.shutdown()).await;
    })
    .await;
}

fn urlencode(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            'A'..='Z' | 'a'..='z' | '0'..='9' | '-' | '_' | '.' | '~' => c.to_string(),
            _ => c.to_string().bytes().map(|b| format!("%{b:02X}")).collect(),
        })
        .collect()
}
