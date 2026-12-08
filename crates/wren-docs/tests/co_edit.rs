//! Several peers editing one doc. Every `Peer::edit` checks that the CRDT
//! holds exactly the app's JSON, and every `Peer::take` checks that the
//! steps from `import` bring the app's model to exactly `document()`.

mod common;

use common::*;
use serde_json::{json, Value};
use wren_docs::{BlockChange, CoDoc, TextOp};

fn attrs(v: Value) -> Attrs {
    v.as_object().unwrap().clone()
}

fn run(text: &str, a: Value) -> Run {
    Run {
        text: text.into(),
        attrs: attrs(a),
    }
}

fn chars_of(b: &Block) -> Vec<(char, Attrs)> {
    let mut out = vec![];
    for r in b.text.iter().flatten() {
        out.extend(r.text.chars().map(|c| (c, r.attrs.clone())));
    }
    out
}

fn set_chars(b: &mut Block, cs: Vec<(char, Attrs)>) {
    b.text = Some(norm(
        cs.into_iter()
            .map(|(c, a)| Run {
                text: c.to_string(),
                attrs: a,
            })
            .collect(),
    ));
}

/// Types `s` at char `pos`.
fn type_at(b: &mut Block, pos: usize, s: &str, a: Attrs) {
    let mut cs = chars_of(b);
    let new: Vec<(char, Attrs)> = s.chars().map(|c| (c, a.clone())).collect();
    cs.splice(pos..pos, new);
    set_chars(b, cs);
}

fn delete_at(b: &mut Block, from: usize, to: usize) {
    let mut cs = chars_of(b);
    cs.drain(from..to);
    set_chars(b, cs);
}

fn style(b: &mut Block, from: usize, to: usize, key: &str, value: Option<Value>) {
    let mut cs = chars_of(b);
    for (_, a) in &mut cs[from..to] {
        match &value {
            Some(v) => {
                a.insert(key.into(), v.clone());
            }
            None => {
                a.remove(key);
            }
        }
    }
    set_chars(b, cs);
}

fn none() -> Attrs {
    Attrs::new()
}

/// Two peers that both have `blocks`.
fn pair(blocks: Vec<Block>) -> (Peer, Peer) {
    let mut a = Peer::new(1);
    let u = a.edit(|m| *m = Model::new(blocks)).unwrap();
    let mut b = Peer::new(2);
    b.take(&u);
    (a, b)
}

fn rich_blocks() -> Vec<Block> {
    let mut intro = Block::new(
        "intro",
        "paragraph",
        Some(vec![
            run("café ", json!({"bold": true})),
            run(
                "👋🏽",
                json!({"italic": true, "href": "https://wren.example/a"}),
            ),
            run(" 漢字 ", json!({})),
            run(
                "مرحبا",
                json!({"font_color": "0xFFFF0000", "font_size": 14.0, "sparkle": {"level": 3, "tags": ["a", null]}}),
            ),
        ]),
    );
    intro.data.insert("note".into(), json!(true));
    let mut h = Block::new("h1", "heading", Some(vec![run("Plans", json!({}))]));
    h.data.insert("level".into(), json!(2));
    let mut todo = Block::new(
        "t1",
        "todo_list",
        Some(vec![run("Ship it", json!({"comment": "c-1"}))]),
    );
    todo.data.insert("checked".into(), json!(true));
    todo.data.insert("assignee".into(), json!("mei"));
    let mut table = Block::new("plans", "table", None);
    table.data.insert("colsLen".into(), json!(2));
    table.data.insert("rowsLen".into(), json!(1));
    for c in 0..2 {
        let mut cell = Block::new(&format!("cell{c}"), "table/cell", None);
        cell.data.insert("colPosition".into(), json!(c));
        cell.data.insert("rowPosition".into(), json!(0));
        cell.children
            .push(Block::para(&format!("cellp{c}"), &format!("cell {c}")));
        table.children.push(cell);
    }
    let divider = Block::new("div", "divider", None);
    let mut widget = Block::new("w1", "wren_widget", None);
    widget.data.insert(
        "config".into(),
        json!({"a": [1, 2.5, null, "x"], "b": {"c": true}}),
    );
    widget.extra.insert("flavour".into(), json!("mint"));
    let mut list = Block::new("l1", "bulleted_list", Some(vec![run("Top", json!({}))]));
    list.children.push(Block::new(
        "l2",
        "bulleted_list",
        Some(vec![run("Inner", json!({"code": true}))]),
    ));
    let empty = Block::new("e1", "paragraph", Some(vec![]));
    vec![intro, h, todo, table, divider, widget, list, empty]
}

