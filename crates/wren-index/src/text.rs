//! Text helpers: how text goes into the word index, how a question becomes
//! a word query, how long text is cut into parts, and how a snippet is read
//! back.
//!
//! The word index is SQLite's FTS5 with its `unicode61` tokenizer. That
//! tokenizer keeps a run of Chinese characters as ONE word, so nobody could
//! find 发布 inside 发布日期. We fix it with the Unicode word rules (UAX #29,
//! from `unicode-segmentation`): they make every Chinese character its own
//! word. Where two words touch with nothing between them, we put a
//! zero-width space, so FTS5 sees the same borders. A Chinese word in a
//! question then becomes a phrase of its characters.

use std::borrow::Cow;

use unicode_segmentation::UnicodeSegmentation;

use crate::types::SnippetPart;

/// Zero-width space. Put between two words that touch.
pub(crate) const ZWSP: char = '\u{200B}';
/// Marks the start of a found word inside a snippet from FTS5.
pub(crate) const MARK_START: char = '\u{2}';
/// Marks the end of a found word inside a snippet from FTS5.
pub(crate) const MARK_END: char = '\u{3}';

/// The most words of a question that go into the word query. Stops a
/// pasted page from making a huge query.
const MAX_TERMS: usize = 24;

/// True for a piece of text that holds a letter or a digit.
fn is_word(segment: &str) -> bool {
    segment.chars().any(char::is_alphanumeric)
}

/// Takes out the three characters this module uses for itself.
fn clean(text: &str) -> Cow<'_, str> {
    if text.contains([ZWSP, MARK_START, MARK_END]) {
        Cow::Owned(
            text.chars()
                .filter(|c| !matches!(*c, ZWSP | MARK_START | MARK_END))
                .collect(),
        )
    } else {
        Cow::Borrowed(text)
    }
}

/// The text as it is stored in the word index: the same text, with a
/// zero-width space between two words that touch.
pub(crate) fn index_text(text: &str) -> String {
    let text = clean(text);
    let mut out = String::with_capacity(text.len() + text.len() / 2);
    let mut prev_word = false;
    for segment in text.split_word_bounds() {
        let word = is_word(segment);
        if word && prev_word {
            out.push(ZWSP);
        }
        out.push_str(segment);
        prev_word = word;
    }
    out
}

/// How many words a text has. A Chinese character counts as one word.
pub(crate) fn word_count(text: &str) -> usize {
    text.split_word_bounds().filter(|s| is_word(s)).count()
}

/// A question, ready for FTS5.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct WordQuery {
    /// Finds pieces that hold every word.
    pub all: String,
    /// Finds pieces that hold at least one word.
    pub any: String,
    /// How many words (or word pairs) the query has.
    pub terms: usize,
}

/// One term in FTS5's own quoting. Nothing inside can be read as a command.
fn quote(term: &str) -> String {
    format!("\"{}\"", term.replace('"', "\"\""))
}

/// Turns what the user typed into a word query. `None` when it holds no
/// letter and no digit.
///
/// - Every word is quoted, so `AND`, `*`, `:` and friends mean nothing.
/// - Words that touch (Chinese) become phrases of two: 发布日 gives
///   "发 布" and "布 日".
/// - When the text ends in the middle of a word, that last word also finds
///   longer words ("laun" finds "launch"). Good for search-as-you-type.
pub(crate) fn word_query(text: &str) -> Option<WordQuery> {
    let text = clean(text);
    let mut terms: Vec<String> = Vec::new();
    let mut run: Vec<&str> = Vec::new();
    let mut last_run_len = 0;

    fn flush(run: &mut Vec<&str>, terms: &mut Vec<String>) {
        match run.len() {
            0 => {}
            1 => terms.push(quote(run[0])),
            _ => {
                for pair in run.windows(2) {
                    terms.push(quote(&format!("{} {}", pair[0], pair[1])));
                }
            }
        }
        run.clear();
    }

    for segment in text.split_word_bounds() {
        if is_word(segment) {
            run.push(segment);
        } else {
            flush(&mut run, &mut terms);
        }
    }
    let open_end = text.chars().next_back().is_some_and(char::is_alphanumeric);
    if open_end {
        last_run_len = run.len();
    }
    let last_word_chars = run.last().map_or(0, |w| w.chars().count());
    flush(&mut run, &mut terms);

    if last_run_len == 1 && last_word_chars >= 2 {
        if let Some(last) = terms.last_mut() {
            last.push('*');
        }
    }

    let mut seen = std::collections::HashSet::new();
    terms.retain(|t| seen.insert(t.to_lowercase()));
    terms.truncate(MAX_TERMS);
    if terms.is_empty() {
        return None;
    }
    Some(WordQuery {
        all: terms.join(" AND "),
        any: terms.join(" OR "),
        terms: terms.len(),
    })
}

