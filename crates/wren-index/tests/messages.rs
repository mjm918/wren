//! Chat messages that are edited and removed, fed in every order a chat
//! can give them: new ones as they come, old ones backwards.

use std::path::Path;

use wren_index::{DocBlock, DocInfo, Index, MessageVersion, Piece, PieceKind, Query};

const KEY: [u8; 32] = [7; 32];
const ROOM: &str = "!launch:wren.test";
const OTHER_ROOM: &str = "!office:wren.test";
const AINA: &str = "@aina:wren.test";
const WEI: &str = "@wei:wren.test";

fn open(dir: &Path) -> Index {
    Index::open(dir, &KEY).unwrap()
}

fn msg(id: &str, author: &str, time_ms: i64, text: &str) -> Piece {
    Piece {
        id: id.into(),
        kind: PieceKind::Message,
        source_id: ROOM.into(),
        source_title: "launch".into(),
        anchor: id.into(),
        author_id: author.into(),
        author_name: author.trim_start_matches('@').into(),
        time_ms,
        text: text.into(),
        context: String::new(),
    }
}

fn first(id: &str, author: &str, time_ms: i64, text: &str) -> MessageVersion {
    MessageVersion::first(msg(id, author, time_ms, text))
}

/// An edit of the message `id`, made at `time_ms`.
fn edit(id: &str, edit_id: &str, author: &str, time_ms: i64, text: &str) -> MessageVersion {
    MessageVersion::edit(msg(id, author, time_ms, text), edit_id, time_ms)
}

/// The ids found for these words.
fn found(index: &Index, words: &str) -> Vec<String> {
    index
        .search(&Query::new(words))
        .unwrap()
        .hits
        .into_iter()
        .map(|h| h.piece.id)
        .collect()
}

/// The one piece found for these words.
fn the_one(index: &Index, words: &str) -> Piece {
    let mut hits = index.search(&Query::new(words)).unwrap().hits;
    assert_eq!(hits.len(), 1, "{words}");
    hits.remove(0).piece
}

#[test]
fn an_edit_replaces_the_text_and_keeps_time_and_writer() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "we launch on monday")])
        .unwrap();
    let changed = index
        .upsert_messages(&[edit("$1", "$e1", AINA, 5_000, "we launch on friday")])
        .unwrap();
    assert_eq!(changed, 1);

    assert!(found(&index, "monday").is_empty());
    let piece = the_one(&index, "friday");
    assert_eq!(piece.id, "$1");
    assert_eq!(piece.anchor, "$1");
    assert_eq!(piece.time_ms, 1_000, "the time of the first version stays");
    assert_eq!(piece.author_id, AINA);
    assert_eq!(index.stats().unwrap().messages, 1);
}

#[test]
fn every_order_ends_the_same() {
    // The first version and two edits, in all six orders.
    let versions = [
        first("$1", AINA, 1_000, "the price is ten"),
        edit("$1", "$e1", AINA, 2_000, "the price is twenty"),
        edit("$1", "$e2", AINA, 3_000, "the price is thirty"),
    ];
    let orders = [
        [0, 1, 2],
        [0, 2, 1],
        [1, 0, 2],
        [1, 2, 0],
        [2, 0, 1],
        [2, 1, 0],
    ];
    for order in orders {
        let dir = tempfile::tempdir().unwrap();
        let index = open(dir.path());
        for i in order {
            index.upsert_messages(&[versions[i].clone()]).unwrap();
        }
        let piece = the_one(&index, "price");
        assert_eq!(piece.text, "the price is thirty", "{order:?}");
        assert_eq!(piece.time_ms, 1_000, "{order:?}");
        assert!(found(&index, "ten").is_empty(), "{order:?}");
        assert!(found(&index, "twenty").is_empty(), "{order:?}");

        // Feeding all of it again, in the usual order, changes nothing.
        assert_eq!(index.upsert_messages(&versions).unwrap(), 0, "{order:?}");
        assert_eq!(the_one(&index, "price").text, "the price is thirty");
    }
}