#[test]
fn round_trip_keeps_everything() {
    let mut a = Peer::new(1);
    a.edit(|m| *m = Model::new(rich_blocks())).unwrap();
    // A new device from the snapshot sees the very same JSON.
    let b = Peer::from(2, &[a.co.snapshot().unwrap()]);
    assert_eq!(b.co.document(), a.co.document());
    assert_same(&b.co.document(), &a.model.json());
    // Unknown types, data, block keys and text styles are all still there.
    let w = b.model.find("w1").unwrap();
    assert_eq!(w.ty, "wren_widget");
    assert_eq!(
        w.data["config"],
        json!({"a": [1, 2.5, null, "x"], "b": {"c": true}})
    );
    assert_eq!(w.extra["flavour"], json!("mint"));
    let intro = b.model.find("intro").unwrap();
    assert_eq!(intro.plain(), "café 👋🏽 漢字 مرحبا");
    assert_eq!(
        intro.text.as_ref().unwrap()[3].attrs["sparkle"],
        json!({"level": 3, "tags": ["a", null]})
    );
    assert_eq!(
        intro.text.as_ref().unwrap()[3].attrs["font_size"],
        json!(14.0)
    );
}

#[test]
fn unchanged_doc_gives_none() {
    let mut a = Peer::new(1);
    a.edit(|m| *m = Model::new(rich_blocks())).unwrap();
    assert_eq!(a.co.set_document(&a.model.json()).unwrap(), None);
    assert_eq!(a.co.set_document(&a.co.document()).unwrap(), None);
    // The same doc written another way: split text pieces, "children": [],
    // null styles, no "data" on a plain divider.
    let other = r#"{"document":{"type":"page","id":"page1","children":[
        {"id":"intro","type":"paragraph","children":[],"data":{"note":true,"delta":[
            {"insert":"caf","attributes":{"bold":true}},{"insert":"é ","attributes":{"bold":true,"href":null}},
            {"insert":"👋🏽","attributes":{"href":"https://wren.example/a","italic":true}},{"insert":""},{"insert":" 漢字 "},
            {"insert":"مرحبا","attributes":{"sparkle":{"tags":["a",null],"level":3},"font_size":14.0,"font_color":"0xFFFF0000"}}]}},
        {"type":"heading","id":"h1","data":{"level":2,"delta":[{"insert":"Plans"}]}},
        {"type":"todo_list","id":"t1","data":{"delta":[{"insert":"Ship it","attributes":{"comment":"c-1"}}],"checked":true,"assignee":"mei"}},
        {"type":"table","id":"plans","data":{"colsLen":2,"rowsLen":1},"children":[
            {"type":"table/cell","id":"cell0","data":{"colPosition":0,"rowPosition":0},"children":[{"type":"paragraph","id":"cellp0","data":{"delta":[{"insert":"cell 0"}]}}]},
            {"type":"table/cell","id":"cell1","data":{"colPosition":1,"rowPosition":0},"children":[{"type":"paragraph","id":"cellp1","data":{"delta":[{"insert":"cell 1"}]}}]}]},
        {"type":"divider","id":"div","children":[]},
        {"type":"wren_widget","id":"w1","flavour":"mint","data":{"config":{"b":{"c":true},"a":[1,2.5,null,"x"]}}},
        {"type":"bulleted_list","id":"l1","data":{"delta":[{"insert":"Top"}]},"children":[
            {"type":"bulleted_list","id":"l2","data":{"delta":[{"insert":"Inner","attributes":{"code":true}}]}}]},
        {"type":"paragraph","id":"e1","data":{"delta":[]}}]}}"#;
    assert_eq!(a.co.set_document(other).unwrap(), None);
    assert_eq!(a.co.style_fallbacks(), 0);
}

#[test]
fn two_people_type_in_one_paragraph() {
    let (mut a, mut b) = pair(vec![Block::para("p1", "Hello world")]);
    let ua = a
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 5, " big", none()))
        .unwrap();
    let ub = b
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 11, "!", none()))
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    assert_eq!(a.text("p1"), "Hello big world!");
    assert_eq!(a.co.document(), b.co.document());

    // Both type at the very same spot: both words stay.
    let ua = a
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 0, "A-", none()))
        .unwrap();
    let ub = b
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 0, "B-", none()))
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    let t = a.text("p1");
    assert!(
        t == "A-B-Hello big world!" || t == "B-A-Hello big world!",
        "{t}"
    );
    assert_eq!(a.co.document(), b.co.document());
}

#[test]
fn three_people_type_and_delete_in_one_paragraph() {
    let mut a = Peer::new(1);
    let u0 = a
        .edit(|m| *m = Model::new(vec![Block::para("p1", "one two three four")]))
        .unwrap();
    let mut b = Peer::new(2);
    let mut c = Peer::new(3);
    b.take(&u0);
    c.take(&u0);
    let ua = a
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 3, " 👋🏽", none()))
        .unwrap(); // after "one"
    let ub = b
        .edit(|m| delete_at(m.find_mut("p1").unwrap(), 4, 8))
        .unwrap(); // "two "
    let uc = c
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 18, " مرحبا", none()))
        .unwrap(); // at the end
                   // Everyone gets the others' bytes in a different order.
    a.take(&uc);
    a.take(&ub);
    b.take(&ua);
    b.take(&uc);
    c.take(&ub);
    c.take(&ua);
    assert_eq!(a.text("p1"), "one 👋🏽 three four مرحبا");
    assert_eq!(a.co.document(), b.co.document());
    assert_eq!(b.co.document(), c.co.document());
}

