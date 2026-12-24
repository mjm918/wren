//! Helpers that turn a doc or a chat message into pieces.
//!
//! A doc is cut by its headings into parts of a sensible size. The model
//! reads only about 128 word pieces at once (80-100 English words), so a
//! part should not be longer than that. Shorter parts also make better
//! search results: the hit points at the right paragraph, not at "this
//! doc".

use std::collections::HashMap;

use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::{
    error::{IndexError, Result},
    index::PART_WORDS,
    text,
    types::{Piece, PieceKind},
};

/// A doc part is filled up to about this many words. A Chinese character
/// counts as one word.
pub const DOC_PIECE_WORDS: usize = PART_WORDS;

/// A message with fewer words than this says little alone ("yes, Friday
/// works"). It gets the message it answers as context.
pub const SHORT_MESSAGE_WORDS: usize = 6;

/// The most words of context a short message gets.
const CONTEXT_WORDS: usize = 30;

/// What stands between the parts of a heading path.
const PATH_SEPARATOR: &str = " › ";

/// A heading we are under: its level and its text.
type Heading = (u8, String);

/// One block of a doc, in reading order.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DocBlock {
    /// Where to jump for this block (the editor's block id). May be empty.
    pub anchor: String,
    /// 0 for normal text. 1 to 6 for a heading of that level.
    pub heading: u8,
    /// The plain text of the block, without styles.
    pub text: String,
}

/// What the pieces of one doc have in common.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DocInfo {
    /// The doc's id. Becomes `source_id`.
    pub doc_id: String,
    /// The doc's title. Becomes `source_title`, and the start of every
    /// heading path.
    pub title: String,
    /// Who last changed the doc, if you know. May be empty.
    pub author_id: String,
    pub author_name: String,
    /// When the doc was last changed, in milliseconds since 1970.
    pub time_ms: i64,
}

/// Cuts a doc into pieces, ready for
/// [`Index::replace_source`](crate::Index::replace_source).
///
/// - A piece never crosses a heading. Its `context` is the heading path,
///   like `Handbook › Leave › Sick leave`, so both word search and the
///   model know what the paragraph is about.
/// - Short blocks under the same heading are put together, long ones are
///   cut at sentence ends, up to about [`DOC_PIECE_WORDS`] words.
/// - A heading with nothing under it becomes a small piece of its own, so
///   it can still be found. A doc with no text at all gives one piece with
///   the title.
/// - **Ids are stable.** An id is made from the doc id and the content of
///   the piece. A part that did not change keeps its id, so it keeps its
///   meaning numbers. Only changed parts are worked on again.
/// - `anchor` is the anchor of the first block in the piece.
pub fn doc_pieces(doc: &DocInfo, blocks: &[DocBlock]) -> Vec<Piece> {
    let mut maker = Maker {
        doc,
        pieces: Vec::new(),
        ids: HashMap::new(),
    };
    // (level, text) of the headings we are under.
    let mut path: Vec<Heading> = Vec::new();
    // Text collected under the current heading.
    let mut body = String::new();
    let mut body_words = 0;
    let mut body_anchor = String::new();
    // True when the current heading has made no piece yet.
    let mut heading_is_bare = false;
    let mut heading_anchor = String::new();

    let context_of = |path: &[Heading]| -> String {
        let mut parts: Vec<&str> = Vec::new();
        if !doc.title.trim().is_empty() {
            parts.push(doc.title.trim());
        }
        parts.extend(path.iter().map(|(_, text)| text.as_str()));
        parts.join(PATH_SEPARATOR)
    };

    for block in blocks {
        let block_text = block.text.trim();
        if block.heading > 0 {
            // Finish what is open under the old heading.
            maker.push(&context_of(&path), &body, &body_anchor);
            body.clear();
            body_words = 0;
            if heading_is_bare {
                maker.push_bare_heading(&path, &context_of, &heading_anchor);
            }
            if block_text.is_empty() {
                heading_is_bare = false;
                continue;
            }
            while path
                .last()
                .is_some_and(|(level, _)| *level >= block.heading)
            {
                path.pop();
            }
            path.push((block.heading, block_text.to_string()));
            heading_is_bare = true;
            heading_anchor = block.anchor.clone();
            continue;
        }
        if block_text.is_empty() {
            continue;
        }
        heading_is_bare = false;
        let context = context_of(&path);
        for part in text::split_parts(block_text, DOC_PIECE_WORDS) {
            let words = text::word_count(&part);
            if body_words > 0 && body_words + words > DOC_PIECE_WORDS {
                maker.push(&context, &body, &body_anchor);
                body.clear();
                body_words = 0;
            }
            if body.is_empty() {
                body_anchor = block.anchor.clone();
            } else {
                body.push('\n');
            }
            body.push_str(&part);
            body_words += words;
        }
    }
    maker.push(&context_of(&path), &body, &body_anchor);
    if heading_is_bare {
        maker.push_bare_heading(&path, &context_of, &heading_anchor);
    }
    if maker.pieces.is_empty() && !doc.title.trim().is_empty() {
        maker.push("", doc.title.trim(), "");
    }
    maker.pieces
}

