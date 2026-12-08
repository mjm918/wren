//! A local edit: compare the app's JSON with the CRDT and write the
//! difference as Loro operations.
//!
//! Blocks are matched by id. Then, level by level from the top:
//!
//! 1. Put each block under the right parent, in the right order. Blocks
//!    that are already in order stay put (we keep the longest run of them
//!    that is in order), so one new block makes one "create", not a
//!    "move" for every block after it.
//! 2. Bring type, data and text up to date. Text goes char by char
//!    (Loro's `update`, a Myers diff), then styles are fixed with the
//!    fewest marks. So two people typing in one paragraph both keep their
//!    words.
//!
//! Last, blocks that are not in the JSON any more are deleted.

use std::collections::{BTreeSet, HashMap, HashSet};

use loro::{LoroDoc, LoroMap, LoroText, LoroTree, LoroValue, TreeID, TreeParentId, UpdateOptions};

use crate::error::{Error, Result};
use crate::json::{InBlock, Run};
use crate::text::{mark_steps, plain, read_runs};
use crate::view::{text_of, tree_id_text, Fields, View, BLOCKS, DATA, EXTRA, PAGE, TEXT};

/// What a local edit found out, besides the operations it wrote.
#[derive(Default)]
pub(crate) struct Outcome {
    /// Some block got a new id (it had none, or its id was used twice).
    pub ids_added: bool,
    /// How many times the style fix did not come out right at first and
    /// we had to redo all styles of a block. Should stay 0; tests check it.
    pub fallbacks: usize,
    /// Blocks we made or whose fields we wrote. Only these must be read
    /// again from Loro.
    pub touched: HashSet<TreeID>,
}

struct Edit<'a> {
    doc: &'a LoroDoc,
    tree: LoroTree,
    view: &'a View,
    /// Children lists as they are in Loro right now, for each parent we
    /// touched. Kept in step with every create and move we make.
    lists: HashMap<Option<TreeID>, Vec<TreeID>>,
    /// Blocks we gave a new parent (or made).
    new_parent: HashMap<TreeID, Option<TreeID>>,
    /// Ids seen in the JSON so far.
    seen: HashSet<String>,
    /// Tree nodes the JSON still has.
    kept: HashSet<TreeID>,
    out: Outcome,
}

/// Writes the difference between `root` (the app's page block) and `view`
/// (what Loro holds) into `doc`. The caller commits.
pub(crate) fn apply(doc: &LoroDoc, view: &View, root: &InBlock) -> Result<Outcome> {
    let mut e = Edit {
        doc,
        tree: doc.get_tree(BLOCKS),
        view,
        lists: HashMap::new(),
        new_parent: HashMap::new(),
        seen: HashSet::new(),
        kept: HashSet::new(),
        out: Outcome::default(),
    };
    e.page(root)?;
    e.place(None, &root.children)?;
    e.delete_rest()?;
    Ok(e.out)
}

fn parent_id(p: Option<TreeID>) -> TreeParentId {
    match p {
        Some(t) => TreeParentId::Node(t),
        None => TreeParentId::Root,
    }
}

/// Marks which items of `seq` are in a longest increasing run (not
/// always next to each other). Those items can stay where they are.
pub(crate) fn longest_increasing(seq: &[usize]) -> Vec<bool> {
    let mut tails: Vec<usize> = Vec::new(); // index into seq of the best tail for each length
    let mut prev = vec![usize::MAX; seq.len()];
    for (i, &x) in seq.iter().enumerate() {
        let k = tails.partition_point(|&t| seq[t] < x);
        if k > 0 {
            prev[i] = tails[k - 1];
        }
        if k == tails.len() {
            tails.push(i);
        } else {
            tails[k] = i;
        }
    }
    let mut keep = vec![false; seq.len()];
    let mut at = tails.last().copied().unwrap_or(usize::MAX);
    while at != usize::MAX {
        keep[at] = true;
        at = prev[at];
    }
    keep
}