/// Cuts long text into parts of about `target` words, at sentence ends
/// where it can. Short text comes back as one part. Empty text gives no
/// part.
pub(crate) fn split_parts(text: &str, target: usize) -> Vec<String> {
    let target = target.max(1);
    let mut parts: Vec<String> = Vec::new();
    let mut current = String::new();
    let mut current_words = 0;

    fn flush(current: &mut String, words: &mut usize, parts: &mut Vec<String>) {
        let trimmed = current.trim();
        if !trimmed.is_empty() {
            parts.push(trimmed.to_string());
        }
        current.clear();
        *words = 0;
    }

    for sentence in text.split_sentence_bounds() {
        let words = word_count(sentence);
        if words > target {
            // One very long sentence: cut it at word borders.
            flush(&mut current, &mut current_words, &mut parts);
            for segment in sentence.split_word_bounds() {
                if is_word(segment) {
                    if current_words == target {
                        flush(&mut current, &mut current_words, &mut parts);
                    }
                    current_words += 1;
                }
                current.push_str(segment);
            }
            continue;
        }
        if current_words > 0 && current_words + words > target {
            flush(&mut current, &mut current_words, &mut parts);
        }
        current.push_str(sentence);
        current_words += words;
    }
    flush(&mut current, &mut current_words, &mut parts);
    parts
}

/// The first `max_words` words of a text. Adds "…" when something was cut.
pub(crate) fn head(text: &str, max_words: usize) -> String {
    let text = text.trim();
    let mut out = String::new();
    let mut words = 0;
    for segment in text.split_word_bounds() {
        if is_word(segment) {
            if words == max_words {
                let mut out = out.trim_end().to_string();
                out.push('…');
                return out;
            }
            words += 1;
        }
        out.push_str(segment);
    }
    out
}

