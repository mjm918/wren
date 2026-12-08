//! Reading the editor's JSON, and writing it back.
//!
//! The editor (appflowy_editor) gives a tree like this:
//!
//! ```json
//! {"document": {"type": "page", "id": "r00t01", "children": [
//!   {"type": "paragraph", "id": "a1b2c3",
//!    "data": {"delta": [{"insert": "Hi ", "attributes": {"bold": true}}, {"insert": "there"}]}}
//! ]}}
//! ```
//!
//! A block with `data.delta` holds text. Everything else in `data` is kept
//! as plain JSON values. Keys we do not know, on the block itself, are kept
//! too.

use std::collections::BTreeMap;

use loro::LoroValue;
use serde_json::{Map, Number, Value};

use crate::error::{Error, Result};

/// Text styles of a piece of text, like `bold: true` or `href: "…"`.
pub(crate) type Attrs = BTreeMap<String, LoroValue>;

/// A piece of text where every char has the same styles.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Run {
    pub text: String,
    pub attrs: Attrs,
}

/// One block as the editor gave it.
#[derive(Clone, Debug)]
pub(crate) struct InBlock {
    /// The block id. `None` when it had none (or an empty one).
    pub id: Option<String>,
    pub ty: String,
    /// Everything in `data` but the text.
    pub data: BTreeMap<String, LoroValue>,
    /// The text, when `data.delta` is a list.
    pub text: Option<Vec<Run>>,
    /// Keys on the block we do not know (not type, id, data or children).
    pub extra: BTreeMap<String, LoroValue>,
    pub children: Vec<InBlock>,
}

/// Values sent by other people can be nested very deep. We never go
/// deeper than this when we turn them into JSON, so we cannot run out of
/// stack, and the app can always hand the JSON back to us. Real block data
/// is never close to this.
const MAX_DEPTH: usize = 32;

// ---------------------------------------------------------------------------
// Reading
// ---------------------------------------------------------------------------

/// Reads the whole document. Returns the page block (the root).
pub(crate) fn parse_document(json: &str) -> Result<InBlock> {
    let fixed = fix_lone_surrogates(json);
    let value: Value = serde_json::from_str(&fixed).map_err(|e| Error::BadJson(e.to_string()))?;
    let Value::Object(mut top) = value else {
        return Err(Error::BadJson("the document is not a JSON object".into()));
    };
    // Normally the page sits under "document". A bare page is fine too.
    let root = match top.remove("document") {
        Some(v) => v,
        None if top.contains_key("type") => Value::Object(top),
        None => return Err(Error::BadJson("there is no \"document\" key".into())),
    };
    parse_block(root, true)
}

fn parse_block(value: Value, is_root: bool) -> Result<InBlock> {
    let Value::Object(map) = value else {
        return Err(Error::BadJson("a block is not a JSON object".into()));
    };
    let mut id = None;
    let mut ty = None;
    let mut data = BTreeMap::new();
    let mut text = None;
    let mut extra = BTreeMap::new();
    let mut children = Vec::new();
    for (key, v) in map {
        match key.as_str() {
            "id" => match v {
                Value::String(s) if !s.is_empty() => id = Some(s),
                Value::String(_) | Value::Null => {}
                // An id that is not a string: keep it as an unknown key.
                other => {
                    extra.insert(key, to_loro(&other));
                }
            },
            "type" => match v {
                Value::String(s) => ty = Some(s),
                _ => return Err(Error::BadJson("a block type is not a string".into())),
            },
            "data" => match v {
                Value::Object(d) => {
                    for (k, dv) in d {
                        // The page's own delta (it never has one) stays plain data.
                        if k == "delta" && !is_root {
                            if let Value::Array(ops) = &dv {
                                text = Some(parse_delta(ops));
                                continue;
                            }
                        }
                        data.insert(k, to_loro(&dv));
                    }
                }
                Value::Null => {}
                _ => return Err(Error::BadJson("block data is not a JSON object".into())),
            },
            "children" => match v {
                Value::Array(kids) => {
                    for kid in kids {
                        children.push(parse_block(kid, false)?);
                    }
                }
                Value::Null => {}
                _ => return Err(Error::BadJson("block children are not a list".into())),
            },
            _ => {
                extra.insert(key, to_loro(&v));
            }
        }
    }
    let Some(ty) = ty else {
        return Err(Error::BadJson("a block has no type".into()));
    };
    Ok(InBlock {
        id,
        ty,
        data,
        text,
        extra,
        children,
    })
}