impl Edit<'_> {
    fn parent_of(&self, t: TreeID) -> Option<TreeID> {
        match self.new_parent.get(&t) {
            Some(p) => *p,
            None => self.view.nodes.get(&t).and_then(|n| n.parent),
        }
    }

    fn take_list(&mut self, p: Option<TreeID>) -> Vec<TreeID> {
        match self.lists.remove(&p) {
            Some(l) => l,
            None => self.view.children_of(p).to_vec(),
        }
    }

    fn list_mut(&mut self, p: Option<TreeID>) -> &mut Vec<TreeID> {
        let view = self.view;
        self.lists
            .entry(p)
            .or_insert_with(|| view.children_of(p).to_vec())
    }

    /// Finds the tree node for a block of the JSON. Returns the node (if the
    /// block is not new) and the id to store (if the block is new and its
    /// id can be used).
    fn claim(&mut self, block: &InBlock) -> (Option<TreeID>, Option<String>) {
        match &block.id {
            Some(id) if self.seen.insert(id.clone()) => match self.view.by_pid.get(id) {
                Some(&t) => {
                    self.kept.insert(t);
                    (Some(t), None)
                }
                None => (None, Some(id.clone())),
            },
            // No id, or the second block with this id: it is a new block
            // and gets an id made from its tree node.
            _ => {
                self.out.ids_added = true;
                (None, None)
            }
        }
    }

    /// The page block: id, type and data in the "page" map.
    fn page(&mut self, root: &InBlock) -> Result<()> {
        let map = self.doc.get_map(PAGE);
        let old = &self.view.page;
        let id = match &root.id {
            Some(id) => id.clone(),
            None => {
                self.out.ids_added = true;
                if old.id.is_empty() {
                    format!("page@{}", self.doc.peer_id())
                } else {
                    old.id.clone()
                }
            }
        };
        if old.id != id {
            map.insert("id", id)?;
        }
        if old.ty != root.ty {
            map.insert("type", root.ty.as_str())?;
        }
        sync_map(&map, DATA, &old.data, &root.data)?;
        sync_map(&map, EXTRA, &old.extra, &root.extra)?;
        Ok(())
    }

    /// Puts `kids` under `parent`, in order, then does the same one level down.
    fn place(&mut self, parent: Option<TreeID>, kids: &[InBlock]) -> Result<()> {
        let targets: Vec<(Option<TreeID>, Option<String>)> =
            kids.iter().map(|k| self.claim(k)).collect();
        let mut list = self.take_list(parent);

        // Which blocks already sit under this parent in the right order.
        let pos: HashMap<TreeID, usize> = list.iter().enumerate().map(|(i, t)| (*t, i)).collect();
        let here: Vec<(usize, usize)> = targets
            .iter()
            .enumerate()
            .filter_map(|(i, (t, _))| t.and_then(|t| pos.get(&t).map(|&p| (i, p))))
            .collect();
        let keep = longest_increasing(&here.iter().map(|x| x.1).collect::<Vec<_>>());
        let stays: HashSet<usize> = here
            .iter()
            .zip(keep)
            .filter(|(_, k)| *k)
            .map(|((i, _), _)| *i)
            .collect();

        // Walk the kids in order. `cursor` is where the next kid must go.
        let mut cursor = 0;
        let mut placed = Vec::with_capacity(kids.len());
        for (i, kid) in kids.iter().enumerate() {
            let (target, new_id) = &targets[i];
            let t = match *target {
                Some(t) if stays.contains(&i) => {
                    // It is after the cursor: everything that stays is in order.
                    let k = cursor
                        + list[cursor..]
                            .iter()
                            .position(|x| *x == t)
                            .ok_or_else(|| Error::Internal("lost a block while placing".into()))?;
                    cursor = k + 1;
                    t
                }
                Some(t) => {
                    let from = self.parent_of(t);
                    if from == parent {
                        if let Some(k) = list.iter().position(|x| *x == t) {
                            list.remove(k);
                            if k < cursor {
                                cursor -= 1;
                            }
                        }
                    } else {
                        let old = self.list_mut(from);
                        if let Some(k) = old.iter().position(|x| *x == t) {
                            old.remove(k);
                        }
                    }
                    // For a move inside the same parent, Loro counts the
                    // index without the moved node, as we do here.
                    self.tree.mov_to(t, parent_id(parent), cursor)?;
                    list.insert(cursor, t);
                    cursor += 1;
                    self.new_parent.insert(t, parent);
                    t
                }
                None => {
                    let t = self.tree.create_at(parent_id(parent), cursor)?;
                    list.insert(cursor, t);
                    cursor += 1;
                    self.new_parent.insert(t, parent);
                    t
                }
            };
            self.fill(t, kid, target.is_none(), new_id.clone())?;
            placed.push(t);
        }
        self.lists.insert(parent, list);
        for (kid, t) in kids.iter().zip(placed) {
            if !kid.children.is_empty() || !self.view.children_of(Some(t)).is_empty() {
                self.place(Some(t), &kid.children)?;
            }
        }
        Ok(())
    }

    /// Deletes the blocks the JSON does not have any more. Only the top one
    /// of a gone group is deleted; its children go with it.
    fn delete_rest(&mut self) -> Result<()> {
        let mut gone: Vec<TreeID> = Vec::new();
        for t in self.view.nodes.keys() {
            if self.kept.contains(t) {
                continue;
            }
            let top = match self.parent_of(*t) {
                None => true,
                Some(p) => self.kept.contains(&p),
            };
            if top {
                gone.push(*t);
            }
        }
        gone.sort();
        for t in gone {
            self.tree.delete(t)?;
        }
        Ok(())
    }

    /// Brings one block's id, type, data and text up to date.
    fn fill(
        &mut self,
        t: TreeID,
        block: &InBlock,
        is_new: bool,
        new_id: Option<String>,
    ) -> Result<()> {
        let empty = Fields::default();
        let old = if is_new {
            &empty
        } else {
            &self.view.nodes[&t].fields
        };
        let same = !is_new
            && old.ty == block.ty
            && old.data == block.data
            && old.extra == block.extra
            && old.text == block.text;
        if same {
            return Ok(());
        }
        self.out.touched.insert(t);
        let meta = self.tree.get_meta(t)?;
        if is_new {
            meta.insert("id", new_id.unwrap_or_else(|| tree_id_text(t)))?;
        }
        if is_new || old.ty != block.ty {
            meta.insert("type", block.ty.as_str())?;
        }
        sync_map(&meta, DATA, &old.data, &block.data)?;
        sync_map(&meta, EXTRA, &old.extra, &block.extra)?;
        match (&old.text, &block.text) {
            (None, None) => {}
            (Some(_), None) => meta.delete(TEXT)?,
            (None, Some(want)) => {
                let text = if is_new {
                    meta.insert_container(TEXT, LoroText::new())?
                } else {
                    mergeable_text(&meta)?
                };
                let cur = read_runs(&text);
                self.sync_text(&text, &cur, want)?;
            }
            (Some(cur), Some(want)) => {
                if cur != want {
                    let text = text_of(&meta)
                        .ok_or_else(|| Error::Internal("a block lost its text".into()))?;
                    self.sync_text(&text, cur, want)?;
                }
            }
        }
        Ok(())
    }

    /// Makes `text` hold `want`. `cur` is what it holds now.
    fn sync_text(&mut self, text: &LoroText, cur: &[Run], want: &[Run]) -> Result<()> {
        let want_plain = plain(want);
        let fresh;
        let cur = if plain(cur) != want_plain {
            text.update(&want_plain, UpdateOptions::default())
                .map_err(|e| Error::Internal(format!("text update failed: {e:?}")))?;
            fresh = read_runs(text);
            &fresh[..]
        } else {
            cur
        };
        if cur != want {
            for step in mark_steps(cur, want) {
                match step.value {
                    Some(v) => text.mark(step.start..step.end, &step.key, v)?,
                    None => text.unmark(step.start..step.end, &step.key)?,
                }
            }
        }
        let got = read_runs(text);
        if got == want {
            return Ok(());
        }
        // Should not happen. Take every style away and put them back.
        self.out.fallbacks += 1;
        let len = text.len_unicode();
        let keys: BTreeSet<&String> = got.iter().flat_map(|r| r.attrs.keys()).collect();
        for k in keys {
            text.unmark(0..len, k)?;
        }
        let mut at = 0;
        for r in want {
            let n = r.text.chars().count();
            for (k, v) in &r.attrs {
                text.mark(at..at + n, k, v.clone())?;
            }
            at += n;
        }
        if read_runs(text) != want {
            return Err(Error::Internal("the text did not come out right".into()));
        }
        Ok(())
    }
}

