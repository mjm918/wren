//! Tests of the index through its public API. All run offline, with the
//! fake embedder.

use std::{
    fs,
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    thread,
    time::Instant,
};

use wren_index::{
    doc_pieces, ContextOptions, DocBlock, DocInfo, EmbedFor, Embedded, Embedder, FakeEmbedder,
    Index, IndexError, Piece, PieceKind, Query, Results, Why, INDEX_FILE_NAME,
};

const KEY: [u8; 32] = [7; 32];
const OTHER_KEY: [u8; 32] = [8; 32];

const ROOM_LAUNCH: &str = "!launch:wren.test";
const ROOM_OFFICE: &str = "!office:wren.test";
const AINA: &str = "@aina:wren.test";
const WEI: &str = "@wei:wren.test";

fn open(dir: &Path) -> Index {
    Index::open(dir, &KEY).unwrap()
}

fn msg(id: &str, room: &str, author: &str, time_ms: i64, text: &str) -> Piece {
    Piece {
        id: id.into(),
        kind: PieceKind::Message,
        source_id: room.into(),
        source_title: room
            .trim_start_matches('!')
            .split(':')
            .next()
            .unwrap()
            .into(),
        anchor: id.into(),
        author_id: author.into(),
        author_name: author
            .trim_start_matches('@')
            .split(':')
            .next()
            .unwrap()
            .into(),
        time_ms,
        text: text.into(),
        context: String::new(),
    }
}

fn ids(results: &Results) -> Vec<&str> {
    results.hits.iter().map(|h| h.piece.id.as_str()).collect()
}

fn find(index: &Index, text: &str) -> Results {
    index.search(&Query::new(text)).unwrap()
}

fn fake() -> Arc<FakeEmbedder> {
    Arc::new(FakeEmbedder::new(256))
}

/// Gives the index a fake model and makes all meaning numbers.
fn embed_all(index: &Index, embedder: Arc<FakeEmbedder>) {
    index.set_embedder(Some(embedder)).unwrap();
    index
        .embed_waiting(&AtomicBool::new(false), &mut |_| {})
        .unwrap();
}

fn never_stop() -> AtomicBool {
    AtomicBool::new(false)
}

#[test]
fn a_piece_is_stored_and_found_as_it_was() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    assert!(index.started_empty());

    let piece = Piece {
        id: "$e1".into(),
        kind: PieceKind::Message,
        source_id: ROOM_LAUNCH.into(),
        source_title: "#launch".into(),
        anchor: "$e1".into(),
        author_id: AINA.into(),
        author_name: "Aina".into(),
        time_ms: 1_772_590_500_000,
        text: "We launch version 2.0 on Friday.".into(),
        context: String::new(),
    };
    assert_eq!(index.upsert(std::slice::from_ref(&piece)).unwrap(), 1);

    let found = find(&index, "launch");
    assert_eq!(found.hits.len(), 1);
    assert_eq!(found.hits[0].piece, piece);
    assert_eq!(found.hits[0].why, Why::Words);
    assert!(found.hits[0].score > 0.0 && found.hits[0].score <= 1.0);
    assert!(!found.used_meaning);
    assert_eq!(found.waiting, 1);

    // Case and accents do not matter.
    assert_eq!(ids(&find(&index, "LAUNCH FRIDAY")), vec!["$e1"]);
    assert_eq!(ids(&find(&index, "fridáy")), vec!["$e1"]);
    // A word we do not have finds nothing.
    assert!(find(&index, "budget").hits.is_empty());
}

#[test]
fn storing_the_same_piece_again_changes_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let pieces = vec![
        msg("$1", ROOM_LAUNCH, AINA, 10, "the launch is on friday"),
        msg("$2", ROOM_LAUNCH, WEI, 20, "the budget is approved"),
    ];
    assert_eq!(index.upsert(&pieces).unwrap(), 2);
    embed_all(&index, fake());
    assert_eq!(index.stats().unwrap().embedded, 2);

    assert_eq!(index.upsert(&pieces).unwrap(), 0);
    let stats = index.stats().unwrap();
    assert_eq!((stats.pieces, stats.embedded, stats.waiting), (2, 2, 0));
}

#[test]
fn an_edit_replaces_the_old_text() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[msg("$1", ROOM_LAUNCH, AINA, 10, "the launch is on friday")])
        .unwrap();
    embed_all(&index, fake());

    let edited = msg("$1", ROOM_LAUNCH, AINA, 10, "the launch moved to monday");
    assert_eq!(index.upsert(std::slice::from_ref(&edited)).unwrap(), 1);

    assert!(find(&index, "friday").hits.is_empty());
    let found = find(&index, "monday");
    assert_eq!(found.hits[0].piece.text, "the launch moved to monday");
    // The old meaning numbers are gone until the new ones are made.
    let stats = index.stats().unwrap();
    assert_eq!((stats.pieces, stats.embedded, stats.waiting), (1, 0, 1));
    index.embed_waiting(&never_stop(), &mut |_| {}).unwrap();
    assert_eq!(find(&index, "monday").hits[0].why, Why::Both);
}

#[test]
fn a_change_of_place_keeps_the_meaning_numbers() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[msg("$1", ROOM_LAUNCH, AINA, 10, "the launch is on friday")])
        .unwrap();
    embed_all(&index, fake());

    // Same text, new time and author: nothing to work on again.
    let moved = msg("$1", ROOM_LAUNCH, WEI, 99, "the launch is on friday");
    assert_eq!(index.upsert(&[moved]).unwrap(), 1);
    assert_eq!(index.stats().unwrap().embedded, 1);

    // The meaning search follows the new author and time.
    let mut query = Query::new("launch friday");
    query.author_ids = vec![WEI.into()];
    query.from_ms = Some(50);
    let found = index.search(&query).unwrap();
    assert_eq!(found.hits[0].why, Why::Both);
    query.author_ids = vec![AINA.into()];
    assert!(index.search(&query).unwrap().hits.is_empty());
}

#[test]
fn a_deleted_piece_is_gone_at_once() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg(
                "$1",
                ROOM_LAUNCH,
                AINA,
                10,
                "the secret launch code is tapir",
            ),
            msg("$2", ROOM_LAUNCH, WEI, 20, "the budget is approved"),
        ])
        .unwrap();
    embed_all(&index, fake());
    assert_eq!(ids(&find(&index, "tapir")), vec!["$1"]);

    let removed = index
        .delete(&["$1".to_string(), "$unknown".to_string()])
        .unwrap();
    assert_eq!(removed, 1);

    assert!(find(&index, "tapir").hits.is_empty());
    assert!(find(&index, "secret launch code").hits.is_empty());
    let stats = index.stats().unwrap();
    assert_eq!((stats.pieces, stats.embedded), (1, 1));
    // The other piece is still there.
    assert_eq!(ids(&find(&index, "budget")), vec!["$2"]);
}

#[test]
fn delete_source_removes_a_whole_room_and_its_mark() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$1", ROOM_LAUNCH, AINA, 10, "launch plan one"),
            msg("$2", ROOM_LAUNCH, WEI, 20, "launch plan two"),
            msg("$3", ROOM_OFFICE, WEI, 30, "office launch party"),
        ])
        .unwrap();
    index.set_mark(ROOM_LAUNCH, "token-1").unwrap();
    index.set_mark(ROOM_OFFICE, "token-2").unwrap();
    embed_all(&index, fake());

    assert_eq!(index.delete_source(ROOM_LAUNCH).unwrap(), 2);

    assert_eq!(ids(&find(&index, "launch")), vec!["$3"]);
    assert_eq!(index.get_mark(ROOM_LAUNCH).unwrap(), None);
    assert_eq!(
        index.get_mark(ROOM_OFFICE).unwrap().as_deref(),
        Some("token-2")
    );
    let stats = index.stats().unwrap();
    assert_eq!((stats.pieces, stats.sources, stats.embedded), (1, 1, 1));
    // A room we never saw is fine.
    assert_eq!(index.delete_source("!nowhere:wren.test").unwrap(), 0);
}