#[test]
fn delete_beats_edit_in_the_same_block() {
    let (mut a, mut b) = pair(vec![
        Block::para("p1", "keep"),
        Block::para("p2", "old words"),
        Block::para("p3", "end"),
    ]);
    let ua = a
        .edit(|m| {
            m.remove("p2");
        })
        .unwrap();
    let ub = b
        .edit(|m| type_at(m.find_mut("p2").unwrap(), 3, " new", none()))
        .unwrap();
    a.take(&ub);
    let changes = b.take(&ua);
    assert_eq!(changes, vec![BlockChange::Removed { id: "p2".into() }]);
    assert!(a.model.find("p2").is_none());
    assert_eq!(a.co.document(), b.co.document());
    // The doc keeps working after that.
    let ub = b
        .edit(|m| type_at(m.find_mut("p3").unwrap(), 0, "the ", none()))
        .unwrap();
    a.take(&ub);
    assert_eq!(a.text("p3"), "the end");
}

#[test]
fn blocks_made_at_the_same_spot_both_stay() {
    let (mut a, mut b) = pair(vec![Block::para("p1", "first"), Block::para("p2", "last")]);
    let ua = a
        .edit(|m| m.put(None, Some("p1"), Block::para("a1", "from a")))
        .unwrap();
    let ub = b
        .edit(|m| m.put(None, Some("p1"), Block::para("b1", "from b")))
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    assert_eq!(a.co.document(), b.co.document());
    let order: Vec<&str> = a
        .model
        .page
        .children
        .iter()
        .map(|b| b.id.as_str())
        .collect();
    assert!(
        order == ["p1", "a1", "b1", "p2"] || order == ["p1", "b1", "a1", "p2"],
        "{order:?}"
    );
}

#[test]
fn styles_that_overlap_both_stay() {
    let (mut a, mut b) = pair(vec![Block::para("p1", "Hello world")]);
    let ua = a
        .edit(|m| style(m.find_mut("p1").unwrap(), 0, 7, "bold", Some(json!(true))))
        .unwrap();
    let ub = b
        .edit(|m| {
            style(
                m.find_mut("p1").unwrap(),
                4,
                11,
                "italic",
                Some(json!(true)),
            )
        })
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    assert_eq!(a.co.document(), b.co.document());
    assert_eq!(
        a.model.find("p1").unwrap().text.clone().unwrap(),
        vec![
            run("Hell", json!({"bold": true})),
            run("o w", json!({"bold": true, "italic": true})),
            run("orld", json!({"italic": true})),
        ]
    );

    // One takes bold away while the other adds a link over part of it.
    let ua = a
        .edit(|m| style(m.find_mut("p1").unwrap(), 0, 5, "bold", None))
        .unwrap();
    let ub = b
        .edit(|m| {
            style(
                m.find_mut("p1").unwrap(),
                3,
                8,
                "href",
                Some(json!("https://w.example")),
            )
        })
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    assert_eq!(a.co.document(), b.co.document());
    let runs = a.model.find("p1").unwrap().text.clone().unwrap();
    assert_eq!(
        runs,
        vec![
            run("Hel", json!({})),
            run("l", json!({"href": "https://w.example"})),
            run("o", json!({"href": "https://w.example", "italic": true})),
            run(
                " w",
                json!({"bold": true, "href": "https://w.example", "italic": true})
            ),
            run("o", json!({"href": "https://w.example", "italic": true})),
            run("rld", json!({"italic": true})),
        ]
    );
}

#[test]
fn typing_at_the_edge_of_a_style() {
    // Bold grows when you type after it; a link does not.
    let (mut a, mut b) = pair(vec![Block::new(
        "p1",
        "paragraph",
        Some(vec![
            run("bold", json!({"bold": true})),
            run(" ", json!({})),
            run("link", json!({"href": "https://w.example"})),
        ]),
    )]);
    let ua = a
        .edit(|m| {
            type_at(
                m.find_mut("p1").unwrap(),
                4,
                "er",
                attrs(json!({"bold": true})),
            )
        })
        .unwrap();
    let ub = b
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 9, "s", none()))
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    assert_eq!(a.co.document(), b.co.document());
    assert_eq!(
        a.model.find("p1").unwrap().text.clone().unwrap(),
        vec![
            run("bolder", json!({"bold": true})),
            run(" ", json!({})),
            run("link", json!({"href": "https://w.example"})),
            run("s", json!({}))
        ]
    );
}