#[test]
fn an_edit_that_comes_first_is_found_and_gets_its_time_later() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert_messages(&[edit("$1", "$e1", AINA, 9_000, "lunch moved to one")])
        .unwrap();
    let piece = the_one(&index, "lunch");
    assert_eq!(piece.id, "$1");
    assert_eq!(piece.time_ms, 9_000);

    index
        .upsert_messages(&[first("$1", AINA, 4_000, "lunch at noon")])
        .unwrap();
    let piece = the_one(&index, "lunch");
    assert_eq!(piece.text, "lunch moved to one");
    assert_eq!(piece.time_ms, 4_000);
    assert!(found(&index, "noon").is_empty());
}

#[test]
fn only_the_writer_can_edit() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "the door code is blue")])
        .unwrap();
    // Wei sends an "edit" of Aina's message. It does not count.
    let changed = index
        .upsert_messages(&[edit("$1", "$bad", WEI, 2_000, "the door code is red")])
        .unwrap();
    assert_eq!(changed, 0);
    assert_eq!(the_one(&index, "door").text, "the door code is blue");

    // The same when the false edit is read first (old messages, backwards).
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert_messages(&[edit("$1", "$bad", WEI, 2_000, "the door code is red")])
        .unwrap();
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "the door code is blue")])
        .unwrap();
    let piece = the_one(&index, "door");
    assert_eq!(piece.text, "the door code is blue");
    assert_eq!(piece.author_id, AINA);
    // And Aina's own edit still works after that.
    index
        .upsert_messages(&[edit("$1", "$e1", AINA, 3_000, "the door code is green")])
        .unwrap();
    assert_eq!(the_one(&index, "door").text, "the door code is green");
}

#[test]
fn the_edit_of_the_writer_counts_also_after_a_false_edit_that_was_read_first() {
    // A false edit by Wei and two edits by Aina, in every order, and the
    // first version last: how a chat is read backwards.
    let edits = [
        edit("$1", "$bad", WEI, 4_000, "the door code is red"),
        edit("$1", "$e1", AINA, 2_000, "the door code is green"),
        edit("$1", "$e2", AINA, 3_000, "the door code is white"),
    ];
    let orders = [
        [0, 1, 2],
        [0, 2, 1],
        [1, 0, 2],
        [1, 2, 0],
        [2, 0, 1],
        [2, 1, 0],
    ];
    for order in orders {
        let dir = tempfile::tempdir().unwrap();
        let mut index = open(dir.path());
        for i in order {
            index.upsert_messages(&[edits[i].clone()]).unwrap();
        }
        // The app is closed and opened in between.
        index.close().unwrap();
        index = open(dir.path());
        index
            .upsert_messages(&[first("$1", AINA, 1_000, "the door code is blue")])
            .unwrap();
        let piece = the_one(&index, "door");
        assert_eq!(piece.text, "the door code is white", "{order:?}");
        assert_eq!(piece.author_id, AINA, "{order:?}");
        assert_eq!(piece.time_ms, 1_000, "{order:?}");
        for old in ["red", "green", "blue"] {
            assert!(found(&index, old).is_empty(), "{old} {order:?}");
        }

        // Everything again, in the usual order: nothing changes.
        index
            .upsert_messages(&[first("$1", AINA, 1_000, "the door code is blue")])
            .unwrap();
        for i in [1, 2, 0] {
            index.upsert_messages(&[edits[i].clone()]).unwrap();
        }
        assert_eq!(the_one(&index, "door").text, "the door code is white");
        // And a newer edit still works.
        index
            .upsert_messages(&[edit("$1", "$e3", AINA, 9_000, "the door code is black")])
            .unwrap();
        assert_eq!(the_one(&index, "door").text, "the door code is black");
    }
}

/// The same version, but sent in the other room.
fn elsewhere(mut version: MessageVersion) -> MessageVersion {
    version.piece.source_id = OTHER_ROOM.into();
    version.piece.source_title = "office".into();
    version
}

