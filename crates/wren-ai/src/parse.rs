//! Turns model output into clean data.
//!
//! Models are messy: code fences, a friendly sentence before the JSON, a
//! trailing comma, a "thinking" block. Every parser here first tries the
//! strict way and then falls back to something simpler, so a feature never
//! fails just because the output was a bit off.

use serde_json::Value;

use crate::types::{MeetingNotes, TaskDraft, Translation};

/// Longest reply suggestion we keep, in characters.
const MAX_REPLY_CHARS: usize = 160;
/// Longest task title we keep, in characters.
const MAX_TITLE_CHARS: usize = 200;

// ---------------------------------------------------------------------------
// Bullet points
// ---------------------------------------------------------------------------

/// Turns a finished "catch up" text into clean bullet strings.
///
/// Bullet marks, numbering and bold stars are removed. A line that only
/// introduces the list ("Here is the summary:") is dropped. A line without a
/// bullet that follows a bullet is taken as the rest of that bullet. If the
/// text has no bullets at all, each line becomes a point.
pub fn parse_points(text: &str) -> Vec<String> {
    let text = strip_thinking(text);
    let lines: Vec<&str> = text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with("```"))
        .collect();
    let has_bullets = lines.iter().any(|l| strip_bullet(l).is_some());

    let mut points: Vec<String> = Vec::new();
    for line in lines {
        match strip_bullet(line) {
            Some(body) => points.push(body.to_string()),
            None if has_bullets => {
                // Before the first bullet it is an intro or a heading; after
                // one it is the rest of a wrapped bullet.
                if let Some(last) = points.last_mut() {
                    if !line.ends_with(':') && !line.starts_with('#') {
                        last.push(' ');
                        last.push_str(line);
                    }
                }
            }
            None => {
                if !(line.ends_with(':') || line.starts_with('#')) {
                    points.push(line.to_string());
                }
            }
        }
    }

    let mut clean: Vec<String> = Vec::new();
    for point in points {
        let point = tidy(&point);
        if !point.is_empty() && !clean.iter().any(|c| c.eq_ignore_ascii_case(&point)) {
            clean.push(point);
        }
    }
    clean
}

/// If the line starts with a bullet mark or a number, gives the text after it.
fn strip_bullet(line: &str) -> Option<&str> {
    let line = line.trim_start();
    for mark in ["- ", "* ", "• ", "– ", "— ", "· ", "‣ ", "+ "] {
        if let Some(rest) = line.strip_prefix(mark) {
            return Some(rest.trim());
        }
        // A bullet mark with nothing after it is an empty bullet.
        if line.trim_end() == mark.trim_end() {
            return Some("");
        }
    }
    // "1." "2)" "(3)" "10:"
    let open = line.strip_prefix('(').unwrap_or(line);
    let digits = open.chars().take_while(|c| c.is_ascii_digit()).count();
    if (1..=3).contains(&digits) {
        let rest = &open[digits..];
        for mark in [". ", ") ", ": ", ".\t", ")\t"] {
            if let Some(rest) = rest.strip_prefix(mark) {
                return Some(rest.trim());
            }
        }
    }
    None
}

/// Removes markdown decoration and outer quotes from one short text.
fn tidy(text: &str) -> String {
    let mut text = text.trim().to_string();
    for mark in ["**", "__", "`"] {
        text = text.replace(mark, "");
    }
    let text = text.trim();
    strip_quotes(text).trim().to_string()
}

fn strip_quotes(text: &str) -> &str {
    const PAIRS: [(char, char); 6] = [
        ('"', '"'),
        ('\'', '\''),
        ('“', '”'),
        ('‘', '’'),
        ('«', '»'),
        ('`', '`'),
    ];
    let text = text.trim().trim_end_matches(',').trim();
    for (open, close) in PAIRS {
        if text.len() >= open.len_utf8() + close.len_utf8()
            && text.starts_with(open)
            && text.ends_with(close)
        {
            let inner = &text[open.len_utf8()..text.len() - close.len_utf8()];
            if !inner.contains(open) && !inner.contains(close) {
                return inner;
            }
        }
    }
    text
}

// ---------------------------------------------------------------------------
// JSON in messy text
// ---------------------------------------------------------------------------