#[test]
fn replace_source_drops_what_is_no_longer_in_the_doc() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let info = DocInfo {
        doc_id: "doc1".into(),
        title: "Handbook".into(),
        author_id: AINA.into(),
        author_name: "Aina".into(),
        time_ms: 100,
    };
    let block = |anchor: &str, heading: u8, text: &str| DocBlock {
        anchor: anchor.into(),
        heading,
        text: text.into(),
    };
    let before = vec![
        block("h1", 1, "Leave"),
        block("p1", 0, "Everyone gets 14 days of annual leave."),
        block("h2", 1, "Claims"),
        block("p2", 0, "Send receipts before the 25th."),
    ];
    let pieces = doc_pieces(&info, &before);
    assert_eq!(index.replace_source("doc1", &pieces).unwrap(), 2);
    embed_all(&index, fake());

    // The Claims part is rewritten, the Leave part stays.
    let mut after = before.clone();
    after[3].text = "Send invoices before the 20th.".into();
    let changed = index
        .replace_source("doc1", &doc_pieces(&info, &after))
        .unwrap();
    assert_eq!(changed, 2); // one new, one removed

    assert!(find(&index, "receipts").hits.is_empty());
    assert_eq!(find(&index, "invoices").hits.len(), 1);
    let stats = index.stats().unwrap();
    // The part that did not change kept its meaning numbers.
    assert_eq!((stats.doc_parts, stats.embedded, stats.waiting), (2, 1, 1));

    // A piece of another source is refused, and nothing changes.
    let stray = msg("$x", ROOM_LAUNCH, AINA, 1, "stray");
    assert!(matches!(
        index.replace_source("doc1", &[stray]),
        Err(IndexError::Invalid(_))
    ));
    assert_eq!(index.stats().unwrap().doc_parts, 2);

    // An empty list empties the doc.
    index.replace_source("doc1", &[]).unwrap();
    assert_eq!(index.stats().unwrap().pieces, 0);
}

#[test]
fn doc_parts_are_found_by_their_heading_too() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let info = DocInfo {
        doc_id: "doc1".into(),
        title: "Handbook".into(),
        ..DocInfo::default()
    };
    let blocks = vec![
        DocBlock {
            anchor: "h".into(),
            heading: 1,
            text: "Parking".into(),
        },
        DocBlock {
            anchor: "p".into(),
            heading: 0,
            text: "Use level B2 and show your pass.".into(),
        },
    ];
    index
        .replace_source("doc1", &doc_pieces(&info, &blocks))
        .unwrap();
    // A message context is NOT read by word search.
    let mut reply = msg("$1", ROOM_OFFICE, WEI, 5, "ok thanks");
    reply.context = "where is the parking?".into();
    index.upsert(&[reply]).unwrap();

    let found = find(&index, "parking");
    assert_eq!(found.hits.len(), 1);
    assert_eq!(found.hits[0].piece.kind, PieceKind::Doc);
    assert_eq!(found.hits[0].piece.context, "Handbook › Parking");
    assert_eq!(found.hits[0].piece.anchor, "p");
    assert_eq!(
        found.hits[0].snippet_text(),
        "Use level B2 and show your pass."
    );
}

#[test]
fn filters_narrow_the_search() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let mut doc = msg("doc1#a", "doc1", AINA, 400, "launch checklist for the team");
    doc.kind = PieceKind::Doc;
    index
        .upsert(&[
            msg("$1", ROOM_LAUNCH, AINA, 100, "launch plan draft"),
            msg("$2", ROOM_LAUNCH, WEI, 200, "launch plan final"),
            msg("$3", ROOM_OFFICE, WEI, 300, "office launch party"),
            doc,
        ])
        .unwrap();
    embed_all(&index, fake());

    let search = |change: &dyn Fn(&mut Query)| {
        let mut query = Query::new("launch");
        change(&mut query);
        let results = index.search(&query).unwrap();
        let mut found: Vec<String> = results.hits.iter().map(|h| h.piece.id.clone()).collect();
        found.sort();
        found
    };

    assert_eq!(search(&|_| {}), vec!["$1", "$2", "$3", "doc1#a"]);
    assert_eq!(search(&|q| q.kinds = vec![PieceKind::Doc]), vec!["doc1#a"]);
    assert_eq!(
        search(&|q| q.kinds = vec![PieceKind::Message]),
        vec!["$1", "$2", "$3"]
    );
    assert_eq!(
        search(&|q| q.source_ids = vec![ROOM_LAUNCH.into()]),
        vec!["$1", "$2"]
    );
    assert_eq!(
        search(&|q| q.source_ids = vec![ROOM_OFFICE.into(), "doc1".into()]),
        vec!["$3", "doc1#a"]
    );
    assert_eq!(
        search(&|q| q.author_ids = vec![WEI.into()]),
        vec!["$2", "$3"]
    );
    assert_eq!(
        search(&|q| q.from_ms = Some(200)),
        vec!["$2", "$3", "doc1#a"]
    );
    assert_eq!(search(&|q| q.to_ms = Some(200)), vec!["$1", "$2"]);
    assert_eq!(
        search(&|q| {
            q.from_ms = Some(150);
            q.to_ms = Some(350);
            q.author_ids = vec![WEI.into()];
            q.source_ids = vec![ROOM_LAUNCH.into()];
        }),
        vec!["$2"]
    );
    // A room or a person we do not know: nothing, and no error.
    assert!(search(&|q| q.source_ids = vec!["!nowhere:wren.test".into()]).is_empty());
    assert!(search(&|q| q.author_ids = vec!["@nobody:wren.test".into()]).is_empty());
    // The limit is kept.
    assert_eq!(search(&|q| q.limit = 2).len(), 2);
}

#[test]
fn filters_also_hold_for_pieces_found_by_meaning() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$1", ROOM_LAUNCH, AINA, 100, "annual leave is 14 days"),
            msg("$2", ROOM_OFFICE, WEI, 200, "sick leave needs a note"),
        ])
        .unwrap();
    embed_all(
        &index,
        Arc::new(FakeEmbedder::new(256).same_meaning("holiday", "leave")),
    );

    let mut query = Query::new("holiday");
    let all = index.search(&query).unwrap();
    assert_eq!(all.hits.len(), 2);
    assert!(all.hits.iter().all(|h| h.why == Why::Meaning));

    query.source_ids = vec![ROOM_OFFICE.into()];
    assert_eq!(ids(&index.search(&query).unwrap()), vec!["$2"]);
    query.source_ids.clear();
    query.to_ms = Some(150);
    assert_eq!(ids(&index.search(&query).unwrap()), vec!["$1"]);
    query.to_ms = None;
    query.kinds = vec![PieceKind::Doc];
    assert!(index.search(&query).unwrap().hits.is_empty());
}

#[test]
fn the_best_match_comes_first() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$one", ROOM_LAUNCH, AINA, 10, "the budget was cut again"),
            msg("$both", ROOM_LAUNCH, AINA, 20, "budget meeting on tuesday"),
            msg(
                "$other",
                ROOM_LAUNCH,
                AINA,
                30,
                "the meeting room is booked",
            ),
            msg("$none", ROOM_LAUNCH, AINA, 40, "lunch at one"),
        ])
        .unwrap();

    // Words only: the piece with every word wins.
    let found = find(&index, "budget meeting");
    assert_eq!(found.hits[0].piece.id, "$both");
    assert_eq!(found.hits.len(), 3);
    assert!(found.hits[0].score > found.hits[1].score);
    assert!(found.hits.windows(2).all(|w| w[0].score >= w[1].score));

    // With meaning it still wins, and says it was found both ways.
    embed_all(&index, fake());
    let found = find(&index, "budget meeting");
    assert_eq!(found.hits[0].piece.id, "$both");
    assert_eq!(found.hits[0].why, Why::Both);
    assert!((found.hits[0].score - 1.0).abs() < 1e-6);
}

#[test]
fn equal_matches_come_newest_first() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$old", ROOM_LAUNCH, AINA, 100, "standup at ten"),
            msg("$new", ROOM_LAUNCH, AINA, 300, "standup at ten"),
            msg("$mid", ROOM_LAUNCH, AINA, 200, "standup at ten"),
        ])
        .unwrap();
    assert_eq!(ids(&find(&index, "standup")), vec!["$new", "$mid", "$old"]);
    embed_all(&index, fake());
    assert_eq!(
        ids(&find(&index, "standup at ten")),
        vec!["$new", "$mid", "$old"]
    );
}

/// A model that is slow to get into memory, like the real one: the first
/// use takes a while, and until then it says it is not ready.
struct SlowToLoad {
    inner: FakeEmbedder,
    loaded: AtomicBool,
    load_time: std::time::Duration,
}

impl Embedder for SlowToLoad {
    fn id(&self) -> String {
        self.inner.id()
    }
    fn dims(&self) -> usize {
        self.inner.dims()
    }
    fn embed(&self, texts: &[String], what: EmbedFor) -> wren_index::Result<Vec<Vec<f32>>> {
        if !self.loaded.load(Ordering::SeqCst) {
            thread::sleep(self.load_time);
            self.loaded.store(true, Ordering::SeqCst);
        }
        self.inner.embed(texts, what)
    }
    fn is_ready(&self) -> bool {
        self.loaded.load(Ordering::SeqCst)
    }
}