/// Blocks may nest only [`MAX_LEVELS`](crate::view::MAX_LEVELS) deep.
/// Deeper blocks are pulled up to that level, in reading order, so what we
/// store is what we can show.
pub(crate) fn limit_depth(root: &mut InBlock) {
    limit_list(&mut root.children, 1);
}

fn limit_list(list: &mut Vec<InBlock>, level: usize) {
    if level < crate::view::MAX_LEVELS {
        for b in list.iter_mut() {
            limit_list(&mut b.children, level + 1);
        }
        return;
    }
    if list.iter().all(|b| b.children.is_empty()) {
        return;
    }
    fn pull(kids: Vec<InBlock>, out: &mut Vec<InBlock>) {
        for mut k in kids {
            let grand = std::mem::take(&mut k.children);
            out.push(k);
            pull(grand, out);
        }
    }
    let old = std::mem::take(list);
    pull(old, list);
}

/// Reads a delta: a list of `{"insert": "…", "attributes": {…}}`.
/// Anything that is not a text insert is dropped (the editor does the same).
fn parse_delta(ops: &[Value]) -> Vec<Run> {
    let mut runs = Vec::new();
    for op in ops {
        let Some(Value::String(s)) = op.get("insert") else {
            continue;
        };
        let mut attrs = Attrs::new();
        if let Some(Value::Object(a)) = op.get("attributes") {
            for (k, v) in a {
                // A null style means "no style".
                if !v.is_null() {
                    attrs.insert(k.clone(), to_loro(v));
                }
            }
        }
        runs.push(Run {
            text: s.clone(),
            attrs,
        });
    }
    normalize(runs)
}

/// Joins pieces with the same styles and drops empty ones, so two deltas
/// with the same text and styles always look the same.
pub(crate) fn normalize(runs: Vec<Run>) -> Vec<Run> {
    let mut out: Vec<Run> = Vec::with_capacity(runs.len());
    for run in runs {
        if run.text.is_empty() {
            continue;
        }
        match out.last_mut() {
            Some(last) if last.attrs == run.attrs => last.text.push_str(&run.text),
            _ => out.push(run),
        }
    }
    out
}

/// Dart strings can hold half of an emoji (a lone surrogate). Dart writes
/// it as `\udXXX`, which is not valid JSON for serde. We swap each lone
/// half for U+FFFD, the "unknown char" sign. It is one UTF-16 unit, like
/// the half it replaces, so positions do not move.
fn fix_lone_surrogates(json: &str) -> std::borrow::Cow<'_, str> {
    if !json.contains("\\u") {
        return json.into();
    }
    let bytes = json.as_bytes();
    let hex = |at: usize| -> Option<u16> {
        let s = json.get(at..at + 4)?;
        u16::from_str_radix(s, 16).ok()
    };
    // Is there a `\uXXXX` escape at `at`? Returns its value.
    let escape = |at: usize| -> Option<u16> {
        if bytes.get(at) == Some(&b'\\') && bytes.get(at + 1) == Some(&b'u') {
            hex(at + 2)
        } else {
            None
        }
    };
    let mut out: Option<String> = None;
    let mut copied = 0; // bytes of `json` already copied to `out`
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] != b'\\' {
            i += 1;
            continue;
        }
        let Some(unit) = escape(i) else {
            // Some other escape, like \" or \\. Skip both chars.
            i += 2;
            continue;
        };
        let high = (0xD800..0xDC00).contains(&unit);
        let low = (0xDC00..0xE000).contains(&unit);
        if high {
            if let Some(next) = escape(i + 6) {
                if (0xDC00..0xE000).contains(&next) {
                    i += 12; // a good pair
                    continue;
                }
            }
        }
        if high || low {
            let out = out.get_or_insert_with(|| String::with_capacity(json.len()));
            out.push_str(&json[copied..i]);
            out.push_str("\\ufffd");
            copied = i + 6;
        }
        i += 6;
    }
    match out {
        Some(mut out) => {
            out.push_str(&json[copied..]);
            out.into()
        }
        None => json.into(),
    }
}