/// Drops `<think>...</think>` blocks that some local models print.
pub(crate) fn strip_thinking(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    loop {
        let Some(start) = find_ignore_case(rest, "<think>") else {
            out.push_str(rest);
            break;
        };
        out.push_str(&rest[..start]);
        let after = &rest[start + "<think>".len()..];
        match find_ignore_case(after, "</think>") {
            Some(end) => rest = &after[end + "</think>".len()..],
            // Never closed: the whole rest is thinking.
            None => break,
        }
    }
    out.trim().to_string()
}

/// The same clean-up for an answer that arrives piece by piece.
///
/// Only a thinking block at the very start of the answer is hidden. That is
/// where reasoning models put it, and it means a `<think>` written later as
/// normal text is never eaten. Tags may be cut anywhere between pieces.
#[derive(Default)]
pub(crate) struct ThinkFilter {
    state: ThinkState,
    /// Text we cannot judge yet (it may be the start of a tag).
    held: String,
}

#[derive(Default, PartialEq)]
enum ThinkState {
    /// Nothing but white space so far: a thinking block may still open.
    #[default]
    Start,
    /// Inside the thinking block: everything is dropped.
    Thinking,
    /// The block just closed: drop the blank lines that follow it.
    AfterThinking,
    /// Normal answer text: everything passes.
    Answer,
}

const THINK_OPEN: &str = "<think>";
const THINK_CLOSE: &str = "</think>";

impl ThinkFilter {
    /// Takes the next piece and gives back the part that may be shown.
    pub(crate) fn push(&mut self, piece: &str) -> String {
        if self.state == ThinkState::Answer {
            return piece.to_string();
        }
        self.held.push_str(piece);
        loop {
            match self.state {
                ThinkState::Start => {
                    let text = self.held.trim_start();
                    let lower = text.to_ascii_lowercase();
                    if lower.starts_with(THINK_OPEN) {
                        self.held = text[THINK_OPEN.len()..].to_string();
                        self.state = ThinkState::Thinking;
                    } else if THINK_OPEN.starts_with(lower.as_str()) {
                        // Empty, or the first letters of the tag: wait.
                        return String::new();
                    } else {
                        self.state = ThinkState::Answer;
                        return std::mem::take(&mut self.held);
                    }
                }
                ThinkState::Thinking => {
                    match find_ignore_case(&self.held, THINK_CLOSE) {
                        Some(end) => {
                            self.held = self.held[end + THINK_CLOSE.len()..].to_string();
                            self.state = ThinkState::AfterThinking;
                        }
                        None => {
                            // Keep only a tail that may be the start of the
                            // closing tag.
                            let keep = partial_tag_tail(&self.held, THINK_CLOSE);
                            self.held = self.held[self.held.len() - keep..].to_string();
                            return String::new();
                        }
                    }
                }
                ThinkState::AfterThinking => {
                    let text = self.held.trim_start();
                    if text.is_empty() {
                        self.held.clear();
                        return String::new();
                    }
                    self.state = ThinkState::Answer;
                    let text = text.to_string();
                    self.held.clear();
                    return text;
                }
                ThinkState::Answer => return std::mem::take(&mut self.held),
            }
        }
    }

    /// Call when the answer is over. Gives back text that was held because
    /// it looked like the start of a tag but was not one.
    pub(crate) fn finish(&mut self) -> String {
        let held = std::mem::take(&mut self.held);
        match self.state {
            ThinkState::Start => held,
            _ => String::new(),
        }
    }
}

/// Length of the longest end of `text` that is a start of `tag`.
fn partial_tag_tail(text: &str, tag: &str) -> usize {
    let lower = text.to_ascii_lowercase();
    (1..tag.len())
        .rev()
        .find(|&n| lower.ends_with(&tag[..n]))
        .unwrap_or(0)
}

fn find_ignore_case(haystack: &str, needle: &str) -> Option<usize> {
    haystack
        .to_ascii_lowercase()
        .find(&needle.to_ascii_lowercase())
}