#[test]
fn an_edit_sent_in_another_room_never_counts() {
    // Wei and Aina "edit" a message of this room from another one.
    for author in [WEI, AINA] {
        let bad = elsewhere(edit("$1", "$bad", author, 4_000, "the door code is red"));
        let own = edit("$1", "$e1", AINA, 2_000, "the door code is green");
        let blue = first("$1", AINA, 1_000, "the door code is blue");
        let orders: [[&MessageVersion; 3]; 5] = [
            [&bad, &own, &blue],
            [&own, &bad, &blue],
            [&bad, &blue, &own],
            [&blue, &bad, &own],
            [&blue, &own, &bad],
        ];
        for (n, order) in orders.into_iter().enumerate() {
            let dir = tempfile::tempdir().unwrap();
            let index = open(dir.path());
            for version in order {
                index
                    .upsert_messages(std::slice::from_ref(version))
                    .unwrap();
            }
            let piece = the_one(&index, "door");
            assert_eq!(piece.text, "the door code is green", "{author} {n}");
            assert_eq!(piece.source_id, ROOM, "{author} {n}");
            assert_eq!(piece.author_id, AINA, "{author} {n}");
            assert_eq!(piece.time_ms, 1_000, "{author} {n}");
            // Leaving the other room takes nothing of this one.
            index.delete_source(OTHER_ROOM).unwrap();
            assert_eq!(the_one(&index, "door").text, "the door code is green");
        }
    }
}

#[test]
fn an_edit_that_waits_for_its_message_goes_when_it_is_removed() {
    // The false edit is shown, Aina's own waits. Then hers is removed.
    let feed = |index: &Index| {
        index
            .upsert_messages(&[
                edit("$1", "$bad", WEI, 4_000, "the door code is red"),
                edit("$1", "$e1", AINA, 2_000, "the door code is green"),
            ])
            .unwrap();
    };
    let blue = first("$1", AINA, 1_000, "the door code is blue");

    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    feed(&index);
    index.delete_for_good(ROOM, &["$e1".into()]).unwrap();
    index.upsert_messages(std::slice::from_ref(&blue)).unwrap();
    assert_eq!(the_one(&index, "door").text, "the door code is blue");

    // The false one is removed: Aina's counts when her message is read.
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    feed(&index);
    let lost = index.delete_for_good(ROOM, &["$bad".into()]).unwrap();
    assert_eq!(lost, ["$1"]);
    index.upsert_messages(std::slice::from_ref(&blue)).unwrap();
    assert_eq!(the_one(&index, "door").text, "the door code is green");

    // The same, but an older edit of hers is read before her message.
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    feed(&index);
    index.delete_for_good(ROOM, &["$bad".into()]).unwrap();
    index
        .upsert_messages(&[
            edit("$1", "$e0", AINA, 1_500, "the door code is pink"),
            blue.clone(),
        ])
        .unwrap();
    assert_eq!(the_one(&index, "door").text, "the door code is green");

    // The message itself is removed: nothing of it comes back.
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    feed(&index);
    index.delete_for_good(ROOM, &["$1".into()]).unwrap();
    index.upsert_messages(std::slice::from_ref(&blue)).unwrap();
    assert!(found(&index, "door").is_empty());

    // Out of the room and in again: what waited is forgotten too.
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    feed(&index);
    index.delete_source(ROOM).unwrap();
    index.upsert_messages(std::slice::from_ref(&blue)).unwrap();
    assert_eq!(the_one(&index, "door").text, "the door code is blue");

    // The same after everything was cleared.
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    feed(&index);
    index.clear().unwrap();
    index.upsert_messages(std::slice::from_ref(&blue)).unwrap();
    assert_eq!(the_one(&index, "door").text, "the door code is blue");
}

#[test]
fn a_removed_message_never_comes_back() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert_messages(&[
            first("$1", AINA, 1_000, "my password is tulip"),
            first("$2", WEI, 2_000, "see you at the tulip farm"),
        ])
        .unwrap();
    let lost = index.delete_for_good(ROOM, &["$1".into()]).unwrap();
    assert!(lost.is_empty());
    assert_eq!(found(&index, "tulip"), ["$2"]);

    // The chat is read again, backwards: the edit first, then the message.
    index
        .upsert_messages(&[edit("$1", "$e1", AINA, 1_500, "my password is tulip2")])
        .unwrap();
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "my password is tulip")])
        .unwrap();
    assert_eq!(found(&index, "tulip"), ["$2"]);
    assert!(found(&index, "password").is_empty());
    assert_eq!(index.stats().unwrap().messages, 1);

    // It also holds after the index was closed and opened.
    index.close().unwrap();
    let index = open(dir.path());
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "my password is tulip")])
        .unwrap();
    assert!(found(&index, "password").is_empty());
}