#[test]
fn a_search_never_waits_for_a_model_that_is_not_in_memory() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$leave", ROOM_OFFICE, AINA, 10, "annual leave is 14 days"),
            msg("$holiday", ROOM_OFFICE, AINA, 20, "public holiday list"),
        ])
        .unwrap();
    let same = FakeEmbedder::new(256).same_meaning("holiday", "leave");
    embed_all(&index, Arc::new(same.clone()));
    // The same model again, but out of memory (as after a long idle time).
    let load_time = std::time::Duration::from_millis(600);
    let slow = Arc::new(SlowToLoad {
        inner: same,
        loaded: AtomicBool::new(false),
        load_time,
    });
    assert!(!index.set_embedder(Some(slow.clone())).unwrap());

    // The first search answers at once, by words.
    let start = Instant::now();
    let found = find(&index, "holiday");
    assert!(start.elapsed() < load_time / 2, "{:?}", start.elapsed());
    assert!(!found.used_meaning);
    assert_eq!(ids(&found), ["$holiday"]);

    // It started the load in the background: soon a search finds by
    // meaning too, with no wait of its own.
    let deadline = Instant::now() + load_time * 10;
    while !slow.is_ready() {
        assert!(Instant::now() < deadline, "the model was never loaded");
        thread::sleep(std::time::Duration::from_millis(20));
    }
    let found = find(&index, "holiday");
    assert!(found.used_meaning);
    assert_eq!(ids(&found), ["$holiday", "$leave"]);
}

#[test]
fn the_texts_for_an_ai_answer_wait_for_the_model() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[msg(
            "$leave",
            ROOM_OFFICE,
            AINA,
            10,
            "annual leave is 14 days",
        )])
        .unwrap();
    let same = FakeEmbedder::new(256).same_meaning("holiday", "leave");
    embed_all(&index, Arc::new(same.clone()));
    let slow = Arc::new(SlowToLoad {
        inner: same,
        loaded: AtomicBool::new(false),
        load_time: std::time::Duration::from_millis(200),
    });
    index.set_embedder(Some(slow)).unwrap();

    // Found by meaning alone, on the very first call.
    let blocks = index
        .context_for(&Query::new("holiday"), ContextOptions::default())
        .unwrap();
    assert_eq!(blocks.len(), 1);
    assert_eq!(blocks[0].piece_id, "$leave");
}

#[test]
fn why_says_how_a_piece_was_found() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$leave", ROOM_OFFICE, AINA, 10, "annual leave is 14 days"),
            msg(
                "$holiday",
                ROOM_OFFICE,
                AINA,
                20,
                "public holiday list for 2026",
            ),
        ])
        .unwrap();
    embed_all(
        &index,
        Arc::new(FakeEmbedder::new(256).same_meaning("holiday", "leave")),
    );

    let found = find(&index, "holiday");
    assert!(found.used_meaning);
    let why = |id: &str| found.hits.iter().find(|h| h.piece.id == id).unwrap().why;
    assert_eq!(why("$holiday"), Why::Both);
    assert_eq!(why("$leave"), Why::Meaning);
    // Found by word and meaning beats found by meaning alone.
    assert_eq!(found.hits[0].piece.id, "$holiday");
    // A meaning-only hit shows the start of its text, with nothing marked.
    let leave = found.hits.iter().find(|h| h.piece.id == "$leave").unwrap();
    assert_eq!(leave.snippet_text(), "annual leave is 14 days");
    assert!(leave.snippet.iter().all(|part| !part.hit));
}

#[test]
fn a_question_about_nothing_we_have_finds_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[msg("$1", ROOM_OFFICE, AINA, 10, "annual leave is 14 days")])
        .unwrap();
    embed_all(&index, fake());
    // Far away in meaning and no shared word: not a hit.
    let found = find(&index, "xyzzy plugh");
    assert!(found.used_meaning);
    assert!(found.hits.is_empty());
}

#[test]
fn snippets_mark_the_found_words() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let long = format!(
        "{} The new price is RM 49.90 per seat. {}",
        "Filler sentence about nothing much. ".repeat(30),
        "More filler after the fact. ".repeat(30)
    );
    index
        .upsert(&[
            msg(
                "$short",
                ROOM_LAUNCH,
                AINA,
                10,
                "Launch day is Friday, not Thursday.",
            ),
            msg("$long", ROOM_LAUNCH, AINA, 20, &long),
        ])
        .unwrap();

    let found = find(&index, "friday launch");
    let hit = &found.hits[0];
    assert_eq!(hit.snippet_text(), "Launch day is Friday, not Thursday.");
    let marked: Vec<&str> = hit
        .snippet
        .iter()
        .filter(|p| p.hit)
        .map(|p| p.text.as_str())
        .collect();
    assert_eq!(marked, vec!["Launch", "Friday"]);

    // A long text gives a short cut around the found word.
    let found = find(&index, "price");
    let hit = &found.hits[0];
    let snippet = hit.snippet_text();
    assert!(snippet.contains("price is RM 49.90"), "{snippet}");
    assert!(snippet.chars().count() < 400, "{}", snippet.chars().count());
    assert!(
        snippet.starts_with('…') && snippet.ends_with('…'),
        "{snippet}"
    );
    assert!(hit.snippet.iter().any(|p| p.hit && p.text == "price"));
}

#[test]
fn chinese_is_found_by_word_inside_a_longer_run() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$zh1", ROOM_LAUNCH, WEI, 10, "安卓版的发布日期定在下周五。"),
            msg("$zh2", ROOM_OFFICE, WEI, 20, "数据库每天凌晨自动备份一次"),
            msg("$mix", ROOM_LAUNCH, WEI, 30, "版本2.0的release notes写好了"),
        ])
        .unwrap();

    // Two-character words, in the middle of a run with no spaces.
    assert_eq!(ids(&find(&index, "发布")), vec!["$zh1"]);
    assert_eq!(ids(&find(&index, "备份")), vec!["$zh2"]);
    assert_eq!(ids(&find(&index, "发布日期")), vec!["$zh1"]);
    // The characters in another order are not the word.
    assert!(find(&index, "布发").hits.is_empty());
    // Chinese and Latin mixed.
    assert_eq!(ids(&find(&index, "版本2.0")), vec!["$mix"]);
    assert_eq!(ids(&find(&index, "release")), vec!["$mix"]);

    // The snippet has the original text back, with the word marked whole.
    let found = find(&index, "发布");
    let hit = &found.hits[0];
    assert_eq!(hit.snippet_text(), "安卓版的发布日期定在下周五。");
    let marked: Vec<&str> = hit
        .snippet
        .iter()
        .filter(|p| p.hit)
        .map(|p| p.text.as_str())
        .collect();
    assert_eq!(marked, vec!["发布"]);
    assert_eq!(hit.piece.text, "安卓版的发布日期定在下周五。");
}

#[test]
fn malay_is_found_by_word() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg(
                "$ms1",
                ROOM_OFFICE,
                AINA,
                10,
                "Cuti tahunan ialah 14 hari setahun.",
            ),
            msg(
                "$ms2",
                ROOM_OFFICE,
                AINA,
                20,
                "Mesyuarat bajet ditunda ke hari Selasa.",
            ),
            msg(
                "$mix",
                ROOM_OFFICE,
                AINA,
                30,
                "Boleh tolong check harga baru? RM 49.90 je.",
            ),
        ])
        .unwrap();
    assert_eq!(ids(&find(&index, "cuti tahunan")), vec!["$ms1"]);
    assert_eq!(ids(&find(&index, "MESYUARAT")), vec!["$ms2"]);
    assert_eq!(ids(&find(&index, "harga baru")), vec!["$mix"]);
    // "hari" is in two pieces; the one with both words comes first.
    let found = find(&index, "hari selasa");
    assert_eq!(found.hits[0].piece.id, "$ms2");
    assert_eq!(found.hits.len(), 2);
    // While typing: the last word may be unfinished.
    assert_eq!(ids(&find(&index, "mesyu")), vec!["$ms2"]);
}

#[test]
fn emoji_do_not_break_anything() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let text = "Shipped! 🎉🚀 great work team 👩‍💻👍🏽";
    index
        .upsert(&[
            msg("$1", ROOM_LAUNCH, AINA, 10, text),
            msg("$2", ROOM_LAUNCH, AINA, 20, "👍"),
        ])
        .unwrap();
    embed_all(&index, fake());

    let found = find(&index, "shipped");
    assert_eq!(found.hits[0].piece.text, text);
    assert_eq!(found.hits[0].snippet_text(), text);
    // A question of emoji only has no words: no hits, no error.
    assert!(find(&index, "🎉").hits.is_empty());
    assert!(find(&index, "👍🏽 🚀").hits.is_empty());
    // Emoji next to a word do not hide the word.
    assert_eq!(ids(&find(&index, "🎉 team")), vec!["$1"]);
}