/// Finds JSON in model output: strict first, then inside code fences or
/// prose, then repaired (trailing commas, single quotes, cut-off ends).
pub(crate) fn find_json(text: &str) -> Option<Value> {
    let text = strip_thinking(text);
    let text = text.trim();
    if let Ok(value) = serde_json::from_str::<Value>(text) {
        if value.is_object() || value.is_array() {
            return Some(value);
        }
    }
    let mut candidates: Vec<&str> = Vec::new();
    if let Some(inner) = inside_code_fence(text) {
        candidates.push(inner);
    }
    if let Some(span) = bracket_span(text) {
        candidates.push(span);
    }
    for candidate in &candidates {
        if let Ok(value) = serde_json::from_str::<Value>(candidate) {
            return Some(value);
        }
    }
    for candidate in &candidates {
        if let Ok(fixed) = jsonrepair_rs::jsonrepair(candidate) {
            if let Ok(value) = serde_json::from_str::<Value>(&fixed) {
                if value.is_object() || value.is_array() {
                    return Some(value);
                }
            }
        }
    }
    None
}

/// The body of the first ``` code fence, if there is one.
fn inside_code_fence(text: &str) -> Option<&str> {
    let start = text.find("```")?;
    let after = &text[start + 3..];
    // Skip the language tag ("json") on the opening line.
    let body_start = after.find('\n').map(|i| i + 1).unwrap_or(0);
    let body = &after[body_start..];
    let body = match body.find("```") {
        Some(end) => &body[..end],
        None => body,
    };
    let body = body.trim();
    (!body.is_empty()).then_some(body)
}

/// From the first `{` or `[` to the last matching closer.
fn bracket_span(text: &str) -> Option<&str> {
    let start = text.find(['{', '['])?;
    let close = if text[start..].starts_with('{') {
        '}'
    } else {
        ']'
    };
    match text.rfind(close) {
        Some(end) if end > start => Some(&text[start..=end]),
        // No closer at all: the answer was cut off. Let the repair step try.
        _ => Some(&text[start..]),
    }
}

fn text_field(value: &Value, keys: &[&str]) -> Option<String> {
    keys.iter().find_map(|key| {
        let field = value.get(key)?;
        let text = match field {
            Value::String(text) => text.trim().to_string(),
            Value::Number(number) => number.to_string(),
            _ => return None,
        };
        let lower = text.to_ascii_lowercase();
        let empty = text.is_empty()
            || matches!(
                lower.as_str(),
                "null" | "none" | "n/a" | "na" | "unknown" | "unassigned" | "-" | "tbd"
            );
        (!empty).then_some(text)
    })
}

fn list_field<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a Vec<Value>> {
    keys.iter()
        .find_map(|key| value.get(key).and_then(Value::as_array))
}

// ---------------------------------------------------------------------------
// Smart replies
// ---------------------------------------------------------------------------

/// Reply suggestions from model output: JSON first, lines as a fallback.
/// Quotes and numbering are removed, doubles are dropped, long ones are cut.
pub(crate) fn parse_replies(text: &str, count: usize) -> Vec<String> {
    let mut raw: Vec<String> = Vec::new();
    if let Some(value) = find_json(text) {
        let items = match &value {
            Value::Array(items) => Some(items),
            Value::Object(_) => list_field(
                &value,
                &["replies", "suggestions", "responses", "options", "answers"],
            ),
            _ => None,
        };
        for item in items.into_iter().flatten() {
            match item {
                Value::String(reply) => raw.push(reply.clone()),
                Value::Object(_) => {
                    if let Some(reply) = text_field(item, &["text", "reply", "message", "content"])
                    {
                        raw.push(reply);
                    }
                }
                _ => {}
            }
        }
    }
    if raw.is_empty() {
        let cleaned = strip_thinking(text);
        let lines: Vec<&str> = cleaned
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty() && !l.starts_with("```"))
            .filter(|l| !matches!(*l, "[" | "]" | "{" | "}"))
            .collect();
        let has_bullets = lines.iter().any(|l| strip_bullet(l).is_some());
        for line in lines {
            match strip_bullet(line) {
                Some(body) => raw.push(body.to_string()),
                // With a bullet list, other lines are intros ("Here are...").
                None if has_bullets => {}
                None if line.ends_with(':') => {}
                None => raw.push(line.to_string()),
            }
        }
    }

    let mut replies: Vec<String> = Vec::new();
    for reply in raw {
        let reply = tidy(&reply.split_whitespace().collect::<Vec<_>>().join(" "));
        if reply.is_empty() {
            continue;
        }
        let reply = shorten(&reply, MAX_REPLY_CHARS);
        if !replies
            .iter()
            .any(|r| r.to_lowercase() == reply.to_lowercase())
        {
            replies.push(reply);
        }
        if replies.len() >= count {
            break;
        }
    }
    replies
}

