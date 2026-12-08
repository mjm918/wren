//! Text helpers: styles diffs, UTF-16 positions, and text ops for the app.
//!
//! Inside this crate, text positions count chars (Unicode scalar values),
//! because that is what Loro's plain `insert`, `delete` and `mark` use.
//! Only the [`TextOp`]s we hand to the app count UTF-16 units, because Dart
//! strings are UTF-16.

use loro::{LoroText, LoroValue, TextDelta};

use crate::json::{attrs_json, normalize, Attrs, Run};
use crate::TextOp;

/// All the text of some runs, without styles.
pub(crate) fn plain(runs: &[Run]) -> String {
    let mut s = String::with_capacity(runs.iter().map(|r| r.text.len()).sum());
    for r in runs {
        s.push_str(&r.text);
    }
    s
}

/// Turns Loro's delta into runs. Styles with a null value are not styles.
pub(crate) fn runs_of(delta: &[TextDelta]) -> Vec<Run> {
    let runs = delta
        .iter()
        .filter_map(|d| match d {
            TextDelta::Insert { insert, attributes } => Some(Run {
                text: insert.clone(),
                attrs: attributes
                    .iter()
                    .flatten()
                    .filter(|(_, v)| !v.is_null())
                    .map(|(k, v)| (k.clone(), v.clone()))
                    .collect(),
            }),
            _ => None,
        })
        .collect();
    normalize(runs)
}

/// The text of a Loro text container, as runs.
pub(crate) fn read_runs(text: &LoroText) -> Vec<Run> {
    runs_of(&text.to_delta())
}

fn chars(s: &str) -> usize {
    s.chars().count()
}

/// Walks two run lists that hold the same text. Calls `f` for each piece
/// where both sides keep the same styles, with the piece's text and the
/// styles on each side.
fn align(a: &[Run], b: &[Run], mut f: impl FnMut(&str, &Attrs, &Attrs)) {
    let (mut i, mut j) = (0, 0);
    // How many bytes of a[i] and b[j] are used up.
    let (mut ai, mut bj) = (0, 0);
    while i < a.len() && j < b.len() {
        let ra = &a[i].text[ai..];
        let rb = &b[j].text[bj..];
        // Both hold the same text, so the shorter piece is a prefix of the other.
        let n = ra.len().min(rb.len());
        f(&rb[..n], &a[i].attrs, &b[j].attrs);
        ai += n;
        bj += n;
        if ai == a[i].text.len() {
            i += 1;
            ai = 0;
        }
        if bj == b[j].text.len() {
            j += 1;
            bj = 0;
        }
    }
}

/// The keys whose value differs between `a` and `b`, each with the value
/// it should get (`None` means take the style away).
fn changed<'a>(a: &'a Attrs, b: &'a Attrs) -> Vec<(&'a String, Option<&'a LoroValue>)> {
    let mut out = Vec::new();
    for (k, v) in b {
        if a.get(k) != Some(v) {
            out.push((k, Some(v)));
        }
    }
    for k in a.keys() {
        if !b.contains_key(k) {
            out.push((k, None));
        }
    }
    out
}

/// One style change: from char `start` to `end`, set `key` to `value`, or
/// take it away when `value` is `None`.
pub(crate) struct MarkStep {
    pub start: usize,
    pub end: usize,
    pub key: String,
    pub value: Option<LoroValue>,
}

/// The fewest style changes that give `cur` the styles of `want`. Both must
/// hold the same text.
pub(crate) fn mark_steps(cur: &[Run], want: &[Run]) -> Vec<MarkStep> {
    let mut steps: Vec<MarkStep> = Vec::new();
    // Steps that may still grow, by key.
    let mut open: std::collections::BTreeMap<String, MarkStep> = Default::default();
    let mut pos = 0;
    align(cur, want, |piece, a, b| {
        let n = chars(piece);
        let need = changed(a, b);
        // Close steps that do not go on into this piece.
        let keys: Vec<String> = open.keys().cloned().collect();
        for k in keys {
            let goes_on = need
                .iter()
                .any(|(nk, nv)| *nk == &k && open[&k].value.as_ref() == *nv);
            if !goes_on {
                steps.push(open.remove(&k).unwrap());
            }
        }
        for (k, v) in need {
            match open.get_mut(k) {
                Some(step) => step.end = pos + n,
                None => {
                    open.insert(
                        k.clone(),
                        MarkStep {
                            start: pos,
                            end: pos + n,
                            key: k.clone(),
                            value: v.cloned(),
                        },
                    );
                }
            }
        }
        pos += n;
    });
    steps.extend(open.into_values());
    steps
}

