//! Live co-editing for Wren Docs.
//!
//! Several people, each with one or more devices, edit one doc at the same
//! time and always end up with the same text. Under the hood this is the
//! [Loro](https://loro.dev) CRDT (MIT). The app never sees Loro: it hands
//! us the whole editor JSON after a local edit, and gets the whole JSON (or
//! small steps) back after a remote one.
//!
//! # Notes for the app side
//!
//! **One `CoDoc` per open doc.** Keep it in a `Mutex` in the bridge. Make
//! the calls sync (`#[frb(sync)]`): `set_document` on a 2,000-block doc
//! takes a few ms. Async calls can run in a different order than you made
//! them, and then a `set_document` with JSON from *before* an `import`
//! looks like the user undoing the remote change. Rule: apply what
//! `import` returns to the editor before you read the editor's JSON again.
//!
//! **Peer id.** Pick a new random `u64` each time you make a `CoDoc` (not
//! `u64::MAX`). Never share one between two devices or two open copies.
//! Reusing an id after a crash, with a snapshot older than what was sent,
//! breaks the doc. A fresh id costs a few bytes in the version vector.
//!
//! **Sending.** After a local edit (wait ~150-300 ms after the last key,
//! like the save timer now), call `set_document(bodyToJson(document))`. If
//! it gives bytes, send them base64 as one event in the doc's room. `None`
//! means nothing changed. If `ids_added()` is then true, some block had no
//! id or a used id: load the ids from `document()` into the editor (see
//! `_readIds` in `docs_models.dart`), or the next call adds those blocks
//! again.
//!
//! **Receiving.** Give every update event to `import`, in any order, twice
//! is fine (your own events too: they change nothing). Updates that arrive
//! before the ones they build on wait inside and apply later.
//!
//! **Snapshots.** `snapshot()` holds the whole doc with its history, and
//! also updates that still wait for older ones (say an event that could not
//! be decrypted yet). Save one on disk when the doc closes and every ~50
//! local edits. Post one to the room as a "snapshot" event about every 200
//! update events (any member may do it; two snapshots at once do no harm),
//! so a new device does not have to read the whole room. A 2,000-block doc
//! gives a snapshot of about 230 KB, which opens in about 20 ms.
//!
//! **A new device** (or a fresh start): read the room back to the newest
//! snapshot event, take it and every update event after it (plus the saved
//! snapshot on disk, if any) and call `from_updates(random_peer, &parts)`,
//! in any order. Then load `document()` into the editor. To fill gaps
//! later, ask a peer for `updates_since(your version())`.
//!
//! **Applying `import`'s steps to appflowy_editor.** Put all steps of one
//! import in one `Transaction`, applied with `isRemote: true` (it is not put
//! on the undo stack and does not fire the save listener). Find blocks by
//! id (walk the doc once and build an id → node map). Go in the order
//! given:
//!
//! - `Removed { id }`: `tr.deleteNode(node)`. Skip ids you cannot find.
//! - `Inserted { id, parent, after, block }`: `Node.fromJson(jsonDecode(block))`,
//!   then set `node.id = id` (fromJson makes a new id). Put it right after
//!   the `after` block, or first under `parent` when `after` is null
//!   (`parent` null = top level). It comes without children.
//! - `Moved { id, parent, after }`: `tr.moveNode(path, node)` to the same
//!   kind of place. Work the path out after the delete part.
//! - `Changed { id, block }`: new type or data. Same type:
//!   `tr.updateNode(node, data)`, with every key of `block.data` except
//!   `delta`, and `null` for keys that went away. New type: replace the node
//!   with one that has the same id, the new type and data, and the old
//!   children (like `_sameIds` in `editor_menus.dart`). Take
//!   `block.data.delta` only when the block had no text before or has none
//!   now; else the text comes as its own `Text` step.
//! - `Text { id, ops }`: build a `Delta`: `Retain(n)` → `TextRetain(n)`,
//!   `Insert(s, attrs)` → `TextInsert(s, attributes: attrs)`, `Delete(n)` →
//!   `TextDelete(length: n)`, `Format(n, attrs)` → `TextRetain(n,
//!   attributes: attrs)` (a `null` there takes the style away). `attrs` is
//!   a JSON object. Add `UpdateTextOperation(node.path, delta,
//!   delta.invert(node.delta!))` to the transaction. All counts are UTF-16
//!   units, like Dart string lengths.
//!
//! **Keeping the cursor.** Before applying, note the cursor as (block id,
//! offset). If that block gets a `Text` step, walk its ops: `Retain(n)` and
//! `Format(n)` move along; `Insert(s)` before the cursor adds `s.length`
//! (one at the cursor itself can go either way);
//! `Delete(n)` before the cursor takes off `n` (or as much as reaches it).
//! After applying, find the block's new path by id and set the selection
//! with `SelectionUpdateReason.remote`. If the block was removed, put the
//! cursor at the end of the block before it. When there are many steps, it
//! is also fine to load the whole `document()` again and put the cursor
//! back by (block id, offset).
//!
//! # How the doc is kept
//!
//! Blocks live in a Loro movable tree. Each block is one tree node. The
//! node's meta map holds the block's id, type, every data key as a plain
//! JSON value (`d:<key>`), unknown block keys (`x:<key>`), and its text as a
//! Loro rich text with marks. Why a tree and not lists of maps: lists of
//! blocks inside blocks cannot move a block to another list, so indent and
//! outdent would be delete + insert, and an edit someone makes at the same
//! time to that block would be lost. The tree moves nodes safely (no
//! loops, last move wins), and a delete beats an edit in the same block.