/// The text of a block that had none. A "mergeable" text has an id made
/// from the block and the key, so if two people give the block text at the
/// same time, they get the same text and nothing is lost.
fn mergeable_text(meta: &LoroMap) -> Result<LoroText> {
    match meta.ensure_mergeable_text(TEXT) {
        Ok(t) => Ok(t),
        Err(_) => {
            // Something else sits under the key. Clear it and try again.
            meta.delete(TEXT)?;
            Ok(meta.ensure_mergeable_text(TEXT)?)
        }
    }
}

/// Makes the `prefix` keys of `map` hold `new`. `old` is what they hold now.
fn sync_map(
    map: &LoroMap,
    prefix: &str,
    old: &std::collections::BTreeMap<String, LoroValue>,
    new: &std::collections::BTreeMap<String, LoroValue>,
) -> Result<()> {
    for (k, v) in new {
        if old.get(k) != Some(v) {
            map.insert(&format!("{prefix}{k}"), v.clone())?;
        }
    }
    for k in old.keys() {
        if !new.contains_key(k) {
            map.delete(&format!("{prefix}{k}"))?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::longest_increasing;

    #[test]
    fn longest_increasing_run() {
        assert_eq!(longest_increasing(&[0, 1, 2]), vec![true, true, true]);
        assert_eq!(longest_increasing(&[2, 0, 1]), vec![false, true, true]);
        assert_eq!(
            longest_increasing(&[1, 0]).iter().filter(|x| **x).count(),
            1
        );
        assert!(longest_increasing(&[]).is_empty());
    }
}
