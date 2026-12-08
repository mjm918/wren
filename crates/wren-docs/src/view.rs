//! A plain copy of what the CRDT holds right now.
//!
//! We read it again from Loro after every change, so it is never out of
//! date. Reading 2,000 blocks takes about 2 ms. With it, finding what
//! changed needs no Loro calls, and [`crate::CoDoc::document`] is quick.
//!
//! How a doc is kept in Loro:
//!
//! - map `"page"`: the root block. Keys `id`, `type`, `d:<key>` for each
//!   data key, `x:<key>` for each unknown key.
//! - tree `"blocks"`: one tree node per block, children in order. Each
//!   node's meta map holds `id`, `type`, `d:<key>`, `x:<key>`, and `text`
//!   (a rich text) when the block has a delta.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;

use loro::{
    Container, LoroDoc, LoroMap, LoroText, LoroValue, TreeID, TreeParentId, ValueOrContainer,
};

use crate::json::{into_string, put_block, Run};
use crate::text::read_runs;

pub(crate) const PAGE: &str = "page";
pub(crate) const BLOCKS: &str = "blocks";
pub(crate) const DATA: &str = "d:";
pub(crate) const EXTRA: &str = "x:";
pub(crate) const TEXT: &str = "text";

/// How deep blocks may nest. Real docs stay far below this. With it, our
/// JSON stays well inside serde_json's limit of 128 levels.
pub(crate) const MAX_LEVELS: usize = 32;

/// What one meta map (or the page map) holds.
#[derive(Clone, Debug, Default, PartialEq)]
pub(crate) struct Fields {
    pub id: String,
    pub ty: String,
    pub data: BTreeMap<String, LoroValue>,
    pub extra: BTreeMap<String, LoroValue>,
    /// Some for a block with text.
    pub text: Option<Vec<Run>>,
}

/// One block as the CRDT has it.
#[derive(Clone, Debug)]
pub(crate) struct NodeView {
    /// The id the app sees. Mostly the stored id; see [`View::read`].
    pub pid: String,
    pub parent: Option<TreeID>,
    pub children: Vec<TreeID>,
    /// Shared, so a copy of the view is cheap and a block we did not read
    /// again is the very same value (quick to compare).
    pub fields: Arc<Fields>,
}

#[derive(Clone, Debug, Default)]
pub(crate) struct View {
    pub page: Fields,
    pub roots: Vec<TreeID>,
    pub nodes: HashMap<TreeID, NodeView>,
    /// From the id the app sees to the tree node.
    pub by_pid: HashMap<String, TreeID>,
}

/// A tree node id written as text, like `12@345`. It is unique, and it
/// cannot look like an editor id (those never hold `@`).
pub(crate) fn tree_id_text(t: TreeID) -> String {
    format!("{}@{}", t.counter, t.peer)
}

/// Reads one meta map.
pub(crate) fn read_fields(map: &LoroMap, with_text: bool) -> Fields {
    let mut f = Fields::default();
    map.for_each(|key, v| {
        let value = |v: ValueOrContainer| v.get_deep_value();
        match key {
            "id" => {
                f.id = value(v)
                    .into_string()
                    .map(|s| s.to_string())
                    .unwrap_or_default()
            }
            "type" => {
                f.ty = value(v)
                    .into_string()
                    .map(|s| s.to_string())
                    .unwrap_or_default()
            }
            TEXT if with_text => {
                if let ValueOrContainer::Container(Container::Text(t)) = v {
                    f.text = Some(read_runs(&t));
                }
            }
            k => {
                if let Some(k) = k.strip_prefix(DATA) {
                    f.data.insert(k.to_string(), value(v));
                } else if let Some(k) = k.strip_prefix(EXTRA) {
                    f.extra.insert(k.to_string(), value(v));
                }
            }
        }
    });
    f
}

/// The text container of a block, if it has one.
pub(crate) fn text_of(map: &LoroMap) -> Option<LoroText> {
    match map.get(TEXT) {
        Some(ValueOrContainer::Container(Container::Text(t))) => Some(t),
        _ => None,
    }
}

impl View {
    /// Reads everything from Loro.
    pub(crate) fn read(doc: &LoroDoc) -> View {
        Self::build(doc, HashMap::new(), &HashSet::new(), true)
    }

    /// Reads again only what may have changed: the shape of the tree, the
    /// page, and the blocks in `touched`. Every other block keeps the fields
    /// it had, which saves reading 2,000 texts after one key press.
    pub(crate) fn refresh(&mut self, doc: &LoroDoc, touched: &HashSet<TreeID>) {
        let old = std::mem::take(&mut self.nodes);
        *self = Self::build(doc, old, touched, false);
    }