// ---------------------------------------------------------------------------
// Values
// ---------------------------------------------------------------------------

/// JSON value to Loro value. Whole numbers stay whole, so `1` comes back as
/// `1` and `1.0` comes back as `1.0`.
pub(crate) fn to_loro(v: &Value) -> LoroValue {
    match v {
        Value::Null => LoroValue::Null,
        Value::Bool(b) => LoroValue::Bool(*b),
        Value::Number(n) => match n.as_i64() {
            Some(i) => LoroValue::I64(i),
            None => LoroValue::Double(n.as_f64().unwrap_or(0.0)),
        },
        Value::String(s) => LoroValue::String(s.as_str().into()),
        Value::Array(a) => LoroValue::List(a.iter().map(to_loro).collect::<Vec<_>>().into()),
        Value::Object(o) => {
            let map: loro::LoroMapValue = o
                .iter()
                .map(|(k, v)| (k.clone(), to_loro(v)))
                .collect::<std::collections::HashMap<_, _>>()
                .into();
            LoroValue::Map(map)
        }
    }
}

/// Loro value to JSON value. Map keys come out sorted, so every peer
/// writes the same text for the same value.
pub(crate) fn to_json(v: &LoroValue) -> Value {
    to_json_at(v, 0)
}

fn to_json_at(v: &LoroValue, depth: usize) -> Value {
    if depth > MAX_DEPTH {
        return Value::Null;
    }
    match v {
        LoroValue::Null | LoroValue::Container(_) => Value::Null,
        LoroValue::Bool(b) => Value::Bool(*b),
        LoroValue::Double(d) => Number::from_f64(*d)
            .map(Value::Number)
            .unwrap_or(Value::Null),
        LoroValue::I64(i) => Value::Number((*i).into()),
        LoroValue::String(s) => Value::String(s.to_string()),
        LoroValue::Binary(b) => {
            Value::Array(b.iter().map(|x| Value::Number((*x).into())).collect())
        }
        LoroValue::List(l) => Value::Array(l.iter().map(|x| to_json_at(x, depth + 1)).collect()),
        LoroValue::Map(m) => {
            let sorted: BTreeMap<&String, &LoroValue> = m.iter().collect();
            let mut out = Map::new();
            for (k, x) in sorted {
                out.insert(k.clone(), to_json_at(x, depth + 1));
            }
            Value::Object(out)
        }
    }
}

/// Styles as a JSON object. With `keep_null`, a null means "take this
/// style away"; without it, nulls are dropped.
pub(crate) fn attrs_json<'a>(
    attrs: impl IntoIterator<Item = (&'a String, &'a LoroValue)>,
    keep_null: bool,
) -> Value {
    let sorted: BTreeMap<&String, &LoroValue> = attrs.into_iter().collect();
    let mut out = Map::new();
    for (k, v) in sorted {
        if keep_null || !v.is_null() {
            out.insert(k.clone(), to_json(v));
        }
    }
    Value::Object(out)
}

// ---------------------------------------------------------------------------
// Writing
//
// We write JSON straight into a byte buffer. Building a serde_json tree for
// a 2,000-block doc first would be several times slower.
// ---------------------------------------------------------------------------

/// Block keys the editor uses itself. An unknown key with one of these
/// names (only a bad peer could make one) is not written, so it can never
/// hide the real one.
const RESERVED: [&str; 4] = ["type", "id", "data", "children"];