#[test]
fn a_removal_can_come_before_the_message() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    // Reading backwards, the removal is seen before what it removes.
    index.delete_for_good(ROOM, &["$1".into()]).unwrap();
    assert_eq!(
        index
            .upsert_messages(&[
                edit("$1", "$e1", AINA, 2_000, "secret plan b"),
                first("$1", AINA, 1_000, "secret plan a"),
            ])
            .unwrap(),
        0
    );
    assert!(found(&index, "secret").is_empty());
}

#[test]
fn removing_an_edit_takes_its_text_out_and_asks_for_the_first_version() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert_messages(&[
            first("$1", AINA, 1_000, "the meeting is in room four"),
            edit(
                "$1",
                "$e1",
                AINA,
                2_000,
                "the meeting is in my flat at rose street",
            ),
        ])
        .unwrap();
    // Aina removes the edit, not the message.
    let lost = index.delete_for_good(ROOM, &["$e1".into()]).unwrap();
    assert_eq!(lost, ["$1"]);
    assert!(found(&index, "rose").is_empty());
    assert!(found(&index, "meeting").is_empty());

    // The removed edit never counts again; the first version does.
    index
        .upsert_messages(&[
            edit(
                "$1",
                "$e1",
                AINA,
                2_000,
                "the meeting is in my flat at rose street",
            ),
            first("$1", AINA, 1_000, "the meeting is in room four"),
        ])
        .unwrap();
    assert!(found(&index, "rose").is_empty());
    assert_eq!(
        the_one(&index, "meeting").text,
        "the meeting is in room four"
    );

    // Removing an old edit that is not the shown text changes nothing.
    index
        .upsert_messages(&[
            edit("$1", "$e2", AINA, 3_000, "the meeting is in room five"),
            edit("$1", "$e3", AINA, 4_000, "the meeting is in room six"),
        ])
        .unwrap();
    assert!(index
        .delete_for_good(ROOM, &["$e2".into()])
        .unwrap()
        .is_empty());
    assert_eq!(
        the_one(&index, "meeting").text,
        "the meeting is in room six"
    );
}

#[test]
fn a_removal_only_reaches_its_own_room() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "keep this note")])
        .unwrap();
    // A removal in another room names a message of this room.
    index.delete_for_good(OTHER_ROOM, &["$1".into()]).unwrap();
    assert_eq!(found(&index, "note"), ["$1"]);
    assert!(index.delete_for_good("", &["$1".into()]).is_err());
}

#[test]
fn a_removal_in_another_room_does_not_block_a_message_for_good() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    // Another room names two messages of this room as removed: one we
    // have, one we have not read yet.
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "keep this note")])
        .unwrap();
    index
        .delete_for_good(OTHER_ROOM, &["$1".into(), "$2".into(), "$e1".into()])
        .unwrap();

    // Both still take new text: an edit of the first, and the second when
    // its page of history is read.
    assert_eq!(
        index
            .upsert_messages(&[edit("$1", "$e1", AINA, 2_000, "keep this memo")])
            .unwrap(),
        1
    );
    assert_eq!(found(&index, "memo"), ["$1"]);
    assert_eq!(
        index
            .upsert_messages(&[first("$2", AINA, 3_000, "a later letter")])
            .unwrap(),
        1
    );
    assert_eq!(found(&index, "letter"), ["$2"]);

    // A removal in their own room still works, also after the other one.
    index.delete_for_good(ROOM, &["$2".into()]).unwrap();
    assert!(found(&index, "letter").is_empty());
    assert_eq!(
        index
            .upsert_messages(&[first("$2", AINA, 3_000, "a later letter")])
            .unwrap(),
        0
    );
}

#[test]
fn leaving_a_room_and_clearing_forget_what_was_removed() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index.delete_for_good(ROOM, &["$1".into()]).unwrap();
    index.delete_for_good(OTHER_ROOM, &["$9".into()]).unwrap();

    // Out of the room: all we knew about it goes, also the list of what
    // was removed in it. (The app never feeds a room it is not in.)
    index.delete_source(ROOM).unwrap();
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "back again")])
        .unwrap();
    assert_eq!(found(&index, "back"), ["$1"]);

    // The other room's list is still there.
    let mut other = msg("$9", AINA, 1_000, "not this one");
    other.source_id = OTHER_ROOM.into();
    assert_eq!(
        index
            .upsert_messages(&[MessageVersion::first(other.clone())])
            .unwrap(),
        0
    );
    // Until the whole index is cleared.
    index.clear().unwrap();
    assert_eq!(
        index
            .upsert_messages(&[MessageVersion::first(other)])
            .unwrap(),
        1
    );
}