#[test]
fn move_and_edit_at_the_same_time() {
    let (mut a, mut b) = pair(vec![
        Block::para("p1", "one"),
        Block::para("p2", "two"),
        Block::para("p3", "three"),
    ]);
    // A indents p2 under p1 and moves p3 to the top. B edits both.
    let ua = a
        .edit(|m| {
            let p2 = m.remove("p2").unwrap();
            m.put(Some("p1"), None, p2);
            let p3 = m.remove("p3").unwrap();
            m.put(None, None, p3);
        })
        .unwrap();
    let ub = b
        .edit(|m| {
            type_at(m.find_mut("p2").unwrap(), 3, "!", none());
            type_at(m.find_mut("p3").unwrap(), 0, "-> ", none());
        })
        .unwrap();
    a.take(&ub);
    let changes = b.take(&ua);
    assert!(changes
        .iter()
        .any(|c| matches!(c, BlockChange::Moved { id, parent: Some(p), after: None } if id == "p2" && p == "p1")));
    assert_eq!(a.co.document(), b.co.document());
    let top: Vec<&str> = a
        .model
        .page
        .children
        .iter()
        .map(|b| b.id.as_str())
        .collect();
    assert_eq!(top, ["p3", "p1"]);
    assert_eq!(a.model.find("p1").unwrap().children[0].plain(), "two!");
    assert_eq!(a.text("p3"), "-> three");
}

#[test]
fn moves_both_ways_at_once_do_not_loop() {
    // A puts p2 under p1 while B puts p1 under p2. The tree must not loop.
    let (mut a, mut b) = pair(vec![Block::para("p1", "one"), Block::para("p2", "two")]);
    let ua = a
        .edit(|m| {
            let p2 = m.remove("p2").unwrap();
            m.put(Some("p1"), None, p2);
        })
        .unwrap();
    let ub = b
        .edit(|m| {
            let p1 = m.remove("p1").unwrap();
            m.put(Some("p2"), None, p1);
        })
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    assert_eq!(a.co.document(), b.co.document());
    assert_eq!(a.model.all().len(), 2);
}

#[test]
fn late_and_twice_delivered_updates() {
    let mut a = Peer::new(1);
    let mut ups = vec![a
        .edit(|m| *m = Model::new(vec![Block::para("p1", "")]))
        .unwrap()];
    for (i, w) in ["a", "b", "c", "d", "e"].iter().enumerate() {
        ups.push(
            a.edit(|m| type_at(m.find_mut("p1").unwrap(), i, w, none()))
                .unwrap(),
        );
    }
    let mut b = Peer::new(2);
    // The last one first: it waits for the ones before it.
    assert!(b.take(&ups[5]).is_empty());
    for i in [3, 1, 5, 0, 4, 2, 2, 0] {
        b.take(&ups[i]);
    }
    assert_eq!(b.text("p1"), "abcde");
    assert_eq!(a.co.document(), b.co.document());
    // Our own bytes coming back change nothing.
    assert!(a.take(&ups[3]).is_empty());
}

#[test]
fn start_from_a_mix_of_snapshot_and_updates() {
    let mut a = Peer::new(1);
    let u1 = a
        .edit(|m| *m = Model::new(vec![Block::para("p1", "one")]))
        .unwrap();
    let u2 = a
        .edit(|m| m.put(None, Some("p1"), Block::para("p2", "two")))
        .unwrap();
    let snap = a.co.snapshot().unwrap();
    let u3 = a
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 3, "!", none()))
        .unwrap();
    let u4 = a
        .edit(|m| style(m.find_mut("p2").unwrap(), 0, 3, "bold", Some(json!(true))))
        .unwrap();

    let b = Peer::from(
        2,
        &[
            u4.clone(),
            snap.clone(),
            u3.clone(),
            u1.clone(),
            snap.clone(),
        ],
    );
    assert_eq!(b.co.document(), a.co.document());
    let c = Peer::from(3, &[u4.clone(), u2.clone(), u3.clone(), u1.clone()]);
    assert_eq!(c.co.document(), a.co.document());
    // A broken part is skipped.
    let d = Peer::from(
        4,
        &[b"not loro".to_vec(), snap.clone(), u3.clone(), u4.clone()],
    );
    assert_eq!(d.co.document(), a.co.document());
    assert!(CoDoc::from_updates(5, &[b"junk".to_vec()]).is_err());
    // A snapshot can also come in through import.
    let mut e = Peer::new(6);
    e.take(&a.co.snapshot().unwrap());
    assert_eq!(e.co.document(), a.co.document());
}

#[test]
fn waiting_updates_live_on_in_the_snapshot() {
    let mut a = Peer::new(1);
    let u1 = a
        .edit(|m| *m = Model::new(vec![Block::para("p1", "one")]))
        .unwrap();
    let u2 = a
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 3, " two", none()))
        .unwrap();
    let u3 = a
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 7, " three", none()))
        .unwrap();
    let mut b = Peer::new(2);
    b.take(&u1);
    // u3 comes before u2 (say u2 could not be decrypted yet). It waits.
    assert!(b.take(&u3).is_empty());
    // The app saves a snapshot and restarts.
    let saved = b.co.snapshot().unwrap();
    let mut b = Peer::from(3, &[saved]);
    assert_eq!(b.text("p1"), "one");
    // u2 shows up: u3, kept in the snapshot, comes in with it.
    b.take(&u2);
    assert_eq!(b.text("p1"), "one two three");
    assert_eq!(a.co.document(), b.co.document());
    // Without anything waiting, a snapshot is plain Loro bytes.
    assert!(b.co.snapshot().unwrap().starts_with(b"loro"));
}

