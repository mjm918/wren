//! Live co-editing of Docs, over `wren-docs` (the Loro CRDT).
//!
//! The app keeps one `LiveDoc` per open doc. Every call is quick (a few ms on
//! a big doc) and sync, so the order of calls is the order of edits.

use std::hash::{Hash, Hasher};

use flutter_rust_bridge::frb;
use wren_docs::{BlockChange, CoDoc, TextOp};

use super::core::Failure;

impl From<wren_docs::Error> for Failure {
    fn from(e: wren_docs::Error) -> Self {
        Failure { kind: "Doc".into(), message: format!("The doc could not be updated: {e}") }
    }
}

/// One step for the editor after changes from someone else.
pub struct DocStep {
    /// "inserted", "removed", "moved", "changed" or "text".
    pub kind: String,
    pub id: String,
    pub parent: Option<String>,
    pub after: Option<String>,
    /// The block as JSON, without its children ("inserted", "changed").
    pub block: Option<String>,
    pub ops: Vec<DocTextOp>,
}

/// One part of a text change, counted in UTF-16 units like Dart strings.
pub struct DocTextOp {
    /// "retain", "insert", "delete" or "format".
    pub kind: String,
    pub n: u32,
    pub text: String,
    /// Styles as a JSON object ("{}" for none).
    pub attrs: String,
}

/// What came out of new bytes: the steps, and the whole doc after them.
pub struct DocImport {
    pub steps: Vec<DocStep>,
    pub document: String,
}

fn step(c: BlockChange) -> DocStep {
    let base = |kind: &str, id: String| DocStep { kind: kind.into(), id, parent: None, after: None, block: None, ops: vec![] };
    match c {
        BlockChange::Inserted { id, parent, after, block } => DocStep { parent, after, block: Some(block), ..base("inserted", id) },
        BlockChange::Removed { id } => base("removed", id),
        BlockChange::Moved { id, parent, after } => DocStep { parent, after, ..base("moved", id) },
        BlockChange::Changed { id, block } => DocStep { block: Some(block), ..base("changed", id) },
        BlockChange::Text { id, ops } => DocStep {
            ops: ops
                .into_iter()
                .map(|op| match op {
                    TextOp::Retain(n) => DocTextOp { kind: "retain".into(), n: n as u32, text: String::new(), attrs: "{}".into() },
                    TextOp::Insert(s, a) => DocTextOp { kind: "insert".into(), n: 0, text: s, attrs: a },
                    TextOp::Delete(n) => DocTextOp { kind: "delete".into(), n: n as u32, text: String::new(), attrs: "{}".into() },
                    TextOp::Format(n, a) => DocTextOp { kind: "format".into(), n: n as u32, text: String::new(), attrs: a },
                })
                .collect(),
            ..base("text", id)
        },
    }
}

fn random_peer() -> u64 {
    // Any value but u64::MAX. Fresh for every open copy.
    let mut b = [0u8; 8];
    if getrandom::fill(&mut b).is_err() {
        let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(1);
        b = (t as u64).to_le_bytes();
    }
    u64::from_le_bytes(b) % (u64::MAX - 1)
}

/// A doc open for editing together.
#[frb(opaque)]
pub struct LiveDoc {
    doc: CoDoc,
}

impl LiveDoc {
    /// Starts from update and snapshot bytes from the doc's room, in any order.
    #[frb(sync)]
    pub fn open(parts: Vec<Vec<u8>>) -> Result<LiveDoc, Failure> {
        let doc = if parts.is_empty() { CoDoc::new(random_peer()) } else { CoDoc::from_updates(random_peer(), &parts)? };
        Ok(LiveDoc { doc })
    }

    /// The first state of a doc that was never edited together, made from
    /// its saved text. Two people who do this at the same moment from the
    /// same text make the very same bytes, so the text is not doubled.
    #[frb(sync)]
    pub fn seed(doc_id: String, json: String) -> Result<Vec<u8>, Failure> {
        let mut h = std::collections::hash_map::DefaultHasher::new();
        doc_id.hash(&mut h);
        json.hash(&mut h);
        let mut seed = CoDoc::new(h.finish() % (u64::MAX - 1));
        Ok(seed.set_document(&json)?.unwrap_or_default())
    }

    /// After a local edit: the whole editor JSON. Gives the bytes to send, or
    /// nothing when nothing changed.
    #[frb(sync)]
    pub fn local(&mut self, json: String) -> Result<Option<Vec<u8>>, Failure> {
        Ok(self.doc.set_document(&json)?)
    }

    /// True when the last `local` gave a block a new id. Then load the ids
    /// from `document`.
    #[frb(sync)]
    pub fn ids_added(&self) -> bool {
        self.doc.ids_added()
    }

    /// Bytes from the room (anyone's, mine too; twice is fine).
    #[frb(sync)]
    pub fn import(&mut self, bytes: Vec<u8>) -> Result<DocImport, Failure> {
        let steps = self.doc.import(&bytes)?.into_iter().map(step).collect();
        Ok(DocImport { steps, document: self.doc.document() })
    }

    /// The whole doc as editor JSON.
    #[frb(sync)]
    pub fn document(&self) -> String {
        self.doc.document()
    }

    /// The whole doc with its history, to post now and then.
    #[frb(sync)]
    pub fn snapshot(&self) -> Result<Vec<u8>, Failure> {
        Ok(self.doc.snapshot()?)
    }
}