#[test]
fn an_edit_makes_the_piece_wait_for_new_meaning_numbers() {
    use std::sync::{atomic::AtomicBool, Arc};
    use wren_index::FakeEmbedder;

    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .set_embedder(Some(Arc::new(FakeEmbedder::default())))
        .unwrap();
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "the cat sat on the mat")])
        .unwrap();
    index
        .embed_waiting(&AtomicBool::new(false), &mut |_| {})
        .unwrap();
    assert_eq!(index.stats().unwrap().waiting, 0);

    // The same text again: nothing to do.
    index
        .upsert_messages(&[first("$1", AINA, 1_000, "the cat sat on the mat")])
        .unwrap();
    assert_eq!(index.stats().unwrap().waiting, 0);
    // New text: the old numbers are gone and the piece waits.
    index
        .upsert_messages(&[edit("$1", "$e1", AINA, 2_000, "the dog sat on the rug")])
        .unwrap();
    let stats = index.stats().unwrap();
    assert_eq!((stats.waiting, stats.embedded), (1, 0));
}

/// A very short answer to `answered`: it keeps the start of that message
/// as its context, the way the app feeds it.
fn answer(id: &str, author: &str, time_ms: i64, text: &str, answered: &str) -> MessageVersion {
    let mut piece = msg(id, author, time_ms, text);
    piece.context = wren_index::message_context(text, Some(answered), None);
    assert!(!piece.context.is_empty(), "the test needs a short answer");
    MessageVersion::first(piece)
}

#[test]
fn a_removed_message_leaves_no_words_with_the_answer_to_it() {
    use std::sync::{atomic::AtomicBool, Arc};
    use wren_index::FakeEmbedder;

    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .set_embedder(Some(Arc::new(FakeEmbedder::default())))
        .unwrap();
    let secret = "the door code is 4471 until friday";
    let other = "lunch is at one today";
    index
        .upsert_messages(&[
            first("$1", AINA, 1_000, secret),
            answer("$2", WEI, 2_000, "ok thanks", secret),
            first("$3", AINA, 3_000, other),
            answer("$4", WEI, 4_000, "see you", other),
        ])
        .unwrap();
    index
        .embed_waiting(&AtomicBool::new(false), &mut |_| {})
        .unwrap();
    assert_eq!(index.stats().unwrap().waiting, 0);
    assert_eq!(the_one(&index, "thanks").context, secret);

    index.delete_for_good(ROOM, &["$1".to_string()]).unwrap();

    // The answer is still there, without the words of what it answered,
    // and its meaning numbers are made again without them.
    let kept = the_one(&index, "thanks");
    assert_eq!(
        (kept.text.as_str(), kept.context.as_str()),
        ("ok thanks", "")
    );
    assert!(found(&index, "door").is_empty());
    let stats = index.stats().unwrap();
    assert_eq!((stats.messages, stats.waiting), (3, 1));
    // An answer to another message keeps its context.
    assert_eq!(the_one(&index, "see").context, other);
}

#[test]
fn an_edit_takes_the_old_words_from_the_answer_to_it() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let before = "my password is hunter2 for the test box";
    index
        .upsert_messages(&[
            first("$1", AINA, 1_000, before),
            answer("$2", WEI, 2_000, "got it", before),
        ])
        .unwrap();
    assert_eq!(the_one(&index, "got").context, before);

    index
        .upsert_messages(&[edit(
            "$1",
            "$e1",
            AINA,
            3_000,
            "sent you the password another way",
        )])
        .unwrap();
    assert_eq!(the_one(&index, "got").context, "");
    assert!(found(&index, "hunter2").is_empty());

    // Removing the edit takes the message out, and nothing of the edit
    // stays with an answer that was written after it.
    let after = "sent you the password another way";
    index
        .upsert_messages(&[answer("$3", WEI, 4_000, "thank you", after)])
        .unwrap();
    assert_eq!(the_one(&index, "thank").context, after);
    index.delete_for_good(ROOM, &["$e1".to_string()]).unwrap();
    assert_eq!(the_one(&index, "thank").context, "");
}

