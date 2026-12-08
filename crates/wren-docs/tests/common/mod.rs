//! Test helpers: a small copy of the app's editor model.
//!
//! It plays the app: it makes JSON in the editor's shape for
//! `set_document`, and applies the `BlockChange`s from `import` the way the
//! app is told to. If our steps are wrong, the model drifts from
//! `document()` and the tests catch it.
#![allow(dead_code)]

use serde_json::{json, Map, Value};
use wren_docs::{BlockChange, CoDoc, TextOp};

pub type Attrs = Map<String, Value>;

#[derive(Clone, Debug, PartialEq)]
pub struct Run {
    pub text: String,
    pub attrs: Attrs,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Block {
    pub id: String,
    pub ty: String,
    /// Data without the delta.
    pub data: Attrs,
    pub text: Option<Vec<Run>>,
    pub extra: Attrs,
    pub children: Vec<Block>,
}

impl Block {
    pub fn para(id: &str, text: &str) -> Block {
        Block::new(
            id,
            "paragraph",
            Some(vec![Run {
                text: text.into(),
                attrs: Attrs::new(),
            }]),
        )
    }

    pub fn new(id: &str, ty: &str, text: Option<Vec<Run>>) -> Block {
        Block {
            id: id.into(),
            ty: ty.into(),
            data: Attrs::new(),
            text: text.map(norm),
            extra: Attrs::new(),
            children: vec![],
        }
    }

    pub fn plain(&self) -> String {
        self.text
            .iter()
            .flatten()
            .map(|r| r.text.as_str())
            .collect()
    }
}

/// The whole doc: the page block holds the blocks.
#[derive(Clone, Debug, PartialEq)]
pub struct Model {
    pub page: Block,
}

impl Model {
    pub fn new(blocks: Vec<Block>) -> Model {
        let mut page = Block::new("page1", "page", None);
        page.children = blocks;
        Model { page }
    }

    pub fn parse(json: &str) -> Model {
        let v: Value = serde_json::from_str(json).unwrap();
        Model {
            page: block_from(&v["document"]),
        }
    }

    pub fn json(&self) -> String {
        json!({ "document": block_json(&self.page, true) }).to_string()
    }

    pub fn find(&self, id: &str) -> Option<&Block> {
        fn go<'a>(b: &'a Block, id: &str) -> Option<&'a Block> {
            for c in &b.children {
                if c.id == id {
                    return Some(c);
                }
                if let Some(x) = go(c, id) {
                    return Some(x);
                }
            }
            None
        }
        go(&self.page, id)
    }

    pub fn find_mut(&mut self, id: &str) -> Option<&mut Block> {
        fn go<'a>(b: &'a mut Block, id: &str) -> Option<&'a mut Block> {
            for c in b.children.iter_mut() {
                if c.id == id {
                    return Some(c);
                }
                if let Some(x) = go(c, id) {
                    return Some(x);
                }
            }
            None
        }
        go(&mut self.page, id)
    }

    /// Takes the block (with its children) out.
    pub fn remove(&mut self, id: &str) -> Option<Block> {
        fn go(b: &mut Block, id: &str) -> Option<Block> {
            if let Some(i) = b.children.iter().position(|c| c.id == id) {
                return Some(b.children.remove(i));
            }
            b.children.iter_mut().find_map(|c| go(c, id))
        }
        go(&mut self.page, id)
    }

    /// Puts a block after `after`, or first under `parent`.
    pub fn put(&mut self, parent: Option<&str>, after: Option<&str>, block: Block) {
        let list = match parent {
            None => &mut self.page.children,
            Some(p) => {
                &mut self
                    .find_mut(p)
                    .unwrap_or_else(|| panic!("no parent {p}"))
                    .children
            }
        };
        let at = match after {
            None => 0,
            Some(a) => {
                list.iter()
                    .position(|c| c.id == a)
                    .unwrap_or_else(|| panic!("no block {a} to put after"))
                    + 1
            }
        };
        list.insert(at, block);
    }

    /// Every block, in reading order.
    pub fn all(&self) -> Vec<&Block> {
        fn go<'a>(b: &'a Block, out: &mut Vec<&'a Block>) {
            for c in &b.children {
                out.push(c);
                go(c, out);
            }
        }
        let mut out = vec![];
        go(&self.page, &mut out);
        out
    }

    /// Applies the steps of one import, as the app would.
    pub fn apply(&mut self, changes: &[BlockChange]) {
        for ch in changes {
            match ch {
                BlockChange::Removed { id } => {
                    self.remove(id);
                }
                BlockChange::Inserted {
                    id,
                    parent,
                    after,
                    block,
                } => {
                    let v: Value = serde_json::from_str(block).unwrap();
                    let mut b = block_from(&v);
                    assert!(
                        b.children.is_empty(),
                        "inserted blocks come without children"
                    );
                    b.id = id.clone();
                    self.put(parent.as_deref(), after.as_deref(), b);
                }
                BlockChange::Moved { id, parent, after } => {
                    let b = self
                        .remove(id)
                        .unwrap_or_else(|| panic!("moved block {id} is not here"));
                    self.put(parent.as_deref(), after.as_deref(), b);
                }
                BlockChange::Changed { id, block } => {
                    let v: Value = serde_json::from_str(block).unwrap();
                    let nb = block_from(&v);
                    let target = if self.find(id).is_some() {
                        self.find_mut(id).unwrap()
                    } else {
                        assert_eq!(nb.ty, "page", "changed block {id} is not here");
                        self.page.id = id.clone();
                        &mut self.page
                    };
                    target.ty = nb.ty;
                    target.data = nb.data;
                    target.extra = nb.extra;
                    if target.text.is_some() != nb.text.is_some() {
                        target.text = nb.text;
                    }
                }
                BlockChange::Text { id, ops } => {
                    let b = self
                        .find_mut(id)
                        .unwrap_or_else(|| panic!("text block {id} is not here"));
                    let runs = b.text.take().expect("text change on a block without text");
                    b.text = Some(apply_ops(&runs, ops));
                }
            }
        }
    }
}

