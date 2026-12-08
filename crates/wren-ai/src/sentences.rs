//! Cuts a streamed answer into sentences that can be spoken one by one.
//!
//! Sentence edges come from the Unicode text segmentation rules
//! (`unicode-segmentation`), which already know about "3.14", "e.g. this" and
//! scripts without spaces. On top of that we glue very short pieces and
//! titles like "Dr." to what follows, so the voice does not stop in odd
//! places.

use unicode_segmentation::UnicodeSegmentation;

/// Pieces shorter than this are joined with the next sentence.
const MIN_SENTENCE_CHARS: usize = 12;
/// A run of text this long without any sentence end is cut at a space, so
/// speech does not wait for the whole answer.
const MAX_SENTENCE_CHARS: usize = 400;

const TITLES: [&str; 12] = [
    "mr.", "mrs.", "ms.", "dr.", "prof.", "sr.", "jr.", "st.", "vs.", "no.", "inc.", "ltd.",
];

#[derive(Default)]
pub(crate) struct SentenceSplitter {
    buffer: String,
}

impl SentenceSplitter {
    pub(crate) fn new() -> SentenceSplitter {
        SentenceSplitter::default()
    }

    /// Adds new text and gives back every sentence that is now complete.
    pub(crate) fn push(&mut self, text: &str) -> Vec<String> {
        self.buffer.push_str(text);
        let mut done = Vec::new();

        // The last piece may still grow, so it always stays in the buffer.
        let pieces: Vec<&str> = self.buffer.split_sentence_bounds().collect();
        if pieces.len() > 1 {
            let mut current = String::new();
            for piece in &pieces[..pieces.len() - 1] {
                current.push_str(piece);
                if is_whole_sentence(&current) {
                    done.push(current.trim().to_string());
                    current.clear();
                }
            }
            current.push_str(pieces[pieces.len() - 1]);
            self.buffer = current;
        }

        // A very long run with no sentence end: cut at the last space.
        while self.buffer.chars().count() > MAX_SENTENCE_CHARS {
            let limit = self
                .buffer
                .char_indices()
                .nth(MAX_SENTENCE_CHARS)
                .map(|(byte, _)| byte)
                .unwrap_or(self.buffer.len());
            let cut = self.buffer[..limit]
                .rfind(char::is_whitespace)
                .filter(|at| *at > 0)
                .unwrap_or(limit);
            let rest = self.buffer.split_off(cut);
            done.push(self.buffer.trim().to_string());
            self.buffer = rest;
        }

        done.retain(|s| !s.is_empty());
        done
    }

    /// Gives back whatever is left when the answer is over.
    pub(crate) fn finish(&mut self) -> Option<String> {
        let rest = std::mem::take(&mut self.buffer);
        let rest = rest.trim();
        (!rest.is_empty()).then(|| rest.to_string())
    }
}

/// False for pieces that should be glued to the next one.
fn is_whole_sentence(piece: &str) -> bool {
    let trimmed = piece.trim();
    if trimmed.chars().count() < MIN_SENTENCE_CHARS {
        return false;
    }
    let last_word = trimmed
        .rsplit(char::is_whitespace)
        .next()
        .unwrap_or_default()
        .to_lowercase();
    !TITLES.contains(&last_word.as_str())
}