// ---------------------------------------------------------------------------
// Text ops for the app (UTF-16)
// ---------------------------------------------------------------------------

fn push_op(ops: &mut Vec<TextOp>, op: TextOp) {
    match (ops.last_mut(), op) {
        (_, TextOp::Retain(0) | TextOp::Delete(0) | TextOp::Format(0, _)) => {}
        (_, TextOp::Insert(s, _)) if s.is_empty() => {}
        (Some(TextOp::Retain(n)), TextOp::Retain(m)) => *n += m,
        (Some(TextOp::Delete(n)), TextOp::Delete(m)) => *n += m,
        (Some(TextOp::Format(n, a)), TextOp::Format(m, b)) if *a == b => *n += m,
        (_, op) => ops.push(op),
    }
}

fn finish(mut ops: Vec<TextOp>) -> Vec<TextOp> {
    while matches!(ops.last(), Some(TextOp::Retain(_))) {
        ops.pop();
    }
    ops
}

/// Turns the text delta Loro gave on import (in chars) into ops for the
/// app (in UTF-16 units). `old` is the text before the change.
pub(crate) fn event_ops(old: &[Run], delta: &[TextDelta]) -> Vec<TextOp> {
    let text = plain(old);
    let mut it = text.chars();
    let mut units = |n: usize| -> usize { it.by_ref().take(n).map(char::len_utf16).sum() };
    let mut ops = Vec::new();
    for d in delta {
        match d {
            TextDelta::Retain { retain, attributes } => {
                let n = units(*retain);
                match attributes {
                    Some(a) if !a.is_empty() => {
                        push_op(&mut ops, TextOp::Format(n, attrs_json(a, true).to_string()))
                    }
                    _ => push_op(&mut ops, TextOp::Retain(n)),
                }
            }
            TextDelta::Insert { insert, attributes } => {
                let a = attrs_json(attributes.iter().flatten(), false).to_string();
                push_op(&mut ops, TextOp::Insert(insert.clone(), a));
            }
            TextDelta::Delete { delete } => push_op(&mut ops, TextOp::Delete(units(*delete))),
        }
    }
    finish(ops)
}

/// Applies a Loro text delta (in chars) to runs. `None` when the delta
/// does not fit the text. We use it to check a delta before we trust it.
pub(crate) fn apply_char_delta(old: &[Run], delta: &[TextDelta]) -> Option<Vec<Run>> {
    // Every char with its styles. Only used on blocks that changed.
    let mut src: Vec<(char, &Attrs)> = Vec::new();
    for r in old {
        src.extend(r.text.chars().map(|c| (c, &r.attrs)));
    }
    let mut at = 0;
    let mut out: Vec<Run> = Vec::new();
    let mut push = |c: char, attrs: Attrs| match out.last_mut() {
        Some(last) if last.attrs == attrs => last.text.push(c),
        _ => out.push(Run {
            text: c.to_string(),
            attrs,
        }),
    };
    for d in delta {
        match d {
            TextDelta::Retain { retain, attributes } => {
                let end = at + retain;
                if end > src.len() {
                    return None;
                }
                for &(c, attrs) in &src[at..end] {
                    let mut attrs = attrs.clone();
                    for (k, v) in attributes.iter().flatten() {
                        if v.is_null() {
                            attrs.remove(k);
                        } else {
                            attrs.insert(k.clone(), v.clone());
                        }
                    }
                    push(c, attrs);
                }
                at = end;
            }
            TextDelta::Insert { insert, attributes } => {
                let attrs: Attrs = attributes
                    .iter()
                    .flatten()
                    .filter(|(_, v)| !v.is_null())
                    .map(|(k, v)| (k.clone(), v.clone()))
                    .collect();
                for c in insert.chars() {
                    push(c, attrs.clone());
                }
            }
            TextDelta::Delete { delete } => {
                at += delete;
                if at > src.len() {
                    return None;
                }
            }
        }
    }
    for &(c, attrs) in &src[at..] {
        push(c, attrs.clone());
    }
    Some(normalize(out))
}