#[test]
fn odd_questions_are_safe() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[msg("$1", ROOM_LAUNCH, AINA, 10, "the launch is on friday")])
        .unwrap();
    embed_all(&index, fake());
    for text in [
        "",
        "   ",
        "\"",
        "\"launch",
        "launch\" OR \"1\"=\"1",
        "NOT launch",
        "launch AND",
        "NEAR(launch friday, 2)",
        "text:launch",
        "launch*",
        "*",
        "(((",
        "'; DROP TABLE piece; --",
        "\u{0}\u{2}\u{3}\u{200B}",
        "-launch ^friday {x} [y]",
    ] {
        let found = index.search(&Query::new(text));
        assert!(found.is_ok(), "{text:?}: {found:?}");
    }
    assert_eq!(ids(&find(&index, "launch* AND friday")), vec!["$1"]);
    assert_eq!(index.stats().unwrap().pieces, 1);
}

#[test]
fn a_very_long_text_is_stored_and_found_to_its_end() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    // About 6,000 words. One special word at the start, a paragraph about
    // animals after some 400 words, and one special word at the very end.
    let filler = "We talked about many small things in the weekly sync. ";
    let text = format!(
        "Aardvark opens. {}{}{}The very last word is quokka",
        filler.repeat(40),
        "Okapi zebra giraffe lion. ".repeat(20),
        filler.repeat(560),
    );
    index
        .upsert(&[msg("$long", ROOM_LAUNCH, AINA, 10, &text)])
        .unwrap();

    // Word search reads all of it.
    for word in ["aardvark", "okapi", "quokka"] {
        let found = find(&index, word);
        assert_eq!(ids(&found), vec!["$long"], "{word}");
        assert!(found.hits[0].snippet.iter().any(|p| p.hit), "{word}");
        assert!(found.hits[0].snippet_text().chars().count() < 500);
    }
    assert_eq!(find(&index, "quokka").hits[0].piece.text, text);

    // For the model the text is cut into parts: several, but not without
    // end, and each of a size the model can read.
    let waiting = index.next_unembedded(10).unwrap();
    assert_eq!(waiting.len(), 1);
    assert_eq!(waiting[0].parts.len(), 16);
    assert!(waiting[0]
        .parts
        .iter()
        .all(|p| p.split_whitespace().count() <= wren_index::PART_WORDS));

    embed_all(
        &index,
        Arc::new(FakeEmbedder::new(256).same_meaning("safari", "okapi")),
    );
    assert_eq!(index.stats().unwrap().embedded, 1);
    // One hit, although many of its parts match.
    let found = find(&index, "weekly sync");
    assert_eq!(found.hits.len(), 1);
    assert_eq!(found.hits[0].why, Why::Both);
    // Found by meaning through a part in the middle, not only the start.
    let found = find(&index, "safari");
    assert_eq!(ids(&found), vec!["$long"]);
    assert_eq!(found.hits[0].why, Why::Meaning);
}

#[test]
fn empty_text_is_kept_but_not_found() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$empty", ROOM_LAUNCH, AINA, 10, ""),
            msg("$blank", ROOM_LAUNCH, AINA, 20, "  \n\t "),
            msg("$real", ROOM_LAUNCH, AINA, 30, "hello team"),
        ])
        .unwrap();
    let stats = index.stats().unwrap();
    // Empty pieces do not wait for a model: there is nothing to read.
    assert_eq!((stats.pieces, stats.waiting), (3, 1));
    embed_all(&index, fake());
    let stats = index.stats().unwrap();
    assert_eq!((stats.embedded, stats.waiting), (1, 0));

    assert_eq!(ids(&find(&index, "hello")), vec!["$real"]);
    assert!(find(&index, "").hits.is_empty());
    // They can be filled later, and removed.
    index
        .upsert(&[msg("$empty", ROOM_LAUNCH, AINA, 10, "now with words")])
        .unwrap();
    assert_eq!(ids(&find(&index, "words")), vec!["$empty"]);
    assert_eq!(index.delete(&["$blank".to_string()]).unwrap(), 1);
}

#[test]
fn pieces_without_id_or_source_are_refused_and_nothing_is_stored() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let good = msg("$1", ROOM_LAUNCH, AINA, 10, "good one");
    let no_id = msg("", ROOM_LAUNCH, AINA, 20, "bad one");
    let no_source = msg("$3", "", AINA, 30, "bad two");

    let error = index.upsert(&[good.clone(), no_id]).unwrap_err();
    assert!(matches!(error, IndexError::Invalid(_)));
    assert!(!error.user_message().is_empty());
    assert!(matches!(
        index.upsert(&[good, no_source]),
        Err(IndexError::Invalid(_))
    ));
    // All or nothing: the good piece of the failed calls is not there.
    assert_eq!(index.stats().unwrap().pieces, 0);
}

#[test]
fn ten_thousand_pieces() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let words = [
        "launch",
        "budget",
        "meeting",
        "server",
        "design",
        "invoice",
        "holiday",
        "review",
        "deploy",
        "ticket",
        "harga",
        "mesyuarat",
        "cuti",
        "pelanggan",
        "发布",
        "备份",
        "会议",
        "预算",
        "customer",
        "release",
        "backup",
        "office",
        "lunch",
        "friday",
        "monday",
        "report",
    ];
    let mut seed = 0x9E37_79B9_7F4A_7C15u64;
    let mut next = move || {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        seed
    };
    let total = 10_000;
    let started = Instant::now();
    for batch in 0..(total / 500) {
        let pieces: Vec<Piece> = (0..500)
            .map(|i| {
                let n = batch * 500 + i;
                let len = 6 + next() % 20;
                let mut text: Vec<String> = (0..len)
                    .map(|_| words[(next() % words.len() as u64) as usize].to_string())
                    .collect();
                if n == 7_777 {
                    text.push("pangolin".into());
                }
                msg(
                    &format!("$m{n}"),
                    &format!("!room{}:wren.test", n % 40),
                    &format!("@user{}:wren.test", n % 25),
                    1_700_000_000_000 + n as i64 * 60_000,
                    &text.join(" "),
                )
            })
            .collect();
        assert_eq!(index.upsert(&pieces).unwrap(), 500);
    }
    let stored_in = started.elapsed();

    let started = Instant::now();
    let embedder = fake();
    index.set_embedder(Some(embedder)).unwrap();
    let mut steps = 0;
    let progress = index
        .embed_waiting(&never_stop(), &mut |p| {
            steps += 1;
            assert_eq!(p.embedded + p.waiting, total as u64);
        })
        .unwrap();
    let embedded_in = started.elapsed();
    assert_eq!(progress.done_now, total as u64);
    assert_eq!((progress.embedded, progress.waiting), (total as u64, 0));
    assert!(steps > 100);

    let stats = index.stats().unwrap();
    assert_eq!(stats.pieces, total as u64);
    assert_eq!(stats.messages, total as u64);
    assert_eq!(stats.sources, 40);
    assert_eq!(stats.embedded, total as u64);
    assert!(stats.file_bytes > 1_000_000);

    // One rare word among ten thousand pieces.
    let started = Instant::now();
    let found = find(&index, "pangolin");
    let rare_in = started.elapsed();
    assert_eq!(ids(&found), vec!["$m7777"]);

    // Common words, the whole index, words and meaning.
    let started = Instant::now();
    let found = find(&index, "launch budget 发布");
    let common_in = started.elapsed();
    assert_eq!(found.hits.len(), 20);
    assert!(found.used_meaning);

    // Inside one room and one week.
    let mut query = Query::new("meeting friday");
    query.source_ids = vec!["!room3:wren.test".into()];
    query.from_ms = Some(1_700_000_000_000);
    query.to_ms = Some(1_700_000_000_000 + 7 * 24 * 3_600_000);
    let started = Instant::now();
    let found = index.search(&query).unwrap();
    let filtered_in = started.elapsed();
    assert!(!found.hits.is_empty());
    assert!(found.hits.iter().all(
        |h| h.piece.source_id == "!room3:wren.test" && h.piece.time_ms <= query.to_ms.unwrap()
    ));

    println!(
        "10,000 pieces: stored in {stored_in:?}, fake numbers in {embedded_in:?}, \
         file {} KB; search: rare word {rare_in:?}, common words {common_in:?}, \
         one room {filtered_in:?}",
        stats.file_bytes / 1024
    );
    // Generous limits, for a busy machine and an unoptimized build.
    assert!(common_in.as_millis() < 5_000);
    assert!(rare_in.as_millis() < 2_000);
}