/// Cuts a text to `limit` characters, at a word edge when there is one.
fn shorten(text: &str, limit: usize) -> String {
    if text.chars().count() <= limit {
        return text.to_string();
    }
    let cut: String = text.chars().take(limit).collect();
    let cut = match cut.rfind(' ') {
        Some(space) if space > limit / 2 => &cut[..space],
        _ => cut.as_str(),
    };
    format!("{}…", cut.trim_end_matches([',', ';', ':', ' ']))
}

// ---------------------------------------------------------------------------
// Tasks
// ---------------------------------------------------------------------------

/// Task drafts from model output: JSON first, bullet lines as a fallback.
pub(crate) fn parse_tasks(text: &str) -> Vec<TaskDraft> {
    let mut tasks = Vec::new();
    if let Some(value) = find_json(text) {
        let items = match &value {
            Value::Array(items) => Some(items),
            Value::Object(_) => list_field(&value, &["tasks", "action_items", "items", "todos"]),
            _ => None,
        };
        match items {
            Some(items) => tasks.extend(items.iter().filter_map(task_from_value)),
            // A single task object instead of a list.
            None => tasks.extend(task_from_value(&value)),
        }
    }
    if tasks.is_empty() {
        // No usable JSON: take a bullet list ("- [ ] Send the report").
        let cleaned = strip_thinking(text);
        for line in cleaned.lines() {
            if let Some(body) = strip_bullet(line.trim()) {
                let body = body
                    .trim_start_matches("[ ]")
                    .trim_start_matches("[x]")
                    .trim_start_matches("[X]")
                    .trim();
                tasks.extend(task_from_value(&Value::String(body.to_string())));
            }
        }
    }
    let mut unique: Vec<TaskDraft> = Vec::new();
    for task in tasks {
        if !unique
            .iter()
            .any(|t| t.title.to_lowercase() == task.title.to_lowercase())
        {
            unique.push(task);
        }
    }
    unique
}

fn task_from_value(value: &Value) -> Option<TaskDraft> {
    let (title, assignee, due, quote) = match value {
        Value::String(title) => (Some(title.clone()), None, None, None),
        Value::Object(_) => (
            text_field(
                value,
                &["title", "task", "name", "action", "description", "text"],
            ),
            text_field(
                value,
                &["assignee", "owner", "assigned_to", "who", "person"],
            ),
            text_field(value, &["due", "due_date", "deadline", "date", "when"]),
            text_field(value, &["quote", "source_quote", "source", "evidence"]),
        ),
        _ => return None,
    };
    let title = shorten(&tidy(&title?), MAX_TITLE_CHARS);
    if title.is_empty() {
        return None;
    }
    Some(TaskDraft {
        title,
        assignee: assignee.map(|a| tidy(&a)).filter(|a| !a.is_empty()),
        due: due.and_then(|d| iso_date(&d)),
        source_quote: quote
            .map(|q| strip_quotes(&q).to_string())
            .filter(|q| !q.is_empty()),
    })
}

/// Keeps a due date only when it really is an ISO date (`2026-12-31`,
/// optionally followed by a time). "Friday" or "soon" give `None`.
pub(crate) fn iso_date(text: &str) -> Option<String> {
    let text = text.trim();
    let bytes = text.as_bytes();
    if bytes.len() < 10 {
        return None;
    }
    let shape_ok = bytes[..10].iter().enumerate().all(|(i, b)| match i {
        4 | 7 => *b == b'-',
        _ => b.is_ascii_digit(),
    });
    if !shape_ok {
        return None;
    }
    let month: u32 = text[5..7].parse().ok()?;
    let day: u32 = text[8..10].parse().ok()?;
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }
    // After the date only a time may follow ("T15:00", " 15:00:00Z").
    let rest = &text[10..];
    let rest_ok = rest.is_empty()
        || (rest.starts_with(['T', 't', ' '])
            && rest[1..]
                .chars()
                .all(|c| c.is_ascii_digit() || matches!(c, ':' | '.' | '+' | '-' | 'Z' | 'z'))
            && rest.len() > 1);
    Some(if rest_ok {
        text.to_string()
    } else {
        text[..10].to_string()
    })
}