#[test]
fn updates_since_a_version() {
    let (mut a, mut b) = pair(vec![Block::para("p1", "one")]);
    let v = b.co.version();
    a.edit(|m| type_at(m.find_mut("p1").unwrap(), 3, " two", none()))
        .unwrap();
    a.edit(|m| m.put(None, Some("p1"), Block::para("p2", "three")))
        .unwrap();
    let catch_up = a.co.updates_since(&v).unwrap();
    b.take(&catch_up);
    assert_eq!(a.co.document(), b.co.document());
    assert!(a.co.updates_since(b"bad").is_err());
}

#[test]
fn old_doc_without_ids_gets_ids() {
    let old = r#"{"document":{"type":"page","children":[
        {"type":"heading","data":{"level":1,"delta":[{"insert":"Title"}]}},
        {"type":"bulleted_list","data":{"delta":[{"insert":"one"}]},"children":[
            {"type":"bulleted_list","data":{"delta":[{"insert":"inner"}]}}]},
        {"type":"paragraph","id":"","data":{"delta":[{"insert":"two"}]}}]}}"#;
    let mut co = CoDoc::new(7);
    assert!(co.set_document(old).unwrap().is_some());
    assert!(co.ids_added());
    let doc = co.document();
    let m = Model::parse(&doc);
    assert!(!m.page.id.is_empty());
    let ids: Vec<&str> = m.all().iter().map(|b| b.id.as_str()).collect();
    assert_eq!(ids.len(), 4);
    assert!(ids.iter().all(|id| !id.is_empty()));
    assert_eq!(m.all()[2].plain(), "inner");
    // Once the app has the ids, nothing more changes.
    assert_eq!(co.set_document(&doc).unwrap(), None);
    assert!(!co.ids_added());

    // Two blocks with the same id: the second one gets a new id.
    let twice = r#"{"document":{"type":"page","id":"pg","children":[
        {"type":"paragraph","id":"same","data":{"delta":[{"insert":"a"}]}},
        {"type":"paragraph","id":"same","data":{"delta":[{"insert":"b"}]}}]}}"#;
    let mut co = CoDoc::new(8);
    co.set_document(twice).unwrap();
    assert!(co.ids_added());
    let m = Model::parse(&co.document());
    assert_eq!(m.page.children[0].id, "same");
    assert_ne!(m.page.children[1].id, "same");
    assert_eq!(m.page.children[1].plain(), "b");
}