/// Makes a sentence fit for a voice: no source marks like `[1]`, no markdown
/// signs. Gives `None` when nothing speakable is left.
pub(crate) fn speakable(sentence: &str) -> Option<String> {
    let mut out = String::with_capacity(sentence.len());
    let mut rest = sentence;
    // Drop citation marks: "[1]", "[2, 3]".
    while let Some(open) = rest.find('[') {
        out.push_str(&rest[..open]);
        let after = &rest[open + 1..];
        match after.find(']') {
            Some(close)
                if !after[..close].is_empty()
                    && after[..close]
                        .chars()
                        .all(|c| c.is_ascii_digit() || c == ',' || c == ' ') =>
            {
                rest = &after[close + 1..];
            }
            _ => {
                out.push('[');
                rest = after;
            }
        }
    }
    out.push_str(rest);

    let cleaned: String = out
        .lines()
        .map(|line| {
            let line = line.trim();
            let line = line.trim_start_matches(['#', '>']).trim_start();
            line.strip_prefix("- ")
                .or_else(|| line.strip_prefix("* "))
                .or_else(|| line.strip_prefix("• "))
                .unwrap_or(line)
        })
        .collect::<Vec<_>>()
        .join(" ");
    let cleaned: String = cleaned
        .chars()
        .filter(|c| !matches!(c, '*' | '`' | '#' | '_' | '~' | '|'))
        .collect();
    let cleaned = cleaned.split_whitespace().collect::<Vec<_>>().join(" ");
    // A space left before punctuation where a mark was removed.
    let cleaned = cleaned
        .replace(" .", ".")
        .replace(" ,", ",")
        .replace(" !", "!")
        .replace(" ?", "?");
    cleaned
        .chars()
        .any(char::is_alphanumeric)
        .then_some(cleaned)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn split_all(chunks: &[&str]) -> Vec<String> {
        let mut splitter = SentenceSplitter::new();
        let mut out = Vec::new();
        for chunk in chunks {
            out.extend(splitter.push(chunk));
        }
        out.extend(splitter.finish());
        out
    }

    #[test]
    fn splits_whole_text() {
        let out = split_all(&["The launch is on Monday. Ana writes the post! Who tells sales?"]);
        assert_eq!(
            out,
            vec![
                "The launch is on Monday.",
                "Ana writes the post!",
                "Who tells sales?"
            ]
        );
    }

    #[test]
    fn splits_the_same_when_text_comes_in_tiny_pieces() {
        let text = "The launch is on Monday. Ana writes the post! Who tells sales?";
        let whole = split_all(&[text]);
        let pieces: Vec<String> = text.chars().map(|c| c.to_string()).collect();
        let refs: Vec<&str> = pieces.iter().map(String::as_str).collect();
        assert_eq!(split_all(&refs), whole);
    }

    #[test]
    fn a_sentence_is_held_until_the_next_one_starts() {
        let mut splitter = SentenceSplitter::new();
        assert!(splitter.push("The launch is on Monday.").is_empty());
        assert!(splitter.push(" ").is_empty());
        assert_eq!(splitter.push("Ana"), vec!["The launch is on Monday."]);
        assert_eq!(splitter.finish().as_deref(), Some("Ana"));
        assert_eq!(splitter.finish(), None);
    }

    #[test]
    fn numbers_and_short_forms_do_not_split() {
        let out = split_all(&["It costs 3.50 dollars, e.g. for lunch. That is fine with me."]);
        assert_eq!(
            out,
            vec![
                "It costs 3.50 dollars, e.g. for lunch.",
                "That is fine with me."
            ]
        );
        let out = split_all(&["Please ask Dr. Smith about the plan. He knows it well."]);
        assert_eq!(
            out,
            vec!["Please ask Dr. Smith about the plan.", "He knows it well."]
        );
    }

    #[test]
    fn short_pieces_join_the_next_sentence() {
        let out = split_all(&["Yes. The launch is on Monday. OK."]);
        assert_eq!(out, vec!["Yes. The launch is on Monday.", "OK."]);
        let out = split_all(&["1. Call the bank today.\n2. Send the form to Ana."]);
        assert_eq!(
            out,
            vec!["1. Call the bank today.", "2. Send the form to Ana."]
        );
    }

    #[test]
    fn works_without_spaces_between_sentences() {
        let out = split_all(&["今日は月曜日に打ち上げを行います。アナが投稿を書いてくれます。"]);
        assert_eq!(out.len(), 2);
        assert!(out[0].ends_with('。'));
    }

    #[test]
    fn long_runs_are_cut() {
        let text = "word ".repeat(300);
        let out = split_all(&[&text]);
        assert!(out.len() >= 3);
        assert!(out.iter().all(|s| s.chars().count() <= MAX_SENTENCE_CHARS));
        assert_eq!(out.join(" ").split_whitespace().count(), 300);
    }

    #[test]
    fn speakable_removes_marks() {
        assert_eq!(
            speakable("The launch is on **Monday** [1], see `plan.md` [2, 3].").as_deref(),
            Some("The launch is on Monday, see plan.md.")
        );
        assert_eq!(speakable("- First point").as_deref(), Some("First point"));
        assert_eq!(speakable("## Heading").as_deref(), Some("Heading"));
        assert_eq!(
            speakable("Use list[index] here.").as_deref(),
            Some("Use list[index] here.")
        );
        assert_eq!(speakable("***"), None);
        assert_eq!(speakable("  "), None);
    }
}