fn put_str(out: &mut Vec<u8>, s: &str) {
    // Writing a str into a Vec cannot fail.
    let _ = serde_json::to_writer(&mut *out, s);
}

fn put_value(out: &mut Vec<u8>, v: &LoroValue) {
    let _ = serde_json::to_writer(&mut *out, &to_json(v));
}

/// A delta in the editor's shape: `[{"insert": "…", "attributes": {…}}, …]`.
fn put_delta(out: &mut Vec<u8>, runs: &[Run]) {
    out.push(b'[');
    for (i, r) in runs.iter().enumerate() {
        if i > 0 {
            out.push(b',');
        }
        out.extend_from_slice(b"{\"insert\":");
        put_str(out, &r.text);
        if !r.attrs.is_empty() {
            out.extend_from_slice(b",\"attributes\":{");
            for (j, (k, v)) in r.attrs.iter().enumerate() {
                if j > 0 {
                    out.push(b',');
                }
                put_str(out, k);
                out.push(b':');
                put_value(out, v);
            }
            out.push(b'}');
        }
        out.push(b'}');
    }
    out.push(b']');
}

/// Writes one block, without its children and without the closing `}`,
/// so the caller can add `"children"`. Key order: type, id, data (delta
/// first), then unknown keys, each group sorted.
pub(crate) fn put_block(
    out: &mut Vec<u8>,
    ty: &str,
    id: &str,
    data: &BTreeMap<String, LoroValue>,
    text: Option<&[Run]>,
    extra: &BTreeMap<String, LoroValue>,
) {
    out.extend_from_slice(b"{\"type\":");
    put_str(out, ty);
    // Only a brand-new page has no id yet.
    if !id.is_empty() {
        out.extend_from_slice(b",\"id\":");
        put_str(out, id);
    }
    if !data.is_empty() || text.is_some() {
        out.extend_from_slice(b",\"data\":{");
        let mut first = true;
        if let Some(runs) = text {
            out.extend_from_slice(b"\"delta\":");
            put_delta(out, runs);
            first = false;
        }
        for (k, v) in data {
            if text.is_some() && k == "delta" {
                continue;
            }
            if !first {
                out.push(b',');
            }
            first = false;
            put_str(out, k);
            out.push(b':');
            put_value(out, v);
        }
        out.push(b'}');
    }
    for (k, v) in extra {
        if RESERVED.contains(&k.as_str()) {
            continue;
        }
        out.push(b',');
        put_str(out, k);
        out.push(b':');
        put_value(out, v);
    }
}

/// The bytes we wrote, as a string. They are always valid UTF-8.
pub(crate) fn into_string(out: Vec<u8>) -> String {
    String::from_utf8(out).unwrap_or_else(|e| String::from_utf8_lossy(e.as_bytes()).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Test JSON with `|` standing for a backslash.
    fn esc(s: &str) -> String {
        s.replace('|', "\\")
    }

    #[test]
    fn lone_halves_become_the_unknown_sign() {
        let good = esc(r#"{"a":"|ud83d|udc4b ok ||ud83d"}"#);
        assert_eq!(fix_lone_surrogates(&good), good.as_str());
        let bad = esc(r#"{"a":"x|ud83dy|udc4bz"}"#);
        assert_eq!(
            fix_lone_surrogates(&bad),
            esc(r#"{"a":"x|ufffdy|ufffdz"}"#).as_str()
        );
        let v: Value = serde_json::from_str(&fix_lone_surrogates(&bad)).unwrap();
        assert_eq!(v["a"], "x\u{fffd}y\u{fffd}z");
    }

    #[test]
    fn numbers_keep_their_kind() {
        let v: Value = serde_json::from_str(r#"[1, 1.0, -3, 2.5, 18446744073709551615]"#).unwrap();
        let back = to_json(&to_loro(&v));
        assert_eq!(back.to_string(), "[1,1.0,-3,2.5,1.8446744073709552e+19]");
    }
}