/// Reads a snippet that FTS5 made: takes out the zero-width spaces and
/// turns the marks into parts.
pub(crate) fn read_snippet(raw: &str) -> Vec<SnippetPart> {
    let mut parts: Vec<SnippetPart> = Vec::new();
    let mut current = String::new();
    let mut hit = false;
    let mut push = |text: &mut String, hit: bool| {
        if !text.is_empty() {
            parts.push(SnippetPart {
                text: std::mem::take(text),
                hit,
            });
        }
    };
    for c in raw.chars() {
        match c {
            ZWSP => {}
            MARK_START => {
                push(&mut current, hit);
                hit = true;
            }
            MARK_END => {
                push(&mut current, hit);
                hit = false;
            }
            c => current.push(c),
        }
    }
    push(&mut current, hit);
    parts
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chinese_characters_become_single_words() {
        let stored = index_text("发布日期 is Friday");
        assert_eq!(stored, "发\u{200B}布\u{200B}日\u{200B}期 is Friday");
        // Taking the zero-width spaces out gives the text back.
        assert_eq!(stored.replace(ZWSP, ""), "发布日期 is Friday");
    }

    #[test]
    fn latin_text_is_stored_as_it_is() {
        let text = "Harga baru RM 49.90, can't wait! 🎉";
        assert_eq!(index_text(text), text);
    }

    #[test]
    fn our_own_marks_are_taken_out_of_the_text() {
        assert_eq!(index_text("a\u{200B}b\u{2}c\u{3}"), "abc");
    }

    #[test]
    fn a_question_becomes_quoted_words() {
        let q = word_query("when do we launch?").unwrap();
        assert_eq!(q.all, "\"when\" AND \"do\" AND \"we\" AND \"launch\"");
        assert_eq!(q.any, "\"when\" OR \"do\" OR \"we\" OR \"launch\"");
        assert_eq!(q.terms, 4);
    }

    #[test]
    fn chinese_words_become_phrases_of_two() {
        let q = word_query("发布日").unwrap();
        assert_eq!(q.all, "\"发 布\" AND \"布 日\"");
        let q = word_query("备份").unwrap();
        assert_eq!(q.all, "\"备 份\"");
    }

    #[test]
    fn the_last_word_also_finds_longer_words_while_typing() {
        assert_eq!(
            word_query("price laun").unwrap().all,
            "\"price\" AND \"laun\"*"
        );
        // A finished question does not.
        assert_eq!(word_query("launch?").unwrap().all, "\"launch\"");
        assert_eq!(word_query("launch ").unwrap().all, "\"launch\"");
        // One letter is too little to guess from.
        assert_eq!(word_query("a").unwrap().all, "\"a\"");
    }

    #[test]
    fn search_commands_are_only_words() {
        let q = word_query("NOT \"x\" OR text:* NEAR(a b)").unwrap();
        assert!(q
            .all
            .starts_with("\"NOT\" AND \"x\" AND \"OR\" AND \"text\""));
        assert!(word_query("\"\" ** ((( :-) 🎉").is_none());
        assert!(word_query("").is_none());
    }

    #[test]
    fn the_same_word_twice_is_asked_once() {
        assert_eq!(word_query("Launch launch LAUNCH now").unwrap().terms, 2);
    }

    #[test]
    fn a_pasted_page_does_not_make_a_huge_query() {
        let page = (0..500)
            .map(|i| format!("word{i}"))
            .collect::<Vec<_>>()
            .join(" ");
        assert_eq!(word_query(&page).unwrap().terms, MAX_TERMS);
    }

    #[test]
    fn long_text_is_cut_at_sentence_ends() {
        let text = "One two three. Four five six. Seven eight nine. Ten.";
        let parts = split_parts(text, 6);
        assert_eq!(
            parts,
            vec!["One two three. Four five six.", "Seven eight nine. Ten."]
        );
        assert_eq!(split_parts("short", 100), vec!["short"]);
        assert!(split_parts("  \n ", 100).is_empty());
    }

    #[test]
    fn one_endless_sentence_is_cut_at_words() {
        let text = (0..25)
            .map(|i| format!("w{i}"))
            .collect::<Vec<_>>()
            .join(" ");
        let parts = split_parts(&text, 10);
        assert_eq!(parts.len(), 3);
        assert_eq!(word_count(&parts[0]), 10);
        assert_eq!(word_count(&parts[2]), 5);
        // Nothing is lost.
        assert_eq!(parts.join(" "), text);
    }

    #[test]
    fn head_cuts_on_a_word() {
        assert_eq!(head("one two three four", 2), "one two…");
        assert_eq!(head("one two", 5), "one two");
        assert_eq!(head("你好世界", 2), "你好…");
    }

    #[test]
    fn snippets_are_read_into_parts() {
        let raw = "the \u{2}发\u{200B}布\u{3}\u{200B}日 is \u{2}near\u{3}";
        let parts = read_snippet(raw);
        let flat: Vec<(&str, bool)> = parts.iter().map(|p| (p.text.as_str(), p.hit)).collect();
        assert_eq!(
            flat,
            vec![
                ("the ", false),
                ("发布", true),
                ("日 is ", false),
                ("near", true)
            ]
        );
    }
}