struct Maker<'a> {
    doc: &'a DocInfo,
    pieces: Vec<Piece>,
    /// How often each id was made, to tell two equal paragraphs apart.
    ids: HashMap<String, usize>,
}

impl Maker<'_> {
    fn push(&mut self, context: &str, body: &str, anchor: &str) {
        let body = body.trim();
        if body.is_empty() {
            return;
        }
        let mut hasher = Sha256::new();
        hasher.update(context.as_bytes());
        hasher.update([0]);
        hasher.update(body.as_bytes());
        let hash = hasher.finalize();
        let short: String = hash[..8].iter().map(|b| format!("{b:02x}")).collect();
        let mut id = format!("{}#{short}", self.doc.doc_id);
        let seen = self.ids.entry(id.clone()).or_insert(0);
        *seen += 1;
        if *seen > 1 {
            id.push_str(&format!("-{seen}"));
        }
        self.pieces.push(Piece {
            id,
            kind: PieceKind::Doc,
            source_id: self.doc.doc_id.clone(),
            source_title: self.doc.title.clone(),
            anchor: anchor.to_string(),
            author_id: self.doc.author_id.clone(),
            author_name: self.doc.author_name.clone(),
            time_ms: self.doc.time_ms,
            text: body.to_string(),
            context: context.to_string(),
        });
    }

    /// A heading with nothing under it: its own text is the piece, the
    /// path above it is the context.
    fn push_bare_heading(
        &mut self,
        path: &[Heading],
        context_of: &dyn Fn(&[Heading]) -> String,
        anchor: &str,
    ) {
        if let Some(((_, heading), above)) = path.split_last() {
            self.push(&context_of(above), heading, anchor);
        }
    }
}

/// Reads the blocks out of the editor's JSON (appflowy_editor, the same
/// JSON `wren_docs::CoDoc::document` gives):
///
/// ```json
/// {"document": {"type": "page", "children": [
///   {"type": "heading", "id": "h1", "data": {"level": 2, "delta": [{"insert": "Leave"}]}},
///   {"type": "paragraph", "id": "p1", "data": {"delta": [{"insert": "14 days a year."}]}}
/// ]}}
/// ```
///
/// Every block with text becomes a [`DocBlock`], children after their
/// parent. A block of type `heading` gets its `level`. The block `id`
/// becomes the anchor. Blocks without text (images, dividers) are skipped.
pub fn blocks_from_editor_json(json: &str) -> Result<Vec<DocBlock>> {
    let value: Value = serde_json::from_str(json)
        .map_err(|e| IndexError::Invalid(format!("the doc is not valid JSON: {e}")))?;
    let root = value.get("document").unwrap_or(&value);
    let mut blocks = Vec::new();
    walk(root, &mut blocks, 0);
    Ok(blocks)
}

fn walk(node: &Value, blocks: &mut Vec<DocBlock>, depth: usize) {
    // A doc nested deeper than this is broken or hostile.
    if depth > 64 {
        return;
    }
    if let Some(delta) = node.pointer("/data/delta").and_then(Value::as_array) {
        let text: String = delta
            .iter()
            .filter_map(|op| op.get("insert").and_then(Value::as_str))
            .collect();
        if !text.trim().is_empty() {
            let is_heading = node.get("type").and_then(Value::as_str) == Some("heading");
            let level = node
                .pointer("/data/level")
                .and_then(Value::as_u64)
                .unwrap_or(1)
                .clamp(1, 6) as u8;
            blocks.push(DocBlock {
                anchor: node
                    .get("id")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_string(),
                heading: if is_heading { level } else { 0 },
                text,
            });
        }
    }
    if let Some(children) = node.get("children").and_then(Value::as_array) {
        for child in children {
            walk(child, blocks, depth + 1);
        }
    }
}