/// The same at the size we plan for. Prints the numbers that are in
/// NOTES.md. Takes a minute or two; run it with
/// `cargo test --release --test index hundred_thousand -- --ignored --nocapture`.
#[test]
#[ignore = "slow: stores 100,000 pieces to measure size and speed"]
fn one_hundred_thousand_pieces() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    // 3,000 made-up words; the first ones are used far more often, like
    // in real text. Every tenth message is Chinese characters.
    let mut seed = 0x2545_F491_4F6C_DD1Du64;
    let mut next = move || {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        seed
    };
    let vocabulary: Vec<String> = (0..3_000).map(|i| format!("w{i}x")).collect();
    let han: Vec<char> = "的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经"
        .chars()
        .collect();
    let total = 100_000;
    let started = Instant::now();
    for batch in 0..(total / 1_000) {
        let pieces: Vec<Piece> = (0..1_000)
            .map(|i| {
                let n = batch * 1_000 + i;
                let len = 20 + (next() % 41) as usize;
                let text = if n % 10 == 0 {
                    (0..len * 2)
                        .map(|_| han[(next() % han.len() as u64) as usize])
                        .collect::<String>()
                } else {
                    (0..len)
                        .map(|_| {
                            // Squaring makes small numbers common.
                            let r = (next() % 1_000_000) as f64 / 1_000_000.0;
                            vocabulary[(r * r * 3_000.0) as usize].as_str()
                        })
                        .collect::<Vec<_>>()
                        .join(" ")
                };
                msg(
                    &format!("$m{n}"),
                    &format!("!room{}:wren.test", n % 200),
                    &format!("@user{}:wren.test", n % 50),
                    1_700_000_000_000 + n as i64 * 60_000,
                    &text,
                )
            })
            .collect();
        index.upsert(&pieces).unwrap();
    }
    let stored_in = started.elapsed();
    let words_only = index.stats().unwrap().file_bytes;

    // Vectors of the real size (384 numbers), from the fake model.
    index
        .set_embedder(Some(Arc::new(FakeEmbedder::new(384))))
        .unwrap();
    let started = Instant::now();
    index.embed_waiting(&never_stop(), &mut |_| {}).unwrap();
    let embedded_in = started.elapsed();
    let stats = index.stats().unwrap();
    assert_eq!((stats.pieces, stats.embedded), (total as u64, total as u64));
    println!(
        "100,000 pieces: stored in {stored_in:?} ({:.0} a second); file with words only {:.1} MB, \
         with vectors {:.1} MB; fake numbers stored in {embedded_in:?}",
        total as f64 / stored_in.as_secs_f64(),
        words_only as f64 / 1e6,
        stats.file_bytes as f64 / 1e6,
    );

    let time = |label: &str, query: &Query| {
        let mut times = Vec::new();
        let mut hits = 0;
        for _ in 0..7 {
            let started = Instant::now();
            hits = index.search(query).unwrap().hits.len();
            times.push(started.elapsed().as_secs_f64() * 1000.0);
        }
        let first = times[0];
        times.sort_by(f64::total_cmp);
        println!(
            "  {label:<52} first {first:>6.1} ms, then middle {:>6.1} ms ({hits} hits)",
            times[3]
        );
    };
    println!("search, words and meaning together:");
    time(
        "3 words, one of them common, whole index",
        &Query::new("w3x w250x w2900x"),
    );
    time(
        "a question of 8 words, whole index",
        &Query::new("w1x w2x w5x w40x w300x w900x w1500x w2500x"),
    );
    time("one rare word, whole index", &Query::new("w2999x"));
    time("two Chinese characters, whole index", &Query::new("国人"));
    let mut one_room = Query::new("w3x w250x w2900x");
    one_room.source_ids = vec!["!room7:wren.test".into()];
    time("3 words, inside one of 200 rooms", &one_room);
    let mut one_week = Query::new("w3x w250x w2900x");
    one_week.from_ms = Some(1_700_000_000_000 + 50_000 * 60_000);
    one_week.to_ms = Some(1_700_000_000_000 + 60_000 * 60_000);
    time("3 words, inside one week", &one_week);
    let mut one_person = Query::new("w3x w250x w2900x");
    one_person.author_ids = vec!["@user7:wren.test".into()];
    time("3 words, by one of 50 people", &one_person);

    // Words only, as before the model is downloaded.
    index.set_embedder(None).unwrap();
    println!("search, words only:");
    time(
        "3 words, one of them common, whole index",
        &Query::new("w3x w250x w2900x"),
    );
    time(
        "a question of 8 words, whole index",
        &Query::new("w1x w2x w5x w40x w300x w900x w1500x w2500x"),
    );

    let started = Instant::now();
    index.delete_source("!room7:wren.test").unwrap();
    println!("leaving a room with 500 messages: {:?}", started.elapsed());
    let started = Instant::now();
    index.delete(&["$m12345".to_string()]).unwrap();
    println!("deleting one message: {:?}", started.elapsed());

    // Half of everything goes, then the file is made small again.
    index
        .set_embedder(Some(Arc::new(FakeEmbedder::new(384))))
        .unwrap();
    let before = index.stats().unwrap().file_bytes;
    let started = Instant::now();
    index.compact().unwrap();
    println!(
        "compact, nothing removed: {:?}, {:.1} MB -> {:.1} MB",
        started.elapsed(),
        before as f64 / 1e6,
        index.stats().unwrap().file_bytes as f64 / 1e6
    );
    let started = Instant::now();
    for room in (0..200).filter(|r| r % 2 == 0) {
        index
            .delete_source(&format!("!room{room}:wren.test"))
            .unwrap();
    }
    let left_in = started.elapsed();
    let before = index.stats().unwrap().file_bytes;
    let started = Instant::now();
    index.compact().unwrap();
    let stats = index.stats().unwrap();
    println!(
        "leaving 100 more rooms, one by one (50,000 messages): {left_in:?}; compact: {:?}, {:.1} MB -> {:.1} MB",
        started.elapsed(),
        before as f64 / 1e6,
        stats.file_bytes as f64 / 1e6
    );
    // 100,000 less room 7, one message, and the 100 rooms.
    assert_eq!(stats.pieces, 49_499);
    assert!(stats.file_bytes < before);
    time(
        "after compact: 3 words, whole index",
        &Query::new("w3x w250x w2900x"),
    );
}

#[test]
fn compact_gives_room_back_and_keeps_the_rest() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let filler = "one two three four five six seven eight nine ten ".repeat(8);
    let pieces: Vec<Piece> = (0..2_000)
        .map(|i| {
            msg(
                &format!("$m{i}"),
                if i % 2 == 0 {
                    "!keep:wren.test"
                } else {
                    "!leave:wren.test"
                },
                "@ana:wren.test",
                1_000 + i,
                &format!("{filler} token{i}"),
            )
        })
        .collect();
    index.upsert(&pieces).unwrap();
    embed_all(&index, fake());
    index.compact().unwrap();
    let full = index.stats().unwrap().file_bytes;

    assert_eq!(index.delete_source("!leave:wren.test").unwrap(), 1_000);
    index.compact().unwrap();
    let stats = index.stats().unwrap();
    assert!(
        stats.file_bytes < full * 3 / 4,
        "{} bytes before, {} after",
        full,
        stats.file_bytes
    );

    // What stayed is all there: words, numbers, and it can be added to.
    assert_eq!(
        (stats.pieces, stats.embedded, stats.waiting),
        (1_000, 1_000, 0)
    );
    assert_eq!(ids(&find(&index, "token1000"))[0], "$m1000");
    let gone = find(&index, "token1001");
    assert!(gone
        .hits
        .iter()
        .all(|h| h.piece.source_id == "!keep:wren.test" && h.why == Why::Meaning));
    index
        .upsert(&[msg(
            "$new",
            "!keep:wren.test",
            "@ana:wren.test",
            9_999,
            "a fresh pangolin",
        )])
        .unwrap();
    assert_eq!(ids(&find(&index, "pangolin"))[0], "$new");

    // The file is still locked after the rewrite.
    drop(index);
    let raw = std::fs::read(dir.path().join(INDEX_FILE_NAME)).unwrap();
    assert!(!raw.starts_with(b"SQLite format 3"));
    assert!(!raw.windows(8).any(|w| w == b"token100"));
    let index = open(dir.path());
    assert_eq!(ids(&find(&index, "token1000")), vec!["$m1000"]);
}