// ---------------------------------------------------------------------------
// Meeting notes
// ---------------------------------------------------------------------------

/// Meeting notes from model output: JSON first, headed sections as a fallback.
pub(crate) fn parse_meeting_notes(text: &str) -> MeetingNotes {
    if let Some(value) = find_json(text).filter(Value::is_object) {
        let decisions = list_field(&value, &["decisions", "decision", "agreements"])
            .map(|items| {
                items
                    .iter()
                    .filter_map(|item| match item {
                        Value::String(text) => Some(text.clone()),
                        Value::Object(_) => text_field(item, &["text", "decision", "title"]),
                        _ => None,
                    })
                    .map(|d| tidy(&d))
                    .filter(|d| !d.is_empty())
                    .collect()
            })
            .unwrap_or_default();
        let action_items = list_field(
            &value,
            &["action_items", "actions", "tasks", "todos", "next_steps"],
        )
        .map(|items| items.iter().filter_map(task_from_value).collect())
        .unwrap_or_default();
        let summary = text_field(&value, &["summary", "overview", "recap"]).unwrap_or_default();
        let notes = MeetingNotes {
            summary,
            decisions,
            action_items,
        };
        if !notes.summary.is_empty()
            || !notes.decisions.is_empty()
            || !notes.action_items.is_empty()
        {
            return notes;
        }
    }
    notes_from_sections(&strip_thinking(text))
}

/// Reads notes written as plain text with headings such as "Summary",
/// "Decisions" and "Action items".
fn notes_from_sections(text: &str) -> MeetingNotes {
    #[derive(PartialEq)]
    enum Section {
        Summary,
        Decisions,
        Actions,
    }
    let mut section = Section::Summary;
    let mut summary: Vec<String> = Vec::new();
    let mut notes = MeetingNotes::default();

    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with("```") {
            continue;
        }
        let bullet = strip_bullet(line);
        let plain = tidy(line.trim_start_matches('#'));
        let lower = plain.to_ascii_lowercase();
        let looks_like_heading = bullet.is_none()
            && plain.chars().count() <= 40
            && (line.starts_with('#') || line.starts_with("**") || lower.ends_with(':'))
            || matches!(
                lower.trim_end_matches(':'),
                "summary" | "decisions" | "action items" | "actions" | "next steps" | "tasks"
            );
        if looks_like_heading {
            if lower.contains("decision") || lower.contains("agreed") {
                section = Section::Decisions;
                continue;
            }
            if lower.contains("action")
                || lower.contains("task")
                || lower.contains("next step")
                || lower.contains("to-do")
                || lower.contains("todo")
            {
                section = Section::Actions;
                continue;
            }
            if lower.contains("summary") || lower.contains("overview") || lower.contains("recap") {
                section = Section::Summary;
                continue;
            }
        }
        let body = tidy(bullet.unwrap_or(line));
        if body.is_empty() {
            continue;
        }
        match section {
            Section::Summary => {
                // "Summary: we talked about..." on one line.
                let body = match body.split_once(':') {
                    Some((head, rest)) if head.eq_ignore_ascii_case("summary") => {
                        rest.trim().to_string()
                    }
                    _ => body,
                };
                if !body.is_empty() {
                    summary.push(body);
                }
            }
            Section::Decisions => notes.decisions.push(body),
            Section::Actions => notes
                .action_items
                .extend(task_from_value(&Value::String(body))),
        }
    }
    notes.summary = summary.join(" ");
    notes
}

// ---------------------------------------------------------------------------
// Translation
// ---------------------------------------------------------------------------