    fn build(
        doc: &LoroDoc,
        mut old: HashMap<TreeID, NodeView>,
        touched: &HashSet<TreeID>,
        all: bool,
    ) -> View {
        let mut view = View {
            page: read_fields(&doc.get_map(PAGE), false),
            ..View::default()
        };
        let tree = doc.get_tree(BLOCKS);
        // Loro lists the nodes level by level: a parent always comes before
        // its children, and siblings come in order.
        let nodes = tree.get_nodes(false);
        view.nodes.reserve(nodes.len());
        let mut depth: HashMap<TreeID, usize> = HashMap::with_capacity(nodes.len());
        for n in &nodes {
            let parent = match n.parent {
                TreeParentId::Node(p) => Some(p),
                _ => None,
            };
            let level = match parent {
                None => 1,
                Some(p) => match depth.get(&p) {
                    Some(d) => d + 1,
                    None => continue, // under a block we left out
                },
            };
            // Blocks nested deeper than this are left out, so a bad peer
            // cannot make us (or the JSON reader) run out of stack.
            if level > MAX_LEVELS {
                continue;
            }
            depth.insert(n.id, level);
            let kept = if all || touched.contains(&n.id) {
                None
            } else {
                old.remove(&n.id).map(|o| o.fields)
            };
            let fields = match kept {
                Some(f) => f,
                None => Arc::new(match tree.get_meta(n.id) {
                    Ok(meta) => read_fields(&meta, true),
                    Err(_) => Fields::default(),
                }),
            };
            view.nodes.insert(
                n.id,
                NodeView {
                    pid: String::new(),
                    parent,
                    children: Vec::new(),
                    fields,
                },
            );
            match parent {
                Some(p) => view.nodes.get_mut(&p).unwrap().children.push(n.id),
                None => view.roots.push(n.id),
            }
        }
        view.give_pids();
        view
    }

    /// Works out the id the app sees for each block.
    ///
    /// Mostly that is the stored id. Two blocks can end up with the same
    /// stored id: two people made blocks at the same time with the same
    /// random id, or one old doc was loaded on two devices. Then the block
    /// with the smallest tree id keeps the plain id, and each other one gets
    /// `<id>~<tree id>`. Every peer picks the same way, so all agree.
    fn give_pids(&mut self) {
        let mut ids: Vec<TreeID> = self.nodes.keys().copied().collect();
        ids.sort();
        let mut by_pid: HashMap<String, TreeID> = HashMap::with_capacity(ids.len());
        for t in ids {
            let node = self.nodes.get_mut(&t).unwrap();
            let mut pid = if node.fields.id.is_empty() {
                tree_id_text(t)
            } else {
                node.fields.id.clone()
            };
            while by_pid.contains_key(&pid) {
                pid = format!("{pid}~{}", tree_id_text(t));
            }
            by_pid.insert(pid.clone(), t);
            node.pid = pid;
        }
        self.by_pid = by_pid;
    }

    pub(crate) fn children_of(&self, parent: Option<TreeID>) -> &[TreeID] {
        match parent {
            None => &self.roots,
            Some(p) => self
                .nodes
                .get(&p)
                .map(|n| n.children.as_slice())
                .unwrap_or(&[]),
        }
    }

    fn put_node(&self, out: &mut Vec<u8>, t: TreeID) {
        let n = &self.nodes[&t];
        let f = &n.fields;
        let ty = if f.ty.is_empty() { "paragraph" } else { &f.ty };
        put_block(out, ty, &n.pid, &f.data, f.text.as_deref(), &f.extra);
    }

    fn put_page(&self, out: &mut Vec<u8>) {
        let f = &self.page;
        let ty = if f.ty.is_empty() { "page" } else { &f.ty };
        put_block(out, ty, &f.id, &f.data, None, &f.extra);
    }

    /// One block as JSON, without its children.
    pub(crate) fn block_string(&self, t: TreeID) -> String {
        let mut out = Vec::new();
        self.put_node(&mut out, t);
        out.push(b'}');
        into_string(out)
    }

    /// The page block as JSON, without its children.
    pub(crate) fn page_string(&self) -> String {
        let mut out = Vec::new();
        self.put_page(&mut out);
        out.push(b'}');
        into_string(out)
    }

    /// The whole document in the editor's shape.
    pub(crate) fn to_json(&self) -> String {
        let mut out = Vec::with_capacity(64 + self.nodes.len() * 160);
        out.extend_from_slice(b"{\"document\":");
        self.put_page(&mut out);
        self.put_children(&mut out, &self.roots);
        out.extend_from_slice(b"}}");
        into_string(out)
    }

    /// Writes `,"children":[...]` when there are any. Depth is at most
    /// MAX_LEVELS, so this recursion is safe.
    fn put_children(&self, out: &mut Vec<u8>, ids: &[TreeID]) {
        if ids.is_empty() {
            return;
        }
        out.extend_from_slice(b",\"children\":[");
        for (i, &t) in ids.iter().enumerate() {
            if i > 0 {
                out.push(b',');
            }
            self.put_node(out, t);
            self.put_children(out, &self.nodes[&t].children);
            out.push(b'}');
        }
        out.push(b']');
    }
}
