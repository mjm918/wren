//! The plain data types of this crate. All are simple structs and enums, so
//! they can be mirrored to Dart as they are.

/// What a piece is. More kinds can be added later.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum PieceKind {
    /// One chat message.
    #[default]
    Message,
    /// One part of a doc (a few paragraphs under one heading).
    Doc,
}

impl PieceKind {
    /// The number stored in the file. Never change a number that shipped.
    pub(crate) fn code(self) -> i64 {
        match self {
            PieceKind::Message => 0,
            PieceKind::Doc => 1,
        }
    }

    pub(crate) fn from_code(code: i64) -> PieceKind {
        match code {
            1 => PieceKind::Doc,
            _ => PieceKind::Message,
        }
    }

    /// A short name for prompts: `chat` or `doc`. The same words
    /// `wren_ai::ContextDoc::kind` uses.
    pub fn name(self) -> &'static str {
        match self {
            PieceKind::Message => "chat",
            PieceKind::Doc => "doc",
        }
    }
}

/// One thing that can be found: a chat message, or a part of a doc.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Piece {
    /// A name for this piece that never changes and is used once in the
    /// whole index. For a message: its event id. For a doc part:
    /// [`doc_pieces`](crate::doc_pieces) makes one.
    pub id: String,
    pub kind: PieceKind,
    /// Where the piece lives: the room id for a message, the doc id for a
    /// doc part. Used to search inside one chat or doc, and to remove all
    /// of it at once.
    pub source_id: String,
    /// The name of the room or the title of the doc, to show in results.
    /// The newest one you pass wins for the whole source. Pass `""` to keep
    /// the one we have.
    pub source_title: String,
    /// Where to jump when the user clicks the result: the event id for a
    /// message, the block id for a doc part.
    pub anchor: String,
    /// Who wrote it (user id). May be empty.
    pub author_id: String,
    /// The name to show for the author. The newest one you pass wins for
    /// that author. Pass `""` to keep the one we have.
    pub author_name: String,
    /// When it was written, in milliseconds since 1970 (UTC).
    pub time_ms: i64,
    /// The text itself. This is what word search reads and what snippets
    /// are cut from.
    pub text: String,
    /// A few extra words that say where the piece sits. It is put in front
    /// of the text when the meaning numbers are made.
    ///
    /// - Doc part: the heading path, like `Handbook › Leave`. Word search
    ///   reads it too (it counts less than the text).
    /// - Message: empty for most. For a very short message, the message it
    ///   answers (see [`message_context`](crate::message_context)). Word
    ///   search does not read it.
    pub context: String,
}

/// What to look for.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Query {
    /// What the user typed: words or a whole question, in any language.
    pub text: String,
    /// Only these kinds. Empty means all kinds.
    pub kinds: Vec<PieceKind>,
    /// Only these rooms or docs. Empty means everywhere.
    pub source_ids: Vec<String>,
    /// Only pieces by these people. Empty means anyone.
    pub author_ids: Vec<String>,
    /// Only pieces written at this time or later.
    pub from_ms: Option<i64>,
    /// Only pieces written at this time or earlier.
    pub to_ms: Option<i64>,
    /// The most results to give back. `0` means 20. Never more than 200.
    pub limit: u32,
}

impl Query {
    /// A query for this text, with no filter.
    pub fn new(text: impl Into<String>) -> Query {
        Query {
            text: text.into(),
            ..Query::default()
        }
    }
}

/// Why a piece was found.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Why {
    /// It holds words of the question.
    Words,
    /// It means something close to the question, in other words (or in
    /// another language).
    Meaning,
    /// Both.
    Both,
}

/// One run of text inside a snippet.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SnippetPart {
    pub text: String,
    /// True when this run is a word from the question. Show it marked.
    pub hit: bool,
}