/// Reads a translation answer.
///
/// The prompt asks for a `Language: ...` line, a `---` line, then the
/// translation. Models that answer with JSON, or with only the translation,
/// are understood too.
pub(crate) fn parse_translation(output: &str) -> Translation {
    let cleaned = strip_thinking(output);
    let cleaned = cleaned.trim();

    if cleaned.starts_with('{') || cleaned.starts_with("```") {
        if let Some(value) = find_json(cleaned).filter(Value::is_object) {
            if let Some(text) = text_field(&value, &["text", "translation", "translated"]) {
                return Translation {
                    text,
                    detected_language: text_field(
                        &value,
                        &["language", "detected_language", "source_language"],
                    ),
                };
            }
        }
    }

    let mut lines = cleaned.lines();
    let first = lines.next().unwrap_or_default().trim();
    let label = first.split_once(':').filter(|(head, _)| {
        let head = tidy(head).to_ascii_lowercase();
        matches!(
            head.as_str(),
            "language" | "detected language" | "source language" | "from"
        )
    });
    let Some((_, language)) = label else {
        return Translation {
            text: strip_text_label(cleaned).to_string(),
            detected_language: None,
        };
    };
    let language = tidy(language);
    let rest: Vec<&str> = lines.collect();
    let mut start = 0;
    while start < rest.len() {
        let line = rest[start].trim();
        if line.is_empty() || line.chars().all(|c| c == '-') {
            start += 1;
        } else {
            break;
        }
    }
    let text = rest[start..].join("\n");
    Translation {
        text: strip_text_label(text.trim()).to_string(),
        detected_language: (!language.is_empty()).then_some(language),
    }
}

