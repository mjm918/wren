//! What changed between two views, as steps the app can apply to its editor.
//!
//! The steps come in this order, and must be applied in this order:
//!
//! 1. `Removed`: only the top block of each gone group. The app removes
//!    the block with all its children.
//! 2. `Inserted` and `Moved`, in reading order (a parent before its
//!    children, a block before the block after it). So when a step names a
//!    `parent` or an `after` block, that block is already in place.
//!    `Inserted` is one block without its children; children that are new
//!    too come as their own `Inserted` steps right after.
//! 3. `Changed` and `Text`, in reading order.
//!
//! A block that was under a removed block in the app, but is still in the
//! doc (someone moved it out at the same time), comes back as `Inserted`,
//! because the app threw it away with its old parent.

use std::collections::{HashMap, HashSet};

use loro::{TextDelta, TreeID};

use crate::edit::longest_increasing;
use crate::json::Run;
use crate::text::{apply_char_delta, diff_ops, event_ops};
use crate::view::View;
use crate::{BlockChange, TextOp};

/// Text deltas Loro gave during one import, by block.
pub(crate) type TextDeltas = HashMap<TreeID, Vec<Vec<TextDelta>>>;

pub(crate) fn diff(old: &View, new: &View, deltas: &TextDeltas) -> Vec<BlockChange> {
    let mut out = Vec::new();

    // 1. What the app must throw away. A block is gone for the app when it
    // left the doc, when its id changed, or when its old parent is gone.
    let mut gone: HashSet<TreeID> = HashSet::new();
    let mut stack: Vec<(TreeID, bool)> = old.roots.iter().rev().map(|t| (*t, false)).collect();
    while let Some((t, parent_gone)) = stack.pop() {
        let o = &old.nodes[&t];
        let left = match new.nodes.get(&t) {
            None => true,
            Some(n) => n.pid != o.pid,
        };
        let is_gone = parent_gone || left;
        if is_gone {
            gone.insert(t);
            if !parent_gone {
                out.push(BlockChange::Removed { id: o.pid.clone() });
            }
        }
        for c in o.children.iter().rev() {
            stack.push((*c, is_gone));
        }
    }

    let fresh = |t: &TreeID| !old.nodes.contains_key(t) || gone.contains(t);
    let pid_of = |t: Option<TreeID>| t.map(|t| new.nodes[&t].pid.clone());

    // 2. Where blocks go, in reading order.
    let mut content = Vec::new();
    if old.page != new.page {
        content.push(BlockChange::Changed {
            id: new.page.id.clone(),
            block: new.page_string(),
        });
    }
    // Walk the new tree in reading order. Each item is a parent and the
    // next child of it still to visit.
    let mut todo: Vec<(Option<TreeID>, usize)> = vec![(None, 0)];
    while let Some((parent, start)) = todo.pop() {
        let kids = new.children_of(parent);
        if start == 0 {
            place_steps(old, new, parent, kids, &fresh, &pid_of, &mut out);
        }
        if start < kids.len() {
            let t = kids[start];
            if !fresh(&t) {
                content_steps(old, new, t, deltas, &mut content);
            }
            // Come back for the next sibling after this block's children.
            todo.push((parent, start + 1));
            todo.push((Some(t), 0));
        }
    }

    out.extend(content);
    out
}

/// `Inserted` and `Moved` steps for the children of one parent.
fn place_steps(
    old: &View,
    new: &View,
    parent: Option<TreeID>,
    kids: &[TreeID],
    fresh: &impl Fn(&TreeID) -> bool,
    pid_of: &impl Fn(Option<TreeID>) -> Option<String>,
    out: &mut Vec<BlockChange>,
) {
    // Blocks that were under this same parent before keep their place if
    // they are still in order. A new parent had no children in the app.
    let parent_fresh = parent.is_some_and(|p| fresh(&p));
    let old_pos: HashMap<TreeID, usize> = if parent_fresh {
        HashMap::new()
    } else {
        old.children_of(parent)
            .iter()
            .enumerate()
            .map(|(i, t)| (*t, i))
            .collect()
    };
    let here: Vec<(usize, usize)> = kids
        .iter()
        .enumerate()
        .filter(|(_, t)| !fresh(t))
        .filter_map(|(i, t)| old_pos.get(t).map(|&p| (i, p)))
        .collect();
    let keep = longest_increasing(&here.iter().map(|x| x.1).collect::<Vec<_>>());
    let stays: HashSet<usize> = here
        .iter()
        .zip(keep)
        .filter(|(_, k)| *k)
        .map(|((i, _), _)| *i)
        .collect();

    let parent_pid = pid_of(parent);
    for (i, t) in kids.iter().enumerate() {
        let after = if i == 0 {
            None
        } else {
            pid_of(Some(kids[i - 1]))
        };
        if fresh(t) {
            out.push(BlockChange::Inserted {
                id: new.nodes[t].pid.clone(),
                parent: parent_pid.clone(),
                after,
                block: new.block_string(*t),
            });
        } else if !stays.contains(&i) {
            out.push(BlockChange::Moved {
                id: new.nodes[t].pid.clone(),
                parent: parent_pid.clone(),
                after,
            });
        }
    }
}

/// `Changed` and `Text` steps for one block the app already has.
fn content_steps(
    old: &View,
    new: &View,
    t: TreeID,
    deltas: &TextDeltas,
    out: &mut Vec<BlockChange>,
) {
    let (o, n) = (&old.nodes[&t].fields, &new.nodes[&t].fields);
    if std::sync::Arc::ptr_eq(o, n) {
        return; // not read again, so not changed
    }
    let pid = &new.nodes[&t].pid;
    let text_came_or_went = o.text.is_some() != n.text.is_some();
    if o.ty != n.ty || o.data != n.data || o.extra != n.extra || text_came_or_went {
        out.push(BlockChange::Changed {
            id: pid.clone(),
            block: new.block_string(t),
        });
    }
    if let (Some(a), Some(b)) = (&o.text, &n.text) {
        if a != b {
            out.push(BlockChange::Text {
                id: pid.clone(),
                ops: text_ops(a, b, deltas.get(&t)),
            });
        }
    }
}

/// Text ops from `a` to `b`. We use Loro's own delta when there is just one
/// and it really turns `a` into `b`; it says exactly where each edit was.
/// Else we fall back to a simple diff.
fn text_ops(a: &[Run], b: &[Run], deltas: Option<&Vec<Vec<TextDelta>>>) -> Vec<TextOp> {
    if let Some([delta]) = deltas.map(|d| d.as_slice()) {
        if apply_char_delta(a, delta).as_deref() == Some(b) {
            return event_ops(a, delta);
        }
    }
    diff_ops(a, b)
}