#[test]
fn borrowed_context_is_what_the_lender_reads_as_now() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let before = "my password is hunter2 for the test box";
    let after = "sent you the password another way";
    // The message and its edit are in the index.
    index
        .upsert_messages(&[
            first("$1", AINA, 1_000, before),
            edit("$1", "$e1", AINA, 3_000, after),
        ])
        .unwrap();

    // The chat is read again. The feeder sees the first event of the
    // message, with the old words, and lends them to the answer. The
    // index gives the answer the words the message has now.
    index
        .upsert_messages(&[
            first("$1", AINA, 1_000, before),
            answer("$2", WEI, 2_000, "got it", before).with_context_of("$1"),
        ])
        .unwrap();
    assert_eq!(the_one(&index, "got").context, after);
    assert!(found(&index, "hunter2").is_empty());

    // A lender that was removed, or that is in another room, lends nothing.
    index.delete_for_good(ROOM, &["$1".to_string()]).unwrap();
    index
        .upsert_messages(&[
            answer("$3", WEI, 4_000, "ok then", before).with_context_of("$1"),
            answer("$4", WEI, 5_000, "fine", before).with_context_of("$nobody"),
        ])
        .unwrap();
    assert_eq!(the_one(&index, "then").context, "");
    assert_eq!(the_one(&index, "fine").context, "");

    // Without a name for the lender the context is taken as it is given.
    index
        .upsert_messages(&[answer("$5", WEI, 6_000, "sure", "Lunch at one?")])
        .unwrap();
    assert_eq!(the_one(&index, "sure").context, "Lunch at one?");
}

#[test]
fn only_answers_in_the_same_room_give_their_context_back() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let said = "the door code is 4471 until friday";
    // The same words were said in two rooms, each with a short answer.
    let mut there = msg("$o1", AINA, 1_000, said);
    there.source_id = OTHER_ROOM.into();
    let mut there_answer = msg("$o2", WEI, 2_000, "noted");
    there_answer.source_id = OTHER_ROOM.into();
    there_answer.context = wren_index::message_context("noted", Some(said), None);
    index
        .upsert_messages(&[
            first("$1", AINA, 1_000, said),
            answer("$2", WEI, 2_000, "ok thanks", said),
            MessageVersion::first(there),
            MessageVersion::first(there_answer),
        ])
        .unwrap();
    index.delete_for_good(ROOM, &["$1".to_string()]).unwrap();
    assert_eq!(the_one(&index, "thanks").context, "");
    assert_eq!(the_one(&index, "noted").context, said);
}

#[test]
fn source_ids_lists_rooms_and_docs_apart() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    assert!(index.source_ids(PieceKind::Message).unwrap().is_empty());

    let mut other = msg("$2", WEI, 2_000, "hello office");
    other.source_id = OTHER_ROOM.into();
    index
        .upsert_messages(&[
            first("$1", AINA, 1_000, "hello launch"),
            MessageVersion::first(other),
        ])
        .unwrap();
    let doc = DocInfo {
        doc_id: "doc-1".into(),
        title: "Handbook".into(),
        ..DocInfo::default()
    };
    let blocks = [DocBlock {
        anchor: "b1".into(),
        text: "Leave is fourteen days a year.".into(),
        ..DocBlock::default()
    }];
    index
        .replace_source("doc-1", &wren_index::doc_pieces(&doc, &blocks))
        .unwrap();

    assert_eq!(
        index.source_ids(PieceKind::Message).unwrap(),
        [ROOM, OTHER_ROOM]
    );
    assert_eq!(index.source_ids(PieceKind::Doc).unwrap(), ["doc-1"]);

    // Pieces by id, in the order asked for; unknown ids are left out.
    let pieces = index
        .pieces(&["$2".into(), "nothing".into(), "$1".into()])
        .unwrap();
    let texts: Vec<&str> = pieces.iter().map(|p| p.text.as_str()).collect();
    assert_eq!(texts, ["hello office", "hello launch"]);
    assert_eq!(pieces[1].source_title, "launch");
    assert_eq!(pieces[1].author_id, AINA);

    index.delete_source(OTHER_ROOM).unwrap();
    index.delete_source("doc-1").unwrap();
    assert_eq!(index.source_ids(PieceKind::Message).unwrap(), [ROOM]);
    assert!(index.source_ids(PieceKind::Doc).unwrap().is_empty());
}