pub fn norm(runs: Vec<Run>) -> Vec<Run> {
    let mut out: Vec<Run> = vec![];
    for r in runs {
        if r.text.is_empty() {
            continue;
        }
        match out.last_mut() {
            Some(l) if l.attrs == r.attrs => l.text.push_str(&r.text),
            _ => out.push(r),
        }
    }
    out
}

fn block_from(v: &Value) -> Block {
    let mut b = Block::new(
        v["id"].as_str().unwrap_or(""),
        v["type"].as_str().unwrap(),
        None,
    );
    if let Some(Value::Object(d)) = v.get("data") {
        for (k, x) in d {
            if k == "delta" && b.ty != "page" {
                let runs = x
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|op| Run {
                        text: op["insert"].as_str().unwrap().to_string(),
                        attrs: op
                            .get("attributes")
                            .and_then(|a| a.as_object().cloned())
                            .unwrap_or_default(),
                    })
                    .collect();
                b.text = Some(norm(runs));
            } else {
                b.data.insert(k.clone(), x.clone());
            }
        }
    }
    for (k, x) in v.as_object().unwrap() {
        if !["id", "type", "data", "children"].contains(&k.as_str()) {
            b.extra.insert(k.clone(), x.clone());
        }
    }
    if let Some(Value::Array(kids)) = v.get("children") {
        b.children = kids.iter().map(block_from).collect();
    }
    b
}

fn block_json(b: &Block, with_children: bool) -> Value {
    let mut m = Map::new();
    m.insert("type".into(), json!(b.ty));
    if !b.id.is_empty() {
        m.insert("id".into(), json!(b.id));
    }
    let mut data = b.data.clone();
    if let Some(runs) = &b.text {
        let delta: Vec<Value> = runs
            .iter()
            .map(|r| {
                if r.attrs.is_empty() {
                    json!({ "insert": r.text })
                } else {
                    json!({ "insert": r.text, "attributes": r.attrs })
                }
            })
            .collect();
        data.insert("delta".into(), Value::Array(delta));
    }
    if !data.is_empty() {
        m.insert("data".into(), Value::Object(data));
    }
    for (k, x) in &b.extra {
        m.insert(k.clone(), x.clone());
    }
    if with_children && !b.children.is_empty() {
        m.insert(
            "children".into(),
            Value::Array(b.children.iter().map(|c| block_json(c, true)).collect()),
        );
    }
    Value::Object(m)
}