#[test]
fn a_wrong_key_opens_nothing() {
    let dir = tempfile::tempdir().unwrap();
    {
        let index = open(dir.path());
        index
            .upsert(&[msg("$1", ROOM_LAUNCH, AINA, 10, "the launch is on friday")])
            .unwrap();
        index.close().unwrap();
    }

    let error = Index::open(dir.path(), &OTHER_KEY).unwrap_err();
    assert_eq!(error, IndexError::WrongKey);
    assert!(!error.user_message().is_empty());

    // The wrong try changed nothing: the right key still works.
    let index = open(dir.path());
    assert!(!index.started_empty());
    assert_eq!(ids(&find(&index, "launch")), vec!["$1"]);
    index.close().unwrap();

    // The app can choose to start over.
    let index = Index::open_or_rebuild(dir.path(), &OTHER_KEY).unwrap();
    assert!(index.started_empty());
    assert_eq!(index.stats().unwrap().pieces, 0);
    index.close().unwrap();
    assert_eq!(
        Index::open(dir.path(), &KEY).unwrap_err(),
        IndexError::WrongKey
    );
}

#[test]
fn a_file_that_is_not_an_index_is_not_opened() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(
        dir.path().join(INDEX_FILE_NAME),
        b"this is not a database at all, just text. ".repeat(200),
    )
    .unwrap();
    assert_eq!(
        Index::open(dir.path(), &KEY).unwrap_err(),
        IndexError::WrongKey
    );
    let index = Index::open_or_rebuild(dir.path(), &KEY).unwrap();
    assert!(index.started_empty());
}

/// True when `needle` is anywhere in the bytes.
fn holds(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle)
}

#[test]
fn nothing_in_the_files_can_be_read_as_plain_text() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let pieces: Vec<Piece> = (0..300)
        .map(|i| {
            let mut piece = msg(
                &format!("$PLAINMARKID{i}"),
                "!PLAINMARKROOM:wren.test",
                "@PLAINMARKUSER:wren.test",
                i,
                &format!("PLAINMARKTEXT number {i} 发布日期 harga RM 49.90"),
            );
            piece.source_title = "PLAINMARKTITLE".into();
            piece.author_name = "PLAINMARKNAME".into();
            piece.anchor = format!("PLAINMARKANCHOR{i}");
            piece.context = "PLAINMARKCONTEXT".into();
            piece
        })
        .collect();
    index.upsert(&pieces).unwrap();
    index
        .set_mark("!PLAINMARKROOM:wren.test", "PLAINMARKTOKEN")
        .unwrap();
    embed_all(&index, fake());
    assert_eq!(find(&index, "PLAINMARKTEXT").hits.len(), 20);

    let secrets: [&[u8]; 4] = [
        b"PLAINMARK",
        "发布日期".as_bytes(),
        b"harga RM",
        b"SQLite format 3",
    ];
    let check = |when: &str| {
        let mut seen = 0;
        for suffix in ["", "-wal", "-shm"] {
            let path = dir.path().join(format!("{INDEX_FILE_NAME}{suffix}"));
            let Ok(bytes) = fs::read(&path) else {
                continue;
            };
            seen += 1;
            for secret in secrets {
                assert!(
                    !holds(&bytes, secret),
                    "{when}: {:?} is readable in {path:?}",
                    String::from_utf8_lossy(secret)
                );
            }
        }
        seen
    };
    // While open there is the main file and the side files.
    assert!(check("while open") >= 2);
    index.close().unwrap();
    // After close only the main file is left.
    assert_eq!(check("after close"), 1);
    assert!(
        fs::metadata(dir.path().join(INDEX_FILE_NAME))
            .unwrap()
            .len()
            > 50_000
    );
}

#[test]
fn everything_is_still_there_after_closing_and_opening() {
    let dir = tempfile::tempdir().unwrap();
    {
        let index = open(dir.path());
        index
            .upsert(&[
                msg("$1", ROOM_LAUNCH, AINA, 10, "annual leave is 14 days"),
                msg("$2", ROOM_LAUNCH, WEI, 20, "the budget is approved"),
            ])
            .unwrap();
        index.set_mark(ROOM_LAUNCH, "token-9").unwrap();
        embed_all(
            &index,
            Arc::new(FakeEmbedder::new(256).same_meaning("holiday", "leave")),
        );
        // No close: dropping must be enough.
    }
    let index = open(dir.path());
    assert!(!index.started_empty());
    assert_eq!(
        index.get_mark(ROOM_LAUNCH).unwrap().as_deref(),
        Some("token-9")
    );
    let stats = index.stats().unwrap();
    assert_eq!((stats.pieces, stats.embedded, stats.waiting), (2, 2, 0));
    assert_eq!(stats.model_id.as_deref(), Some("fake-256"));

    // Before the model is given again: words only.
    let found = find(&index, "holiday");
    assert!(!found.used_meaning && found.hits.is_empty());
    // The same model again: the stored numbers are used as they are.
    let reset = index
        .set_embedder(Some(Arc::new(
            FakeEmbedder::new(256).same_meaning("holiday", "leave"),
        )))
        .unwrap();
    assert!(!reset);
    assert_eq!(ids(&find(&index, "holiday")), vec!["$1"]);
}

#[test]
fn another_model_makes_the_meaning_numbers_again_and_keeps_the_words() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$1", ROOM_LAUNCH, AINA, 10, "annual leave is 14 days"),
            msg("$2", ROOM_LAUNCH, WEI, 20, "the budget is approved"),
            msg("$3", ROOM_LAUNCH, WEI, 30, ""),
        ])
        .unwrap();
    // The first model ever throws nothing away.
    assert!(!index
        .set_embedder(Some(Arc::new(FakeEmbedder::new(64))))
        .unwrap());
    index.embed_waiting(&never_stop(), &mut |_| {}).unwrap();
    assert_eq!(index.stats().unwrap().embedded, 2);

    // Another model: all numbers are thrown away, the pieces wait again.
    assert!(index
        .set_embedder(Some(Arc::new(FakeEmbedder::new(128))))
        .unwrap());
    let stats = index.stats().unwrap();
    assert_eq!((stats.pieces, stats.embedded, stats.waiting), (3, 0, 2));
    assert_eq!(stats.model_id.as_deref(), Some("fake-128"));

    // The words were never gone.
    let found = find(&index, "budget");
    assert_eq!(ids(&found), vec!["$2"]);
    assert_eq!(found.hits[0].why, Why::Words);
    assert_eq!(found.waiting, 2);

    index.embed_waiting(&never_stop(), &mut |_| {}).unwrap();
    assert_eq!(find(&index, "budget").hits[0].why, Why::Both);

    // Numbers from the old model are refused.
    let error = index.store_embeddings("fake-64", &[]).unwrap_err();
    assert!(matches!(error, IndexError::Invalid(_)));
}

#[test]
fn search_works_without_a_model_and_says_so() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$1", ROOM_LAUNCH, AINA, 10, "annual leave is 14 days"),
            msg("$2", ROOM_LAUNCH, WEI, 20, "the budget is approved"),
        ])
        .unwrap();

    let found = find(&index, "budget");
    assert_eq!(ids(&found), vec!["$2"]);
    assert!(!found.used_meaning);
    assert_eq!(found.waiting, 2);
    // No model: the background work says what is missing.
    let error = index.embed_waiting(&never_stop(), &mut |_| {}).unwrap_err();
    assert!(matches!(error, IndexError::ModelMissing(_)));

    // A model, but the numbers are not made yet: still found by words,
    // and the result says how many pieces wait.
    index.set_embedder(Some(fake())).unwrap();
    let found = find(&index, "budget");
    assert_eq!(found.hits[0].why, Why::Words);
    assert!(found.used_meaning);
    assert_eq!(found.waiting, 2);

    // The model taken away again.
    index.set_embedder(None).unwrap();
    assert!(!find(&index, "budget").used_meaning);
}

#[test]
fn marks_are_kept_for_every_source() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    assert_eq!(index.get_mark(ROOM_LAUNCH).unwrap(), None);
    index.set_mark(ROOM_LAUNCH, "t1").unwrap();
    index.set_mark(ROOM_OFFICE, "s1").unwrap();
    index.set_mark(ROOM_LAUNCH, "t2").unwrap();
    assert_eq!(index.get_mark(ROOM_LAUNCH).unwrap().as_deref(), Some("t2"));
    assert_eq!(index.get_mark(ROOM_OFFICE).unwrap().as_deref(), Some("s1"));

    index.clear().unwrap();
    assert_eq!(index.get_mark(ROOM_LAUNCH).unwrap(), None);
    assert_eq!(index.get_mark(ROOM_OFFICE).unwrap(), None);
}