mod changes;
mod edit;
mod error;
mod json;
mod text;
mod view;

use std::collections::{HashMap, HashSet};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::{Arc, Mutex};

use loro::event::{Diff, DiffEvent};
use loro::{
    EventTriggerKind, ExpandType, ExportMode, Index, LoroDoc, StyleConfig, StyleConfigMap,
    Subscription, TextDelta, TreeID, VersionVector,
};

pub use error::{Error, Result};

use view::{View, BLOCKS, TEXT};

/// One change after an [`CoDoc::import`]. Ids are block ids, as in
/// [`CoDoc::document`]. Apply the changes in the order given; see the notes
/// at the top of this crate.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum BlockChange {
    /// A new block. `block` is its JSON without children. Put it right
    /// after the `after` block, or first under `parent` when `after` is
    /// `None`. `parent` is `None` for the top level.
    Inserted {
        id: String,
        parent: Option<String>,
        after: Option<String>,
        block: String,
    },
    /// The block is gone, with all its children.
    Removed { id: String },
    /// The block (with its children) now sits after `after`, or first under
    /// `parent` when `after` is `None`.
    Moved {
        id: String,
        parent: Option<String>,
        after: Option<String>,
    },
    /// The type or data changed (not the text). `block` is the block's new
    /// JSON without children. For the page block, `id` is the page id.
    Changed { id: String, block: String },
    /// The text changed. Counts are UTF-16 units.
    Text { id: String, ops: Vec<TextOp> },
}

/// One step of a text change. Counts are UTF-16 units, like Dart string
/// lengths. Styles (`attrs`) are a JSON object, `"{}"` for none.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TextOp {
    /// Keep the next `n` units as they are.
    Retain(usize),
    /// Put in this text, with these styles.
    Insert(String, String),
    /// Take out the next `n` units.
    Delete(usize),
    /// Keep the next `n` units but change their styles. A `null` value
    /// takes that style away.
    Format(usize, String),
}

/// A doc being edited together.
pub struct CoDoc {
    doc: LoroDoc,
    /// What Loro holds, as plain data. Brought up to date after every
    /// change (only the blocks that changed are read again).
    view: View,
    /// What Loro told us while importing.
    seen: Arc<Mutex<Seen>>,
    _events: Subscription,
    ids_added: bool,
    /// If a local edit failed half way, its operations are in the doc but
    /// were not sent. The next local edit sends from here.
    unsent_from: Option<VersionVector>,
    fallbacks: usize,
}