#[test]
fn text_steps_count_utf16_units() {
    let (mut a, mut b) = pair(vec![Block::para("p1", "café 👋🏽 漢字 مرحبا")]);
    // After "café 👋🏽": 5 + 4 UTF-16 units (the emoji is two chars of two units).
    let ua = a
        .edit(|m| type_at(m.find_mut("p1").unwrap(), 7, "X", none()))
        .unwrap();
    assert_eq!(
        b.take(&ua),
        vec![BlockChange::Text {
            id: "p1".into(),
            ops: vec![TextOp::Retain(9), TextOp::Insert("X".into(), "{}".into())]
        }]
    );
    // Bold on "漢字": it starts after "café 👋🏽X " = 11 units.
    let ua = a
        .edit(|m| style(m.find_mut("p1").unwrap(), 9, 11, "bold", Some(json!(true))))
        .unwrap();
    assert_eq!(
        b.take(&ua),
        vec![BlockChange::Text {
            id: "p1".into(),
            ops: vec![
                TextOp::Retain(11),
                TextOp::Format(2, r#"{"bold":true}"#.into())
            ]
        }]
    );
    // Delete the emoji (4 units) and the X.
    let ua = a
        .edit(|m| delete_at(m.find_mut("p1").unwrap(), 5, 8))
        .unwrap();
    assert_eq!(
        b.take(&ua),
        vec![BlockChange::Text {
            id: "p1".into(),
            ops: vec![TextOp::Retain(5), TextOp::Delete(5)]
        }]
    );
    assert_eq!(b.text("p1"), "café  漢字 مرحبا");
}

#[test]
fn checkbox_and_type_changes() {
    let mut todo = Block::new("t1", "todo_list", Some(vec![run("task", json!({}))]));
    todo.data.insert("checked".into(), json!(false));
    let (mut a, mut b) = pair(vec![
        todo,
        Block::para("p1", "text"),
        Block::new("d1", "divider", None),
    ]);
    let ua = a
        .edit(|m| {
            m.find_mut("t1")
                .unwrap()
                .data
                .insert("checked".into(), json!(true));
            let p = m.find_mut("p1").unwrap();
            p.ty = "heading".into();
            p.data.insert("level".into(), json!(2));
            // A divider becomes a paragraph with text, like "turn into".
            let d = m.find_mut("d1").unwrap();
            d.ty = "paragraph".into();
            d.text = Some(vec![run("now text", json!({}))]);
        })
        .unwrap();
    // At the same time B checks the box too and types in the to-do.
    let ub = b
        .edit(|m| {
            let t = m.find_mut("t1").unwrap();
            t.data.insert("checked".into(), json!(true));
            type_at(t, 4, "s", none());
        })
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    assert_eq!(a.co.document(), b.co.document());
    assert_eq!(a.text("t1"), "tasks");
    assert_eq!(a.model.find("p1").unwrap().ty, "heading");
    assert_eq!(a.text("d1"), "now text");
    // And back: the paragraph turns into a divider again.
    let ua = a
        .edit(|m| {
            let d = m.find_mut("d1").unwrap();
            d.ty = "divider".into();
            d.text = None;
        })
        .unwrap();
    b.take(&ua);
    assert_eq!(b.model.find("d1").unwrap().text, None);
}

#[test]
fn same_id_made_by_two_people() {
    let (mut a, mut b) = pair(vec![Block::para("p1", "one")]);
    let ua = a
        .edit(|m| m.put(None, Some("p1"), Block::para("same", "from a")))
        .unwrap();
    let ub = b
        .edit(|m| m.put(None, Some("p1"), Block::para("same", "from b")))
        .unwrap();
    a.take(&ub);
    b.take(&ua);
    assert_eq!(a.co.document(), b.co.document());
    let ids: Vec<String> = a.model.all().iter().map(|b| b.id.clone()).collect();
    assert_eq!(ids.len(), 3);
    assert!(ids.contains(&"same".to_string()));
    let other = ids
        .iter()
        .find(|id| id.starts_with("same~"))
        .expect("the second one gets its own id")
        .clone();
    // Both blocks can still be edited.
    let ua = a
        .edit(|m| type_at(m.find_mut(&other).unwrap(), 0, "x", none()))
        .unwrap();
    b.take(&ua);
    assert_eq!(a.co.document(), b.co.document());
}

#[test]
fn bad_input_is_an_error() {
    let mut co = CoDoc::new(1);
    assert!(co.set_document("not json").is_err());
    assert!(co.set_document(r#"{"nothing": 1}"#).is_err());
    assert!(co
        .set_document(r#"{"document": {"type": "page", "children": [{"data": {}}]}}"#)
        .is_err());
    assert!(co.import(b"garbage").is_err());
    // A half emoji (lone surrogate) from Dart is fine.
    let half = r#"{"document":{"type":"page","id":"p","children":[{"type":"paragraph","id":"a","data":{"delta":[{"insert":"x|ud83dy"}]}}]}}"#
        .replace('|', "\\");
    assert!(co.set_document(&half).unwrap().is_some());
    assert!(co.document().contains("x\u{fffd}y"));
}

// ---------------------------------------------------------------------------
// Random edits on three peers
// ---------------------------------------------------------------------------

const WORDS: &[&str] = &[
    "a",
    "bc",
    " ",
    "é",
    "👋🏽",
    "漢字",
    "مرحبا",
    "café 👋🏽 漢字 مرحبا",
    "xyz ",
];

fn random_style(rng: &mut Rng) -> (&'static str, Option<Value>) {
    let n = rng.below(4);
    let pick = *rng.pick(&["bold", "italic", "href", "code", "sparkle"]);
    if rng.chance(25) {
        return (pick, None);
    }
    let v = match pick {
        "href" => json!(format!("https://w.example/{n}")),
        "sparkle" => json!({"n": n}),
        _ => json!(true),
    };
    (pick, Some(v))
}

fn subtree_ids(b: &Block, out: &mut Vec<String>) {
    out.push(b.id.clone());
    for c in &b.children {
        subtree_ids(c, out);
    }
}

fn random_edit(m: &mut Model, rng: &mut Rng, peer: usize, counter: &mut usize) {
    let ids: Vec<String> = m.all().iter().map(|b| b.id.clone()).collect();
    let text_ids: Vec<String> = m
        .all()
        .iter()
        .filter(|b| b.text.is_some())
        .map(|b| b.id.clone())
        .collect();
    let mut new_id = || {
        *counter += 1;
        format!("n{peer}x{counter}")
    };
    let roll = rng.below(100);
    // Some edits need a block with text: the text ones, Enter and Backspace.
    let needs_text = roll < 54 || (88..=97).contains(&roll);
    if text_ids.is_empty() && needs_text || ids.is_empty() {
        // Nothing to edit: add a block.
        let b = Block::para(&new_id(), rng.pick(WORDS));
        m.put(None, None, b);
        return;
    }
    match roll {
        0..=29 => {
            let b = m.find_mut(rng.pick(&text_ids)).unwrap();
            let len = chars_of(b).len();
            let pos = rng.below(len + 1);
            // Like an editor: new text takes the styles of the char before.
            let a = if pos > 0 && rng.chance(70) {
                chars_of(b)[pos - 1].1.clone()
            } else {
                none()
            };
            type_at(b, pos, rng.pick(WORDS), a);
        }
        30..=41 => {
            let b = m.find_mut(rng.pick(&text_ids)).unwrap();
            let len = chars_of(b).len();
            if len > 0 {
                let from = rng.below(len);
                let to = from + 1 + rng.below((len - from).min(6));
                delete_at(b, from, to);
            }
        }
        42..=53 => {
            let b = m.find_mut(rng.pick(&text_ids)).unwrap();
            let len = chars_of(b).len();
            if len > 0 {
                let from = rng.below(len);
                let to = from + 1 + rng.below(len - from);
                let (k, v) = random_style(rng);
                style(b, from, to, k, v);
            }
        }
        54..=65 => {
            let ty = *rng.pick(&[
                "paragraph",
                "heading",
                "todo_list",
                "bulleted_list",
                "quote",
                "divider",
                "wren_widget",
            ]);
            let text = match ty {
                "divider" | "wren_widget" => None,
                _ => Some(vec![Run {
                    text: rng.pick(WORDS).to_string(),
                    attrs: none(),
                }]),
            };
            let mut b = Block::new(&new_id(), ty, text);
            match ty {
                "heading" => {
                    b.data.insert("level".into(), json!(1 + rng.below(3)));
                }
                "todo_list" => {
                    b.data.insert("checked".into(), json!(false));
                }
                "wren_widget" => {
                    b.data
                        .insert("cfg".into(), json!({"a": [1, 2.5], "n": rng.below(9)}));
                }
                _ => {}
            }
            let parent = if rng.chance(70) || ids.is_empty() {
                None
            } else {
                Some(rng.pick(&ids).clone())
            };
            let list_len = match &parent {
                None => m.page.children.len(),
                Some(p) => m.find(p).unwrap().children.len(),
            };
            let at = rng.below(list_len + 1);
            let after = if at == 0 {
                None
            } else {
                Some(match &parent {
                    None => m.page.children[at - 1].id.clone(),
                    Some(p) => m.find(p).unwrap().children[at - 1].id.clone(),
                })
            };
            m.put(parent.as_deref(), after.as_deref(), b);
        }
        66..=71 => {
            m.remove(rng.pick(&ids));
        }
        72..=79 => {
            let id = rng.pick(&ids).clone();
            let mut inside = vec![];
            subtree_ids(m.find(&id).unwrap(), &mut inside);
            let b = m.remove(&id).unwrap();
            let places: Vec<Option<String>> = std::iter::once(None)
                .chain(
                    ids.iter()
                        .filter(|x| !inside.contains(x))
                        .map(|x| Some(x.clone())),
                )
                .collect();
            let parent = rng.pick(&places).clone();
            let list: Vec<String> = match &parent {
                None => m.page.children.iter().map(|c| c.id.clone()).collect(),
                Some(p) => m
                    .find(p)
                    .unwrap()
                    .children
                    .iter()
                    .map(|c| c.id.clone())
                    .collect(),
            };
            let at = rng.below(list.len() + 1);
            let after = if at == 0 {
                None
            } else {
                Some(list[at - 1].clone())
            };
            m.put(parent.as_deref(), after.as_deref(), b);
        }
        80..=87 => {
            let b = m.find_mut(rng.pick(&ids)).unwrap();
            match b.ty.as_str() {
                "todo_list" => {
                    let on = b.data.get("checked") == Some(&json!(true));
                    b.data.insert("checked".into(), json!(!on));
                }
                "heading" => {
                    b.data.insert("level".into(), json!(1 + rng.below(3)));
                }
                _ if b.text.is_some() => {
                    // "Turn into" another kind, keeping the text.
                    let ty = *rng.pick(&[
                        "paragraph",
                        "heading",
                        "quote",
                        "todo_list",
                        "bulleted_list",
                    ]);
                    b.ty = ty.into();
                    b.data.clear();
                    if ty == "heading" {
                        b.data.insert("level".into(), json!(2));
                    }
                    if ty == "todo_list" {
                        b.data.insert("checked".into(), json!(false));
                    }
                }
                _ => {}
            }
            if rng.chance(30) {
                if b.data.contains_key("color") {
                    b.data.remove("color");
                } else {
                    b.data
                        .insert("color".into(), json!(*rng.pick(&["red", "blue"])));
                }
            }
        }
        88..=93 => {
            // Enter in the middle of a block: the end goes to a new block.
            let id = rng.pick(&text_ids).clone();
            let fresh = new_id();
            let b = m.find_mut(&id).unwrap();
            let cs = chars_of(b);
            let pos = rng.below(cs.len() + 1);
            set_chars(b, cs[..pos].to_vec());
            let mut tail = Block::new(&fresh, "paragraph", None);
            set_chars(&mut tail, cs[pos..].to_vec());
            let parent = parent_of(m, &id);
            m.put(parent.as_deref(), Some(&id), tail);
        }
        94..=97 => {
            // Backspace at the start: join a block into the one before it.
            let id = rng.pick(&text_ids).clone();
            let parent = parent_of(m, &id);
            let list: Vec<Block> = match &parent {
                None => m.page.children.clone(),
                Some(p) => m.find(p).unwrap().children.clone(),
            };
            let i = list.iter().position(|b| b.id == id).unwrap();
            if i > 0 && list[i - 1].text.is_some() && list[i].children.is_empty() {
                let gone = m.remove(&id).unwrap();
                let prev = m.find_mut(&list[i - 1].id).unwrap();
                let mut cs = chars_of(prev);
                cs.extend(chars_of(&gone));
                set_chars(prev, cs);
            }
        }
        _ => {
            // A block gains or loses its text.
            let b = m.find_mut(rng.pick(&ids)).unwrap();
            if b.ty == "paragraph" {
                b.ty = "divider".into();
                b.text = None;
            } else if b.ty == "divider" {
                b.ty = "paragraph".into();
                b.text = Some(vec![]);
            }
        }
    }
}

fn parent_of(m: &Model, id: &str) -> Option<String> {
    fn go(b: &Block, id: &str) -> Option<Option<String>> {
        for c in &b.children {
            if c.id == id {
                return Some(Some(b.id.clone()));
            }
            if let Some(x) = go(c, id) {
                return Some(x);
            }
        }
        None
    }
    let p = go(&m.page, id).expect("block is in the doc").unwrap();
    if p == m.page.id {
        None
    } else {
        Some(p)
    }
}

fn random_run(seed: u64, steps: usize) {
    let mut rng = Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1);
    let mut peers = vec![
        Peer::new(seed * 10 + 1),
        Peer::new(seed * 10 + 2),
        Peer::new(seed * 10 + 3),
    ];
    let mut inbox: Vec<Vec<Vec<u8>>> = vec![vec![], vec![], vec![]];
    let mut counter = 0;
    let mut next_peer = seed * 10 + 4;
    let mut sent = 0;
    let mut imports = 0;
    let mut restarts = 0;
    for _ in 0..steps {
        let who = rng.below(3);
        if rng.chance(50) {
            let n = 1 + rng.below(3);
            let bytes = peers[who].edit(|m| {
                for _ in 0..n {
                    random_edit(m, &mut rng, who, &mut counter);
                }
            });
            if let Some(b) = bytes {
                sent += 1;
                for (other, box_) in inbox.iter_mut().enumerate() {
                    if other != who {
                        box_.push(b.clone());
                    }
                }
            }
        } else if !inbox[who].is_empty() {
            let i = rng.below(inbox[who].len());
            // Sometimes the same bytes come again later.
            let msg = if rng.chance(15) {
                inbox[who][i].clone()
            } else {
                inbox[who].remove(i)
            };
            peers[who].take(&msg);
            imports += 1;
        }
        if rng.chance(2) {
            // The app restarts this peer from its own snapshot, with a new peer id.
            let snap = peers[who].co.snapshot().unwrap();
            let before = peers[who].co.document();
            peers[who] = Peer::from(next_peer, &[snap]);
            next_peer += 1;
            restarts += 1;
            assert_eq!(peers[who].co.document(), before);
        }
    }
    // Deliver everything that is left, in a random order.
    while inbox.iter().any(|b| !b.is_empty()) {
        let who = rng.below(3);
        if inbox[who].is_empty() {
            continue;
        }
        let i = rng.below(inbox[who].len());
        let msg = if rng.chance(10) {
            inbox[who][i].clone()
        } else {
            inbox[who].remove(i)
        };
        peers[who].take(&msg);
        imports += 1;
    }
    let first = peers[0].co.document();
    for p in &mut peers {
        assert_eq!(p.co.document(), first, "seed {seed}: peers differ");
        assert_eq!(
            p.co.set_document(&p.model.json()).unwrap(),
            None,
            "seed {seed}"
        );
        assert!(p.co.view_is_fresh());
        assert_eq!(p.co.style_fallbacks(), 0);
    }
    assert!(
        sent > steps / 5,
        "seed {seed}: too few edits were sent ({sent})"
    );
    let blocks = peers[0].model.all().len();
    println!("seed {seed}: {sent} updates sent, {imports} imports, {restarts} restarts, {blocks} blocks at the end");
}

#[test]
fn random_edits_on_three_peers_end_the_same() {
    for seed in 1..=12 {
        random_run(seed, 300);
    }
}

/// A longer run. `cargo test --release --test co_edit -- --ignored`
#[test]
#[ignore]
fn random_edits_long_soak() {
    for seed in 100..=160 {
        random_run(seed, 800);
    }
}