/// A simple diff for when Loro's own delta is missing: keep the same start
/// and end, replace the middle, and fix styles in the kept parts.
pub(crate) fn diff_ops(old: &[Run], new: &[Run]) -> Vec<TextOp> {
    let oc: Vec<char> = plain(old).chars().collect();
    let nc: Vec<char> = plain(new).chars().collect();
    let mut p = 0;
    while p < oc.len() && p < nc.len() && oc[p] == nc[p] {
        p += 1;
    }
    let mut s = 0;
    while s < oc.len() - p && s < nc.len() - p && oc[oc.len() - 1 - s] == nc[nc.len() - 1 - s] {
        s += 1;
    }
    let mut ops = Vec::new();
    format_ops(&mut ops, &slice_runs(old, 0, p), &slice_runs(new, 0, p));
    let gone: usize = oc[p..oc.len() - s].iter().map(|c| c.len_utf16()).sum();
    push_op(&mut ops, TextOp::Delete(gone));
    for r in slice_runs(new, p, nc.len() - s) {
        push_op(
            &mut ops,
            TextOp::Insert(r.text, attrs_json(&r.attrs, false).to_string()),
        );
    }
    format_ops(
        &mut ops,
        &slice_runs(old, oc.len() - s, oc.len()),
        &slice_runs(new, nc.len() - s, nc.len()),
    );
    finish(ops)
}

/// Retain or Format ops that turn the styles of `a` into those of `b`.
/// Both hold the same text.
fn format_ops(ops: &mut Vec<TextOp>, a: &[Run], b: &[Run]) {
    align(a, b, |piece, x, y| {
        let n = piece.encode_utf16().count();
        let need = changed(x, y);
        if need.is_empty() {
            push_op(ops, TextOp::Retain(n));
        } else {
            let null = LoroValue::Null;
            let json = attrs_json(need.into_iter().map(|(k, v)| (k, v.unwrap_or(&null))), true);
            push_op(ops, TextOp::Format(n, json.to_string()));
        }
    });
}

/// The runs between char `start` and char `end`.
pub(crate) fn slice_runs(runs: &[Run], start: usize, end: usize) -> Vec<Run> {
    let mut out = Vec::new();
    let mut at = 0;
    for r in runs {
        let n = chars(&r.text);
        let (from, to) = (start.max(at), end.min(at + n));
        if from < to {
            let text: String = r.text.chars().skip(from - at).take(to - from).collect();
            out.push(Run {
                text,
                attrs: r.attrs.clone(),
            });
        }
        at += n;
        if at >= end {
            break;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(t: &str, bold: bool) -> Run {
        let mut attrs = Attrs::new();
        if bold {
            attrs.insert("bold".into(), true.into());
        }
        Run {
            text: t.into(),
            attrs,
        }
    }

    #[test]
    fn mark_steps_join_neighbours() {
        let cur = vec![run("ab", false), run("cd", false)];
        let want = vec![run("abc", true), run("d", false)];
        let steps = mark_steps(&normalize(cur), &want);
        assert_eq!(steps.len(), 1);
        assert_eq!(
            (steps[0].start, steps[0].end, steps[0].key.as_str()),
            (0, 3, "bold")
        );
    }

    #[test]
    fn diff_ops_count_utf16() {
        let old = vec![run("a👋🏽b", false)];
        let new = vec![run("a👋🏽Xb", false)];
        assert_eq!(
            diff_ops(&old, &new),
            vec![TextOp::Retain(5), TextOp::Insert("X".into(), "{}".into())]
        );
    }
}