impl CoDoc {
    /// An empty doc. `peer` must be unique to this copy of the doc; pick a
    /// new random one each time (not `u64::MAX`).
    pub fn new(peer: u64) -> CoDoc {
        let doc = LoroDoc::new();
        // Fails only for u64::MAX; then Loro keeps its own random id.
        let _ = doc.set_peer_id(peer);
        doc.config_text_style(text_styles());
        // Styles we do not know (from newer apps) do not grow at the edges.
        doc.config_default_text_style(Some(StyleConfig {
            expand: ExpandType::None,
        }));
        doc.get_tree(BLOCKS).enable_fractional_index(0);

        let seen: Arc<Mutex<Seen>> = Arc::default();
        let sink = seen.clone();
        let events = doc.subscribe_root(Arc::new(move |e: DiffEvent| {
            if !matches!(e.triggered_by, EventTriggerKind::Import) {
                return;
            }
            let mut seen = sink.lock().unwrap_or_else(|p| p.into_inner());
            seen.note(e);
        }));
        CoDoc {
            doc,
            view: View::default(),
            seen,
            _events: events,
            ids_added: false,
            unsent_from: None,
            fallbacks: 0,
        }
    }

    /// A doc from saved snapshots and/or updates, in any order. A part that
    /// cannot be read is skipped; it is an error only if no part can be read.
    pub fn from_updates(peer: u64, parts: &[Vec<u8>]) -> Result<CoDoc> {
        let mut co = CoDoc::new(peer);
        let parts = open_packs(parts);
        let parts = &parts[..];
        if !parts.is_empty() {
            let all = catch_unwind(AssertUnwindSafe(|| co.doc.import_batch(parts)));
            if !matches!(all, Ok(Ok(_))) {
                // Some part is broken. Take the others one by one.
                let mut good = 0;
                for p in parts {
                    if let Ok(Ok(_)) = catch_unwind(AssertUnwindSafe(|| co.doc.import(p))) {
                        good += 1;
                    }
                }
                if good == 0 {
                    return Err(Error::BadUpdate("none of the parts could be read".into()));
                }
            }
        }
        co.take_seen();
        co.view = View::read(&co.doc);
        Ok(co)
    }

    /// A local edit. `json` is the whole document from the editor. We find
    /// what changed, write it into the CRDT, and return the update bytes to
    /// send. `None` when nothing changed.
    pub fn set_document(&mut self, json: &str) -> Result<Option<Vec<u8>>> {
        let mut root = json::parse_document(json)?;
        json::limit_depth(&mut root);
        let before = self.doc.oplog_vv();
        let result = edit::apply(&self.doc, &self.view, &root);
        self.doc.commit();
        let changed = self.doc.oplog_vv() != before;
        if changed {
            match &result {
                Ok(o) => self.view.refresh(&self.doc, &o.touched),
                // Half done: read it all, to be sure we match Loro.
                Err(_) => self.view = View::read(&self.doc),
            }
        }
        let outcome = match result {
            Ok(o) => o,
            Err(e) => {
                if changed && self.unsent_from.is_none() {
                    self.unsent_from = Some(before);
                }
                return Err(e);
            }
        };
        self.ids_added = outcome.ids_added;
        self.fallbacks += outcome.fallbacks;
        let from = self.unsent_from.take().unwrap_or(before);
        if !changed && from == self.doc.oplog_vv() {
            return Ok(None);
        }
        let bytes = self
            .doc
            .export(ExportMode::updates(&from))
            .map_err(|e| Error::Internal(e.to_string()))?;
        Ok(Some(bytes))
    }

    /// True when the last [`set_document`](Self::set_document) gave some
    /// block a new id (it had none, or two blocks had the same id). Then
    /// load the ids from [`document`](Self::document) into the editor.
    pub fn ids_added(&self) -> bool {
        self.ids_added
    }