/// The context for a chat message: what to put into [`Piece::context`].
///
/// Most messages need none and get `""`. In our test, adding the message
/// before to every message made search worse: the model then mixes up the
/// two. Only a very short message (fewer than [`SHORT_MESSAGE_WORDS`]
/// words) gets one, because "ok, Friday then" means nothing alone.
///
/// - `replied_to`: the text of the message this one answers, when it is a
///   reply. The best context.
/// - `previous`: the text of the message right before it in the room,
///   when that was a short time ago (the app decides; a few minutes is a
///   good rule). Used when there is no `replied_to`.
pub fn message_context(text: &str, replied_to: Option<&str>, previous: Option<&str>) -> String {
    let words = text::word_count(text);
    if words == 0 || words >= SHORT_MESSAGE_WORDS {
        return String::new();
    }
    let context = replied_to
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .or(previous.map(str::trim).filter(|t| !t.is_empty()));
    match context {
        Some(context) => borrowed(context),
        None => String::new(),
    }
}

/// What a short message keeps of the text it answers: its first
/// [`CONTEXT_WORDS`] words. The index uses the same cut to find that text
/// again when the message it came from is removed or edited.
pub(crate) fn borrowed(text: &str) -> String {
    text::head(text, CONTEXT_WORDS)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn doc() -> DocInfo {
        DocInfo {
            doc_id: "doc1".into(),
            title: "Handbook".into(),
            author_id: "@aina:wren.test".into(),
            author_name: "Aina".into(),
            time_ms: 1_700_000_000_000,
        }
    }

    fn heading(level: u8, text: &str) -> DocBlock {
        DocBlock {
            anchor: format!("h-{text}"),
            heading: level,
            text: text.into(),
        }
    }

    fn para(anchor: &str, text: &str) -> DocBlock {
        DocBlock {
            anchor: anchor.into(),
            heading: 0,
            text: text.into(),
        }
    }

    #[test]
    fn pieces_follow_the_headings() {
        let blocks = vec![
            para("p0", "Welcome to the team."),
            heading(1, "Leave"),
            para("p1", "Everyone gets 14 days a year."),
            heading(2, "Sick leave"),
            para("p2", "Bring a note from the doctor."),
            para("p3", "Tell your lead before 9."),
            heading(1, "Claims"),
            para("p4", "Send receipts by the 25th."),
        ];
        let pieces = doc_pieces(&doc(), &blocks);
        let view: Vec<(&str, &str, &str)> = pieces
            .iter()
            .map(|p| (p.context.as_str(), p.text.as_str(), p.anchor.as_str()))
            .collect();
        assert_eq!(
            view,
            vec![
                ("Handbook", "Welcome to the team.", "p0"),
                ("Handbook › Leave", "Everyone gets 14 days a year.", "p1"),
                (
                    "Handbook › Leave › Sick leave",
                    "Bring a note from the doctor.\nTell your lead before 9.",
                    "p2"
                ),
                ("Handbook › Claims", "Send receipts by the 25th.", "p4"),
            ]
        );
        for piece in &pieces {
            assert_eq!(piece.kind, PieceKind::Doc);
            assert_eq!(piece.source_id, "doc1");
            assert_eq!(piece.source_title, "Handbook");
            assert_eq!(piece.author_name, "Aina");
            assert!(piece.id.starts_with("doc1#"));
        }
    }

    #[test]
    fn long_text_is_cut_into_sensible_sizes() {
        let sentence = "The quick brown fox jumps over the lazy dog near the river bank. ";
        let blocks = vec![heading(1, "Story"), para("p1", &sentence.repeat(40))];
        let pieces = doc_pieces(&doc(), &blocks);
        assert!(pieces.len() >= 6, "{}", pieces.len());
        for piece in &pieces {
            let words = text::word_count(&piece.text);
            assert!(words <= DOC_PIECE_WORDS, "{words}");
            assert!(words >= 13, "{words}");
            assert_eq!(piece.context, "Handbook › Story");
            assert_eq!(piece.anchor, "p1");
        }
        // Nothing is lost.
        let all: usize = pieces.iter().map(|p| text::word_count(&p.text)).sum();
        assert_eq!(all, 13 * 40);
    }

    #[test]
    fn ids_stay_the_same_when_another_part_changes() {
        let before = vec![
            heading(1, "Leave"),
            para("p1", "Everyone gets 14 days a year."),
            heading(1, "Claims"),
            para("p2", "Send receipts by the 25th."),
        ];
        let mut after = before.clone();
        after[1].text = "Everyone gets 16 days a year.".into();
        after.insert(0, para("p0", "New intro."));

        let a = doc_pieces(&doc(), &before);
        let b = doc_pieces(&doc(), &after);
        let claims_a = a.iter().find(|p| p.context.ends_with("Claims")).unwrap();
        let claims_b = b.iter().find(|p| p.context.ends_with("Claims")).unwrap();
        assert_eq!(claims_a.id, claims_b.id);
        let leave_a = a.iter().find(|p| p.context.ends_with("Leave")).unwrap();
        let leave_b = b.iter().find(|p| p.context.ends_with("Leave")).unwrap();
        assert_ne!(leave_a.id, leave_b.id);
        // Making them again gives the same ids.
        assert_eq!(doc_pieces(&doc(), &before), a);
    }

    #[test]
    fn two_equal_paragraphs_get_two_ids() {
        let blocks = vec![
            heading(1, "A"),
            para("p1", "Same words."),
            heading(1, "A"),
            para("p2", "Same words."),
        ];
        let pieces = doc_pieces(&doc(), &blocks);
        assert_eq!(pieces.len(), 2);
        assert_ne!(pieces[0].id, pieces[1].id);
        assert_eq!(pieces[1].id, format!("{}-2", pieces[0].id));
    }

    #[test]
    fn empty_headings_and_empty_docs_can_still_be_found() {
        let blocks = vec![
            heading(1, "Roadmap"),
            heading(2, "Q3"),
            heading(2, "Q4"),
            para("p", "Ship it."),
        ];
        let pieces = doc_pieces(&doc(), &blocks);
        let view: Vec<(&str, &str)> = pieces
            .iter()
            .map(|p| (p.context.as_str(), p.text.as_str()))
            .collect();
        assert_eq!(
            view,
            vec![
                ("Handbook", "Roadmap"),
                ("Handbook › Roadmap", "Q3"),
                ("Handbook › Roadmap › Q4", "Ship it."),
            ]
        );

        let empty = doc_pieces(&doc(), &[]);
        assert_eq!(empty.len(), 1);
        assert_eq!(empty[0].text, "Handbook");
        assert!(doc_pieces(&DocInfo::default(), &[]).is_empty());
    }

    #[test]
    fn editor_json_is_read_into_blocks() {
        let json = r#"{"document": {"type": "page", "id": "root", "children": [
            {"type": "heading", "id": "h1", "data": {"level": 2, "delta": [{"insert": "Leave"}]}},
            {"type": "paragraph", "id": "p1", "data": {"delta": [
                {"insert": "14 days ", "attributes": {"bold": true}}, {"insert": "a year."}]}},
            {"type": "image", "id": "i1", "data": {"url": "x"}},
            {"type": "bulleted_list", "id": "b1", "data": {"delta": [{"insert": "First"}]},
             "children": [{"type": "bulleted_list", "id": "b2", "data": {"delta": [{"insert": "Inner"}]}}]}
        ]}}"#;
        let blocks = blocks_from_editor_json(json).unwrap();
        let view: Vec<(&str, u8, &str)> = blocks
            .iter()
            .map(|b| (b.anchor.as_str(), b.heading, b.text.as_str()))
            .collect();
        assert_eq!(
            view,
            vec![
                ("h1", 2, "Leave"),
                ("p1", 0, "14 days a year."),
                ("b1", 0, "First"),
                ("b2", 0, "Inner"),
            ]
        );
        assert!(matches!(
            blocks_from_editor_json("not json"),
            Err(IndexError::Invalid(_))
        ));
    }

    #[test]
    fn only_short_messages_get_context() {
        assert_eq!(
            message_context("ok, Friday then", Some("When can we ship 2.0?"), None),
            "When can we ship 2.0?"
        );
        assert_eq!(
            message_context("好的", None, Some("周五发布可以吗？")),
            "周五发布可以吗？"
        );
        assert_eq!(
            message_context(
                "We ship version 2.0 on Friday after the last test run.",
                Some("When can we ship 2.0?"),
                None
            ),
            ""
        );
        assert_eq!(message_context("ok", None, None), "");
        assert_eq!(message_context("👍", Some("Ship it?"), None), "");
        // A long message as context is cut.
        let long = "word ".repeat(200);
        let context = message_context("yes", Some(&long), None);
        assert_eq!(text::word_count(&context), CONTEXT_WORDS);
    }
}