#[test]
fn clear_empties_the_index_and_shrinks_the_file() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let pieces: Vec<Piece> = (0..2_000)
        .map(|i| {
            msg(
                &format!("$m{i}"),
                ROOM_LAUNCH,
                AINA,
                i,
                &format!("message number {i} about the launch and the budget"),
            )
        })
        .collect();
    index.upsert(&pieces).unwrap();
    embed_all(&index, fake());
    let before = index.stats().unwrap();
    assert_eq!(before.pieces, 2_000);

    index.clear().unwrap();
    let after = index.stats().unwrap();
    assert_eq!((after.pieces, after.sources, after.embedded), (0, 0, 0));
    assert!(find(&index, "launch").hits.is_empty());
    // The model setting stays.
    assert_eq!(after.model_id.as_deref(), Some("fake-256"));

    // The index can be used again right away.
    index.trim_memory().unwrap();
    index.upsert(&pieces[..10]).unwrap();
    assert_eq!(find(&index, "launch").hits.len(), 10);
    index.close().unwrap();
    let size = fs::metadata(dir.path().join(INDEX_FILE_NAME))
        .unwrap()
        .len();
    assert!(
        size < before.file_bytes / 4,
        "{size} of {}",
        before.file_bytes
    );
}

#[test]
fn delete_files_removes_the_index_from_disk() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[msg("$1", ROOM_LAUNCH, AINA, 10, "hello")])
        .unwrap();
    drop(index);
    assert!(dir.path().join(INDEX_FILE_NAME).exists());
    Index::delete_files(dir.path()).unwrap();
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    // Twice is fine.
    Index::delete_files(dir.path()).unwrap();
    assert!(open(dir.path()).started_empty());
}

#[test]
fn numbers_for_an_old_text_are_dropped() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    index
        .upsert(&[
            msg("$1", ROOM_LAUNCH, AINA, 10, "the launch is on friday"),
            msg("$2", ROOM_LAUNCH, AINA, 20, "this one gets deleted"),
            msg("$3", ROOM_LAUNCH, AINA, 30, "this one stays as it is"),
        ])
        .unwrap();
    index.use_model("by-hand", 4).unwrap();

    // Newest first.
    let waiting = index.next_unembedded(10).unwrap();
    assert_eq!(waiting.len(), 3);
    assert_eq!(waiting[0].parts, vec!["this one stays as it is"]);

    // While "the model works", one piece is edited and one is deleted.
    index
        .upsert(&[msg(
            "$1",
            ROOM_LAUNCH,
            AINA,
            10,
            "the launch moved to monday",
        )])
        .unwrap();
    index.delete(&["$2".to_string()]).unwrap();

    let done: Vec<Embedded> = waiting
        .iter()
        .map(|w| Embedded {
            key: w.key,
            stamp: w.stamp,
            vectors: vec![vec![0.5, 0.5, 0.5, 0.5]],
        })
        .collect();
    assert_eq!(index.store_embeddings("by-hand", &done).unwrap(), 1);

    let stats = index.stats().unwrap();
    assert_eq!((stats.pieces, stats.embedded, stats.waiting), (2, 1, 1));
    let again = index.next_unembedded(10).unwrap();
    assert_eq!(again.len(), 1);
    assert_eq!(again[0].parts, vec!["the launch moved to monday"]);

    // A vector of the wrong size is refused, and nothing of the call is
    // stored.
    let bad = Embedded {
        key: again[0].key,
        stamp: again[0].stamp,
        vectors: vec![vec![1.0, 2.0]],
    };
    assert!(matches!(
        index.store_embeddings("by-hand", &[bad]),
        Err(IndexError::Invalid(_))
    ));
    assert_eq!(index.stats().unwrap().waiting, 1);
}

#[test]
fn the_context_goes_in_front_of_what_the_model_reads() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let mut reply = msg("$1", ROOM_LAUNCH, AINA, 10, "ok, friday then");
    reply.context = "when can we ship 2.0?".into();
    index.upsert(&[reply]).unwrap();
    let waiting = index.next_unembedded(1).unwrap();
    assert_eq!(
        waiting[0].parts,
        vec!["when can we ship 2.0?\nok, friday then"]
    );

    // So a short answer can be found by its question.
    embed_all(&index, fake());
    let found = find(&index, "ship");
    assert_eq!(found.hits[0].why, Why::Meaning);
}

#[test]
fn the_background_work_can_be_paused_and_goes_on_later() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let pieces: Vec<Piece> = (0..300)
        .map(|i| {
            msg(
                &format!("$m{i}"),
                ROOM_LAUNCH,
                AINA,
                i,
                &format!("message {i}"),
            )
        })
        .collect();
    index.upsert(&pieces).unwrap();
    index.set_embedder(Some(fake())).unwrap();

    // Stopped before it starts: nothing is done.
    let stop = AtomicBool::new(true);
    let progress = index.embed_waiting(&stop, &mut |_| {}).unwrap();
    assert_eq!((progress.done_now, progress.waiting), (0, 300));

    // Stopped after the first step.
    let stop = AtomicBool::new(false);
    let mut seen = Vec::new();
    let progress = index
        .embed_waiting(&stop, &mut |p| {
            seen.push(p);
            stop.store(true, Ordering::Relaxed);
        })
        .unwrap();
    assert_eq!(seen.len(), 1);
    assert!(progress.done_now > 0 && progress.done_now < 300);
    assert_eq!(progress.embedded, progress.done_now);
    assert_eq!(progress.waiting, 300 - progress.done_now);
    // The newest pieces are done first.
    let mut query = Query::new("message 299");
    query.limit = 1;
    assert_eq!(index.search(&query).unwrap().hits[0].why, Why::Both);

    // Going on finishes the rest, and only the rest.
    let rest = index.embed_waiting(&never_stop(), &mut |_| {}).unwrap();
    assert_eq!(rest.done_now, 300 - progress.done_now);
    assert_eq!((rest.embedded, rest.waiting), (300, 0));
}

#[test]
fn names_follow_the_newest_piece() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let mut first = msg("$1", ROOM_LAUNCH, AINA, 10, "first message");
    first.source_title = "#launch".into();
    first.author_name = "Aina".into();
    let mut second = msg("$2", ROOM_LAUNCH, AINA, 20, "second message");
    second.source_title = "#launch-2026".into();
    second.author_name = "Aina R.".into();
    index.upsert(&[first]).unwrap();
    index.upsert(&[second]).unwrap();

    // The room was renamed: old pieces show the new name too.
    let found = find(&index, "first");
    assert_eq!(found.hits[0].piece.source_title, "#launch-2026");
    assert_eq!(found.hits[0].piece.author_name, "Aina R.");

    // Empty names keep what we have.
    let mut third = msg("$3", ROOM_LAUNCH, AINA, 30, "third message");
    third.source_title = String::new();
    third.author_name = String::new();
    index.upsert(&[third]).unwrap();
    let found = find(&index, "third");
    assert_eq!(found.hits[0].piece.source_title, "#launch-2026");
    assert_eq!(found.hits[0].piece.author_name, "Aina R.");
}