    /// Bytes from someone else (an update or a snapshot). Returns what
    /// changed, so the editor can apply small steps and keep the cursor.
    /// Empty when the bytes held nothing new (or must wait for older ones).
    pub fn import(&mut self, bytes: &[u8]) -> Result<Vec<BlockChange>> {
        self.take_seen();
        let before = self.doc.oplog_vv();
        let doc = &self.doc;
        let run = || match unpack(bytes) {
            Some(parts) => doc.import_batch(&parts.iter().map(|p| p.to_vec()).collect::<Vec<_>>()),
            None => doc.import(bytes),
        };
        match catch_unwind(AssertUnwindSafe(run)) {
            Ok(Ok(_)) => {}
            Ok(Err(e)) => return Err(Error::BadUpdate(e.to_string())),
            Err(_) => {
                // Loro gave up half way. Read what it holds now.
                self.view = View::read(&self.doc);
                return Err(Error::BadUpdate("Loro could not read these bytes".into()));
            }
        }
        if self.doc.oplog_vv() == before {
            return Ok(Vec::new());
        }
        let seen = self.take_seen();
        let new = if seen.unsure {
            View::read(&self.doc)
        } else {
            let mut v = self.view.clone();
            v.refresh(&self.doc, &seen.touched);
            v
        };
        let out = changes::diff(&self.view, &new, &seen.texts());
        self.view = new;
        Ok(out)
    }

    /// The whole document in the editor's shape, with every block id:
    /// `{"document": {"type": "page", "id": …, "children": [...]}}`.
    pub fn document(&self) -> String {
        self.view.to_json()
    }

    /// The whole doc with its history. Save it, or post it for new devices.
    ///
    /// Updates that came early and still wait for older ones are not part of
    /// a Loro snapshot. So when some wait, we pack them in with it (a small
    /// "wren" wrapper that [`import`](Self::import) and
    /// [`from_updates`](Self::from_updates) open). Else it is a plain Loro
    /// snapshot. (An error here would be a Loro bug; we never hand out an
    /// empty snapshot that could be saved over a good one.)
    pub fn snapshot(&self) -> Result<Vec<u8>> {
        let err = |e: loro::LoroEncodeError| Error::Internal(e.to_string());
        let snap = self.doc.export(ExportMode::Snapshot).map_err(err)?;
        match self.doc.export_pending_updates().map_err(err)? {
            None => Ok(snap),
            Some(waiting) => Ok(pack(&[&snap, &waiting])),
        }
    }

    /// What this copy has seen, as bytes (an encoded version vector).
    pub fn version(&self) -> Vec<u8> {
        self.doc.oplog_vv().encode()
    }

    /// Everything this copy has that a copy at `version` has not.
    pub fn updates_since(&self, version: &[u8]) -> Result<Vec<u8>> {
        let vv = VersionVector::decode(version).map_err(|e| Error::BadVersion(e.to_string()))?;
        self.doc
            .export(ExportMode::updates(&vv))
            .map_err(|e| Error::Internal(e.to_string()))
    }

    fn take_seen(&mut self) -> Seen {
        std::mem::take(&mut *self.seen.lock().unwrap_or_else(|p| p.into_inner()))
    }

    /// For tests: how often the style fix needed its fallback. Should be 0.
    #[doc(hidden)]
    pub fn style_fallbacks(&self) -> usize {
        self.fallbacks
    }

    /// For tests: true when our plain copy matches what Loro holds.
    #[doc(hidden)]
    pub fn view_is_fresh(&self) -> bool {
        View::read(&self.doc).to_json() == self.view.to_json()
    }
}

/// What Loro's events told us during one import.
#[derive(Default)]
struct Seen {
    /// Text deltas, by block, in chars.
    texts: Vec<(TreeID, Vec<TextDelta>)>,
    /// Blocks whose fields (or place) changed.
    touched: HashSet<TreeID>,
    /// An event we did not understand: read everything again.
    unsure: bool,
}