/// Applies text ops (UTF-16 counts) to runs, like Dart would.
pub fn apply_ops(runs: &[Run], ops: &[TextOp]) -> Vec<Run> {
    let mut src: Vec<(char, Attrs)> = vec![];
    for r in runs {
        for c in r.text.chars() {
            src.push((c, r.attrs.clone()));
        }
    }
    let mut at = 0;
    let mut out: Vec<Run> = vec![];
    // Takes chars from `src` until `n` UTF-16 units are used.
    let take = |at: &mut usize, n: usize| -> Vec<(char, Attrs)> {
        let mut units = 0;
        let mut got = vec![];
        while units < n {
            let (c, a) = src
                .get(*at)
                .cloned()
                .expect("ops go past the end of the text");
            units += c.len_utf16();
            got.push((c, a));
            *at += 1;
        }
        assert_eq!(units, n, "an op cut a char in half");
        got
    };
    let push = |out: &mut Vec<Run>, c: char, a: Attrs| match out.last_mut() {
        Some(l) if l.attrs == a => l.text.push(c),
        _ => out.push(Run {
            text: c.to_string(),
            attrs: a,
        }),
    };
    for op in ops {
        match op {
            TextOp::Retain(n) => {
                for (c, a) in take(&mut at, *n) {
                    push(&mut out, c, a);
                }
            }
            TextOp::Delete(n) => {
                take(&mut at, *n);
            }
            TextOp::Insert(s, attrs) => {
                let a: Attrs = serde_json::from_str(attrs).unwrap();
                for c in s.chars() {
                    push(&mut out, c, a.clone());
                }
            }
            TextOp::Format(n, attrs) => {
                let change: Attrs = serde_json::from_str(attrs).unwrap();
                for (c, mut a) in take(&mut at, *n) {
                    for (k, v) in &change {
                        if v.is_null() {
                            a.remove(k);
                        } else {
                            a.insert(k.clone(), v.clone());
                        }
                    }
                    push(&mut out, c, a);
                }
            }
        }
    }
    for (c, a) in src[at..].iter().cloned() {
        push(&mut out, c, a);
    }
    norm(out)
}

/// Same JSON, ignoring key order.
pub fn same(a: &str, b: &str) -> bool {
    let x: Value = serde_json::from_str(a).unwrap();
    let y: Value = serde_json::from_str(b).unwrap();
    x == y
}

pub fn assert_same(a: &str, b: &str) {
    if !same(a, b) {
        panic!("not the same:\n  left:  {a}\n  right: {b}");
    }
}

/// A peer: a CoDoc plus the app's model of the doc.
pub struct Peer {
    pub co: CoDoc,
    pub model: Model,
}

impl Peer {
    pub fn new(peer: u64) -> Peer {
        let co = CoDoc::new(peer);
        let model = Model::parse(&co.document());
        Peer { co, model }
    }

    /// Starts from bytes, like a new device.
    pub fn from(peer: u64, parts: &[Vec<u8>]) -> Peer {
        let co = CoDoc::from_updates(peer, parts).unwrap();
        let model = Model::parse(&co.document());
        Peer { co, model }
    }

    /// A local edit: change the model, then hand the JSON to the CoDoc.
    /// Checks that the CRDT now holds exactly what the app has.
    pub fn edit(&mut self, f: impl FnOnce(&mut Model)) -> Option<Vec<u8>> {
        f(&mut self.model);
        self.save()
    }

    pub fn save(&mut self) -> Option<Vec<u8>> {
        // Like the editor: the page always has an id.
        if self.model.page.id.is_empty() {
            self.model.page.id = format!("page-{:p}", self);
        }
        let bytes = self.co.set_document(&self.model.json()).unwrap();
        assert!(!self.co.ids_added());
        assert_same(&self.co.document(), &self.model.json());
        assert!(
            self.co.view_is_fresh(),
            "the copy of the doc is out of date after an edit"
        );
        bytes
    }

    /// Bytes from someone else. Applies the steps to the model and checks
    /// that the model now matches the CRDT.
    pub fn take(&mut self, bytes: &[u8]) -> Vec<BlockChange> {
        let changes = self.co.import(bytes).unwrap();
        self.model.apply(&changes);
        assert_same(&self.co.document(), &self.model.json());
        assert!(
            self.co.view_is_fresh(),
            "the copy of the doc is out of date after an import"
        );
        changes
    }

    pub fn text(&self, id: &str) -> String {
        self.model.find(id).map(|b| b.plain()).unwrap_or_default()
    }
}

/// A tiny random number maker, so tests need no extra crates.
pub struct Rng(pub u64);

impl Rng {
    pub fn next(&mut self) -> u64 {
        // xorshift64*
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    pub fn below(&mut self, n: usize) -> usize {
        if n == 0 {
            0
        } else {
            (self.next() % n as u64) as usize
        }
    }

    pub fn chance(&mut self, percent: u64) -> bool {
        self.next() % 100 < percent
    }

    pub fn pick<'a, T>(&mut self, items: &'a [T]) -> &'a T {
        &items[self.below(items.len())]
    }
}