#[test]
fn context_blocks_for_an_ai_question() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let base = 1_772_590_500_000; // 2026-03-04 02:15 UTC
    let minute = 60_000;
    let mut room = vec![
        msg("$a", ROOM_LAUNCH, WEI, base, "Morning all"),
        msg(
            "$b",
            ROOM_LAUNCH,
            WEI,
            base + minute,
            "Are we still on track?",
        ),
        msg(
            "$c",
            ROOM_LAUNCH,
            AINA,
            base + 2 * minute,
            "Yes. We launch version 2.0 on Friday.",
        ),
        msg(
            "$d",
            ROOM_LAUNCH,
            WEI,
            base + 3 * minute,
            "Great, I will tell support.",
        ),
        msg("$e", ROOM_LAUNCH, AINA, base + 4 * minute, "Thanks!"),
        msg("$f", ROOM_LAUNCH, WEI, base + 5 * minute, "Lunch?"),
    ];
    for piece in &mut room {
        piece.source_title = "#launch".into();
    }
    index.upsert(&room).unwrap();
    let info = DocInfo {
        doc_id: "doc1".into(),
        title: "Release plan".into(),
        time_ms: base,
        ..DocInfo::default()
    };
    let blocks = vec![
        DocBlock {
            anchor: "h".into(),
            heading: 1,
            text: "Dates".into(),
        },
        DocBlock {
            anchor: "p".into(),
            heading: 0,
            text: "Version 2.0 goes out on Friday. The launch email follows on Monday.".into(),
        },
    ];
    index
        .replace_source("doc1", &doc_pieces(&info, &blocks))
        .unwrap();

    let options = ContextOptions {
        utc_offset_minutes: 480,
        ..ContextOptions::default()
    };
    let got = index
        .context_for(&Query::new("launch version 2.0 friday"), options)
        .unwrap();
    assert_eq!(got.len(), 2);
    assert_eq!(got[0].number, 1);
    assert_eq!(got[1].number, 2);

    let chat = got.iter().find(|b| b.kind == "chat").unwrap();
    assert_eq!(chat.piece_id, "$c");
    assert_eq!(chat.source_id, ROOM_LAUNCH);
    assert_eq!(chat.anchor, "$c");
    assert_eq!(chat.title, "#launch · 2026-03-04");
    // The found line with two before and two after, each with name and
    // time on the user's clock.
    assert_eq!(
        chat.text,
        "wei (2026-03-04 10:15): Morning all\n\
         wei (2026-03-04 10:16): Are we still on track?\n\
         aina (2026-03-04 10:17): Yes. We launch version 2.0 on Friday.\n\
         wei (2026-03-04 10:18): Great, I will tell support.\n\
         aina (2026-03-04 10:19): Thanks!"
    );

    let doc = got.iter().find(|b| b.kind == "doc").unwrap();
    assert_eq!(doc.title, "Release plan › Dates");
    assert_eq!(doc.anchor, "p");
    assert!(doc.text.starts_with("Version 2.0 goes out on Friday."));

    // A small budget gives fewer and shorter blocks, never more text.
    let tight = ContextOptions {
        max_chars: 80,
        max_block_chars: 60,
        neighbours: 2,
        utc_offset_minutes: 0,
    };
    let got = index
        .context_for(&Query::new("launch version 2.0 friday"), tight)
        .unwrap();
    assert!(!got.is_empty());
    let total: usize = got.iter().map(|b| b.text.chars().count()).sum();
    assert!(total <= 80, "{total}");
    assert!(got.iter().all(|b| b.text.chars().count() <= 60));

    // No neighbours asked: only the found line.
    let alone = ContextOptions {
        neighbours: 0,
        ..ContextOptions::default()
    };
    let got = index
        .context_for(&Query::new("still on track"), alone)
        .unwrap();
    assert_eq!(
        got[0].text,
        "wei (2026-03-04 02:16): Are we still on track?"
    );
}

#[test]
fn who_and_when_pick_what_is_found_and_the_lines_around_it_stay() {
    let dir = tempfile::tempdir().unwrap();
    let index = open(dir.path());
    let base = 1_772_590_500_000; // 2026-03-04 02:15 UTC
    let minute = 60_000;
    index
        .upsert(&[
            msg("$a", ROOM_LAUNCH, WEI, base, "Morning all"),
            msg(
                "$b",
                ROOM_LAUNCH,
                WEI,
                base + minute,
                "Are we still on track?",
            ),
            msg(
                "$c",
                ROOM_LAUNCH,
                AINA,
                base + 2 * minute,
                "Yes. We launch version 2.0 on Friday.",
            ),
            msg(
                "$d",
                ROOM_LAUNCH,
                WEI,
                base + 3 * minute,
                "Great, I will tell support.",
            ),
            msg("$e", ROOM_LAUNCH, AINA, base + 4 * minute, "Thanks!"),
        ])
        .unwrap();
    let ask = |query: Query| {
        index
            .context_for(&query, ContextOptions::default())
            .unwrap()
    };
    let question = "launch version friday";
    let whole_talk = "wei (2026-03-04 02:15): Morning all\n\
         wei (2026-03-04 02:16): Are we still on track?\n\
         aina (2026-03-04 02:17): Yes. We launch version 2.0 on Friday.\n\
         wei (2026-03-04 02:18): Great, I will tell support.\n\
         aina (2026-03-04 02:19): Thanks!";

    // Only Aina: her message is found, and it still comes with the
    // question it answers and what was said after it.
    let aina = ask(Query {
        author_ids: vec![AINA.into()],
        ..Query::new(question)
    });
    assert_eq!(aina.len(), 1, "{aina:?}");
    assert_eq!(aina[0].piece_id, "$c");
    assert_eq!(aina[0].text, whole_talk);

    // Only from the found message on, or only up to it: the same.
    for query in [
        Query {
            from_ms: Some(base + 2 * minute),
            ..Query::new(question)
        },
        Query {
            to_ms: Some(base + 2 * minute),
            ..Query::new(question)
        },
    ] {
        let got = ask(query);
        assert_eq!(got.len(), 1, "{got:?}");
        assert_eq!(got[0].text, whole_talk);
    }

    // The boxes pick what is found. Wei did not write it, and it is not
    // from before that morning: then there is nothing to read.
    assert!(ask(Query {
        author_ids: vec![WEI.into()],
        ..Query::new(question)
    })
    .is_empty());
    assert!(ask(Query {
        to_ms: Some(base + minute),
        ..Query::new(question)
    })
    .is_empty());
}

#[test]
fn many_threads_at_once() {
    let dir = tempfile::tempdir().unwrap();
    let index = Arc::new(open(dir.path()));
    index.set_embedder(Some(fake())).unwrap();
    let writers = 4;
    let per_writer = 400;
    let done = Arc::new(AtomicBool::new(false));

    let mut threads = Vec::new();
    for w in 0..writers {
        let index = index.clone();
        threads.push(thread::spawn(move || {
            for batch in 0..(per_writer / 20) {
                let pieces: Vec<Piece> = (0..20)
                    .map(|i| {
                        let n = batch * 20 + i;
                        msg(
                            &format!("$w{w}n{n}"),
                            &format!("!room{w}:wren.test"),
                            AINA,
                            (w * 10_000 + n) as i64,
                            &format!("writer{w} says item {n} about the launch"),
                        )
                    })
                    .collect();
                index.upsert(&pieces).unwrap();
                // Every writer also edits and deletes some of its own.
                index
                    .upsert(&[msg(
                        &format!("$w{w}n{}", batch * 20),
                        &format!("!room{w}:wren.test"),
                        AINA,
                        (w * 10_000 + batch * 20) as i64,
                        &format!("writer{w} edited item {}", batch * 20),
                    )])
                    .unwrap();
                index
                    .delete(&[format!("$w{w}n{}", batch * 20 + 1)])
                    .unwrap();
                index
                    .set_mark(&format!("!room{w}:wren.test"), &batch.to_string())
                    .unwrap();
            }
        }));
    }
    // Two threads search the whole time.
    let mut searchers = Vec::new();
    for s in 0..2 {
        let index = index.clone();
        let done = done.clone();
        searchers.push(thread::spawn(move || {
            let mut searches = 0;
            while !done.load(Ordering::Relaxed) {
                let found = index
                    .search(&Query::new(if s == 0 { "launch item" } else { "edited" }))
                    .unwrap();
                for hit in &found.hits {
                    assert!(!hit.piece.text.is_empty());
                }
                index.stats().unwrap();
                searches += 1;
            }
            searches
        }));
    }
    // One thread makes meaning numbers the whole time.
    let embedder = {
        let index = index.clone();
        let done = done.clone();
        thread::spawn(move || {
            let mut made = 0;
            while !done.load(Ordering::Relaxed) {
                made += index
                    .embed_waiting(&AtomicBool::new(false), &mut |_| {})
                    .unwrap()
                    .done_now;
            }
            made
        })
    };

    for t in threads {
        t.join().unwrap();
    }
    done.store(true, Ordering::Relaxed);
    for s in searchers {
        assert!(s.join().unwrap() > 0);
    }
    embedder.join().unwrap();
    index.embed_waiting(&never_stop(), &mut |_| {}).unwrap();

    // Every writer stored 400, deleted 20.
    let expected = (writers * (per_writer - per_writer / 20)) as u64;
    let stats = index.stats().unwrap();
    assert_eq!(stats.pieces, expected);
    assert_eq!((stats.embedded, stats.waiting), (expected, 0));
    assert_eq!(stats.sources, writers as u64);
    for w in 0..writers {
        let mut query = Query::new("edited");
        query.source_ids = vec![format!("!room{w}:wren.test")];
        query.limit = 200;
        assert_eq!(index.search(&query).unwrap().hits.len(), per_writer / 20);
        assert_eq!(
            index
                .get_mark(&format!("!room{w}:wren.test"))
                .unwrap()
                .as_deref(),
            Some("19")
        );
    }
    // A deleted piece did not come back through the background work.
    assert!(find(&index, "\"item 1\"")
        .hits
        .iter()
        .all(|h| h.piece.id != "$w0n1"));
}