impl Seen {
    fn note(&mut self, e: DiffEvent) {
        for ev in e.events {
            // The block an event is about: the tree node on its path.
            let node = ev.path.iter().rev().find_map(|(_, i)| match i {
                Index::Node(t) => Some(*t),
                _ => None,
            });
            match (ev.diff, node) {
                (Diff::Tree(tree), _) => self
                    .touched
                    .extend(tree.diff.iter().map(|item| item.target)),
                (diff, Some(t)) => {
                    self.touched.insert(t);
                    // The text of a block sits at [tree, node, "text"].
                    let is_text =
                        matches!(ev.path.last(), Some((_, Index::Key(k))) if k.as_str() == TEXT);
                    if let (true, Diff::Text(delta)) = (is_text, diff) {
                        self.texts.push((t, delta));
                    }
                }
                // The page map is read again every time anyway.
                (Diff::Map(_), None) if matches!(ev.path.first(), Some((_, Index::Key(k))) if k.as_str() == view::PAGE) =>
                    {}
                _ => self.unsure = true,
            }
        }
    }

    fn texts(self) -> changes::TextDeltas {
        let mut out: changes::TextDeltas = HashMap::new();
        for (t, d) in self.texts {
            out.entry(t).or_default().push(d);
        }
        out
    }
}

/// The start of our wrapper for "a snapshot plus updates that wait".
/// Loro's own bytes start with "loro", so the two never mix up.
const PACK: &[u8; 8] = b"wrendoc1";

/// Puts several Loro blobs in one: the mark, then each blob with its
/// length (8 bytes, little end first) in front.
fn pack(parts: &[&[u8]]) -> Vec<u8> {
    let mut out = PACK.to_vec();
    for p in parts {
        out.extend_from_slice(&(p.len() as u64).to_le_bytes());
        out.extend_from_slice(p);
    }
    out
}

/// The blobs inside a pack. `None` when `bytes` is not a (whole) pack.
fn unpack(bytes: &[u8]) -> Option<Vec<&[u8]>> {
    let mut rest = bytes.strip_prefix(PACK)?;
    let mut parts = Vec::new();
    while !rest.is_empty() {
        let (len, tail) = rest.split_at_checked(8)?;
        let n = usize::try_from(u64::from_le_bytes(len.try_into().ok()?)).ok()?;
        let (part, tail) = tail.split_at_checked(n)?;
        parts.push(part);
        rest = tail;
    }
    Some(parts)
}

/// The list with every pack opened up.
fn open_packs(parts: &[Vec<u8>]) -> Vec<Vec<u8>> {
    let mut out = Vec::with_capacity(parts.len());
    for p in parts {
        match unpack(p) {
            Some(inner) => out.extend(inner.into_iter().map(|x| x.to_vec())),
            None => out.push(p.clone()),
        }
    }
    out
}

/// How each text style grows when someone types at its edge. "After"
/// means typing right after bold text is bold too. Links, code and
/// comments do not grow (that is how appflowy_editor treats them).
fn text_styles() -> StyleConfigMap {
    let mut styles = StyleConfigMap::new();
    for key in [
        "bold",
        "italic",
        "underline",
        "strikethrough",
        "font_color",
        "bg_color",
        "font_family",
        "font_size",
    ] {
        styles.insert(
            key.into(),
            StyleConfig {
                expand: ExpandType::After,
            },
        );
    }
    for key in [
        "href",
        "code",
        "comment",
        "find_bg_color",
        "auto_complete",
        "transparent",
    ] {
        styles.insert(
            key.into(),
            StyleConfig {
                expand: ExpandType::None,
            },
        );
    }
    styles
}

#[cfg(test)]
mod tests {
    use super::*;

    fn is_send<T: Send>() {}

    #[test]
    fn codoc_is_send() {
        is_send::<CoDoc>();
    }

    #[test]
    fn packs_open_again() {
        let p = pack(&[b"loro-a", b"", b"loro-bc"]);
        assert_eq!(
            unpack(&p),
            Some(vec![&b"loro-a"[..], &b""[..], &b"loro-bc"[..]])
        );
        assert_eq!(unpack(b"loro-plain"), None);
        assert_eq!(unpack(&p[..p.len() - 1]), None);
    }
}