/// One search result.
#[derive(Clone, Debug, PartialEq)]
pub struct Hit {
    /// The piece as it was stored.
    pub piece: Piece,
    /// A short cut of the text around the found words, as runs. Join the
    /// runs to get the line; draw the runs with `hit == true` marked. For a
    /// piece found by meaning only, it is the start of the text.
    pub snippet: Vec<SnippetPart>,
    /// How good the match is, from 0 to 1. Only useful to compare hits of
    /// the same search.
    pub score: f32,
    pub why: Why,
}

impl Hit {
    /// The snippet as one plain string, with no marks.
    pub fn snippet_text(&self) -> String {
        self.snippet.iter().map(|p| p.text.as_str()).collect()
    }
}

/// What a search gives back.
#[derive(Clone, Debug, PartialEq)]
pub struct Results {
    /// Best first. Hits with the same score come newest first.
    pub hits: Vec<Hit>,
    /// False when the search could only look at words: there is no model
    /// yet, or it failed. Tell the user that smart search is not ready.
    pub used_meaning: bool,
    /// How many pieces still wait for their meaning numbers. Those can be
    /// found by their words only, for now.
    pub waiting: u64,
}

/// Counts about the index.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Stats {
    /// All pieces.
    pub pieces: u64,
    pub messages: u64,
    pub doc_parts: u64,
    /// Rooms and docs.
    pub sources: u64,
    /// Pieces that have their meaning numbers.
    pub embedded: u64,
    /// Pieces that still wait for their meaning numbers.
    pub waiting: u64,
    /// Size of the index on disk, in bytes.
    pub file_bytes: u64,
    /// The model the meaning numbers come from, if one was ever set.
    pub model_id: Option<String>,
}

/// How far the background work is.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Progress {
    /// Pieces that got their numbers in this run.
    pub done_now: u64,
    /// Pieces that have their numbers, all in all.
    pub embedded: u64,
    /// Pieces that still wait.
    pub waiting: u64,
}

/// One piece that waits for its meaning numbers.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Waiting {
    /// Give this back in [`Embedded::key`].
    pub key: i64,
    /// Give this back in [`Embedded::stamp`]. It changes when the text
    /// changes, so numbers for an old text are never stored.
    pub stamp: i64,
    /// The texts to turn into numbers: one for a normal piece, several for
    /// a very long one.
    pub parts: Vec<String>,
}

/// The meaning numbers of one piece.
#[derive(Clone, Debug, PartialEq)]
pub struct Embedded {
    /// From [`Waiting::key`].
    pub key: i64,
    /// From [`Waiting::stamp`].
    pub stamp: i64,
    /// One vector for every text in [`Waiting::parts`], in the same order.
    pub vectors: Vec<Vec<f32>>,
}

/// How much text [`Index::context_for`](crate::Index::context_for) may
/// give back, and how.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ContextOptions {
    /// The most characters of all blocks together.
    pub max_chars: u32,
    /// The most characters of one block.
    pub max_block_chars: u32,
    /// For a chat message: how many messages before it and after it are
    /// added, so the AI sees the talk around it.
    pub neighbours: u32,
    /// The user's clock, as minutes ahead of UTC (Malaysia: 480). Used for
    /// the dates written into the blocks.
    pub utc_offset_minutes: i32,
}

impl Default for ContextOptions {
    /// Fits `wren_ai`'s default budget (12,000 characters, 4,000 a block).
    fn default() -> Self {
        ContextOptions {
            max_chars: 12_000,
            max_block_chars: 1_500,
            neighbours: 2,
            utc_offset_minutes: 0,
        }
    }
}

/// One block of context for an AI question. Maps straight onto
/// `wren_ai::ContextDoc` (`title`, `kind`, `text`); the other fields are
/// for turning a citation into a link.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ContextBlock {
    /// 1 for the best block, 2 for the next... The AI cites these.
    pub number: u32,
    /// Like `#pricing · 2026-03-04` or `Handbook › Leave`.
    pub title: String,
    /// `chat` or `doc`.
    pub kind: String,
    /// The text for the prompt. For a chat message: the lines around it,
    /// each with name and time.
    pub text: String,
    /// The piece this block was built around.
    pub piece_id: String,
    pub source_id: String,
    pub anchor: String,
    pub time_ms: i64,
}