/// Drops a leading "Text:" or "Translation:" label.
fn strip_text_label(text: &str) -> &str {
    for label in ["translation:", "text:"] {
        if text.len() >= label.len()
            && text.is_char_boundary(label.len())
            && text[..label.len()].eq_ignore_ascii_case(label)
        {
            return text[label.len()..].trim();
        }
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    fn filter_pieces(pieces: &[&str]) -> String {
        let mut filter = ThinkFilter::default();
        let mut out = String::new();
        for piece in pieces {
            out.push_str(&filter.push(piece));
        }
        out.push_str(&filter.finish());
        out
    }

    #[test]
    fn think_filter_hides_a_leading_thinking_block() {
        let text =
            "<think>\nThe user wants a list.\n</think>\n\n- First point\n- Second <b>point</b>";
        let expected = "- First point\n- Second <b>point</b>";
        assert_eq!(filter_pieces(&[text]), expected);
        // The same answer cut at every possible place, and one char at a time.
        for cut in 1..text.len() {
            if text.is_char_boundary(cut) {
                assert_eq!(
                    filter_pieces(&[&text[..cut], &text[cut..]]),
                    expected,
                    "cut at {cut}"
                );
            }
        }
        let chars: Vec<String> = text.chars().map(String::from).collect();
        let refs: Vec<&str> = chars.iter().map(String::as_str).collect();
        assert_eq!(filter_pieces(&refs), expected);
        assert_eq!(filter_pieces(&["  \n<THINK>x</Think>Answer"]), "Answer");
    }

    #[test]
    fn think_filter_leaves_normal_answers_alone() {
        for text in [
            "Just an answer.",
            "  leading space stays",
            "<b>bold</b> start",
            "<thinking about it> is not the tag",
            "<th",
            "<",
            "",
            "Later text may say <think>this</think> and it stays.",
            "a < b and <think> is a tag",
        ] {
            assert_eq!(filter_pieces(&[text]), text, "{text:?}");
            let chars: Vec<String> = text.chars().map(String::from).collect();
            let refs: Vec<&str> = chars.iter().map(String::as_str).collect();
            assert_eq!(filter_pieces(&refs), text, "{text:?} one char at a time");
        }
    }

    #[test]
    fn think_filter_drops_thinking_that_never_ends() {
        assert_eq!(
            filter_pieces(&["<think>still going", " and going </thi"]),
            ""
        );
        assert_eq!(filter_pieces(&["<think></think>"]), "");
        assert_eq!(filter_pieces(&["<think>a</think>", "  ", "\n", "ok"]), "ok");
    }

    #[test]
    fn points_from_clean_bullets() {
        let text = "- Ship on Friday.\n- **Ana** owns the docs.\n- Budget is fine.";
        assert_eq!(
            parse_points(text),
            vec!["Ship on Friday.", "Ana owns the docs.", "Budget is fine."]
        );
    }

    #[test]
    fn points_from_messy_output() {
        let text = "<think>let me see</think>\nHere is the catch up:\n\n1. Ship on Friday.\n2) \"Ana owns the docs.\"\n   and the changelog\n• Budget is fine.\n* Budget is fine.\n";
        assert_eq!(
            parse_points(text),
            vec![
                "Ship on Friday.",
                "\"Ana owns the docs.\" and the changelog",
                "Budget is fine."
            ]
        );
    }

    #[test]
    fn points_without_any_bullets() {
        let text = "Summary:\nShip on Friday.\nAna owns the docs.";
        assert_eq!(
            parse_points(text),
            vec!["Ship on Friday.", "Ana owns the docs."]
        );
        assert!(parse_points("  \n ").is_empty());
    }

    #[test]
    fn json_is_found_in_messy_text() {
        assert_eq!(find_json("[1, 2]").unwrap(), serde_json::json!([1, 2]));
        let fenced = "Sure! Here you go:\n```json\n{\"a\": 1}\n```\nHope it helps.";
        assert_eq!(find_json(fenced).unwrap(), serde_json::json!({"a": 1}));
        let prose = "The tasks are: [{\"title\": \"x\"}] as asked.";
        assert_eq!(
            find_json(prose).unwrap(),
            serde_json::json!([{"title": "x"}])
        );
        let trailing = "{\"a\": [1, 2,], \"b\": 'c',}";
        assert_eq!(
            find_json(trailing).unwrap(),
            serde_json::json!({"a": [1, 2], "b": "c"})
        );
        let cut_off = "[\"one\", \"two";
        assert_eq!(
            find_json(cut_off).unwrap(),
            serde_json::json!(["one", "two"])
        );
        let thinking = "<think>{\"no\": 1}</think>{\"yes\": 2}";
        assert_eq!(find_json(thinking).unwrap(), serde_json::json!({"yes": 2}));
        assert!(find_json("no json here").is_none());
    }

    #[test]
    fn replies_from_strict_json() {
        let replies = parse_replies(r#"["Sounds good!", "Give me 10 minutes."]"#, 3);
        assert_eq!(replies, vec!["Sounds good!", "Give me 10 minutes."]);
    }

    #[test]
    fn replies_from_messy_output() {
        let fenced =
            "Here are some replies:\n```json\n[\"On it!\", \"On it!\", \"  Will do.  \",]\n```";
        assert_eq!(parse_replies(fenced, 3), vec!["On it!", "Will do."]);

        let object = r#"{"replies": [{"text": "Yes"}, {"reply": "No"}, 5]}"#;
        assert_eq!(parse_replies(object, 3), vec!["Yes", "No"]);

        let lines =
            "Here are 3 options:\n1. \"Sounds good!\"\n2. 'Let me check.'\n3. “Thanks!”\n4. Extra";
        assert_eq!(
            parse_replies(lines, 3),
            vec!["Sounds good!", "Let me check.", "Thanks!"]
        );

        let plain = "Sounds good!\nLet me check.";
        assert_eq!(
            parse_replies(plain, 3),
            vec!["Sounds good!", "Let me check."]
        );
        assert!(parse_replies("", 3).is_empty());
    }

    #[test]
    fn long_replies_are_cut() {
        let long = format!("[\"{}\"]", "word ".repeat(100));
        let replies = parse_replies(&long, 3);
        assert_eq!(replies.len(), 1);
        assert!(replies[0].chars().count() <= MAX_REPLY_CHARS + 1);
        assert!(replies[0].ends_with('…'));
    }

    #[test]
    fn tasks_from_json_and_fallbacks() {
        let json = r#"[{"title": "Send the report", "assignee": "Ana", "due": "2026-12-11", "quote": "I'll send the report by Friday"},
                       {"title": "Book a room", "assignee": null, "due": "Friday", "quote": ""}]"#;
        let tasks = parse_tasks(json);
        assert_eq!(tasks.len(), 2);
        assert_eq!(tasks[0].title, "Send the report");
        assert_eq!(tasks[0].assignee.as_deref(), Some("Ana"));
        assert_eq!(tasks[0].due.as_deref(), Some("2026-12-11"));
        assert_eq!(
            tasks[0].source_quote.as_deref(),
            Some("I'll send the report by Friday")
        );
        assert_eq!(tasks[1].assignee, None);
        assert_eq!(tasks[1].due, None);
        assert_eq!(tasks[1].source_quote, None);

        let wrapped = "Sure:\n```\n{\"tasks\": [{\"task\": \"Fix login\", \"owner\": \"none\", \"deadline\": \"2026-01-05T09:00\"},]}\n```";
        let tasks = parse_tasks(wrapped);
        assert_eq!(tasks.len(), 1);
        assert_eq!(tasks[0].title, "Fix login");
        assert_eq!(tasks[0].assignee, None);
        assert_eq!(tasks[0].due.as_deref(), Some("2026-01-05T09:00"));

        let bullets = "Tasks I found:\n- [ ] Send the report\n- Book a room\n- Book a room";
        let tasks = parse_tasks(bullets);
        assert_eq!(tasks.len(), 2);
        assert_eq!(tasks[0].title, "Send the report");

        assert!(parse_tasks("[]").is_empty());
        assert!(parse_tasks("There are no tasks in this chat.").is_empty());
    }

    #[test]
    fn iso_dates_only() {
        assert_eq!(iso_date("2026-12-31").as_deref(), Some("2026-12-31"));
        assert_eq!(
            iso_date("2026-12-31T15:00:00Z").as_deref(),
            Some("2026-12-31T15:00:00Z")
        );
        assert_eq!(
            iso_date("2026-12-31 (Thursday)").as_deref(),
            Some("2026-12-31")
        );
        assert_eq!(iso_date("2026-13-01"), None);
        assert_eq!(iso_date("next Friday"), None);
        assert_eq!(iso_date("31/12/2026"), None);
    }

    #[test]
    fn notes_from_json_and_from_sections() {
        let json = "```json\n{\"summary\": \"We planned the launch.\", \"decisions\": [\"Launch on Monday\",], \"action_items\": [{\"title\": \"Write the post\", \"assignee\": \"Sam\", \"due\": null}]}\n```";
        let notes = parse_meeting_notes(json);
        assert_eq!(notes.summary, "We planned the launch.");
        assert_eq!(notes.decisions, vec!["Launch on Monday"]);
        assert_eq!(notes.action_items.len(), 1);
        assert_eq!(notes.action_items[0].assignee.as_deref(), Some("Sam"));

        let sections = "## Summary\nWe planned the launch.\nIt went well.\n\n**Decisions:**\n- Launch on Monday\n\n### Action items\n1. Write the post\n2. Tell sales\n";
        let notes = parse_meeting_notes(sections);
        assert_eq!(notes.summary, "We planned the launch. It went well.");
        assert_eq!(notes.decisions, vec!["Launch on Monday"]);
        assert_eq!(notes.action_items.len(), 2);
        assert_eq!(notes.action_items[1].title, "Tell sales");

        let prose = "We planned the launch and nothing else.";
        let notes = parse_meeting_notes(prose);
        assert_eq!(notes.summary, prose);
        assert!(notes.decisions.is_empty());
    }

    #[test]
    fn translation_shapes() {
        let t = parse_translation("Language: French\n---\nHello, how are you?\n\nSee you soon.");
        assert_eq!(t.detected_language.as_deref(), Some("French"));
        assert_eq!(t.text, "Hello, how are you?\n\nSee you soon.");

        let t = parse_translation("**Language:** German\n\nGood morning");
        assert_eq!(t.detected_language.as_deref(), Some("German"));
        assert_eq!(t.text, "Good morning");

        let t = parse_translation("Good morning");
        assert_eq!(t.detected_language, None);
        assert_eq!(t.text, "Good morning");

        let t = parse_translation("{\"language\": \"Spanish\", \"text\": \"Good \\\"day\\\"\"}");
        assert_eq!(t.detected_language.as_deref(), Some("Spanish"));
        assert_eq!(t.text, "Good \"day\"");

        // A translation that itself has a colon in line one is left alone.
        let t = parse_translation("Note: the shop is closed.");
        assert_eq!(t.detected_language, None);
        assert_eq!(t.text, "Note: the shop is closed.");
    }
}
