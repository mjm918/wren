//! The plain types of search. Strings, numbers and lists only, so they
//! cross the bridge to the app as they are.

use std::{path::PathBuf, sync::Arc};

/// What [`WrenCore::search_start`](crate::WrenCore::search_start) needs.
pub struct SearchSetup {
    /// The key of the index file: 32 random bytes, made once and kept in
    /// the app's vault.
    pub key: Vec<u8>,
    /// Where the language model of smart search is kept. One folder for
    /// the whole app, like `<app support>/models/minilm`.
    pub model_dir: PathBuf,
    /// For tests: finds by meaning with this, not with the real model, so
    /// nothing is downloaded. The app passes `None`.
    pub embedder: Option<Arc<dyn wren_index::Embedder>>,
    /// How many events one request for old messages asks for. 0 means the
    /// usual 100. Tests use a small number to read a chat in many steps.
    pub page_size: u32,
}

impl std::fmt::Debug for SearchSetup {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never the key.
        f.debug_struct("SearchSetup")
            .field("model_dir", &self.model_dir)
            .finish_non_exhaustive()
    }
}

/// One search, as the person set it up.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SearchQuery {
    /// Words or a whole question, in any language.
    pub text: String,
    /// Look in chat messages.
    pub messages: bool,
    /// Look in docs. Both false means both.
    pub docs: bool,
    /// Only these chats (room ids) and docs (doc ids). Empty: everywhere.
    pub source_ids: Vec<String>,
    /// Only things these people wrote (user ids). Empty: anyone.
    pub author_ids: Vec<String>,
    /// Only things written at this time or later (milliseconds).
    pub from_ms: Option<i64>,
    /// Only things written at this time or earlier.
    pub to_ms: Option<i64>,
    /// The most results. 0 means 20.
    pub limit: u32,
}

/// One run of text in a result line. Runs with `hit` are words of the
/// question.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchSnippetPart {
    pub text: String,
    pub hit: bool,
}

/// One thing that was found: a chat message or a part of a doc.
#[derive(Debug, Clone, PartialEq)]
pub struct SearchHit {
    /// Never changes for this piece. For a message: its event id.
    pub id: String,
    /// True for a part of a doc, false for a chat message.
    pub is_doc: bool,
    /// The room id of a message, the doc id of a doc part.
    pub source_id: String,
    /// The name of the chat or the title of the doc.
    pub source_title: String,
    /// Where to jump: the event id of a message, the block id of a doc
    /// part.
    pub anchor: String,
    pub author_id: String,
    pub author_name: String,
    pub time_ms: i64,
    pub snippet: Vec<SearchSnippetPart>,
    /// 0 to 1. Only to compare hits of one search.
    pub score: f32,
    /// True when it was found by what it means and holds none of the words.
    pub by_meaning: bool,
}

/// What one search gives back.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct SearchResults {
    /// Best first.
    pub hits: Vec<SearchHit>,
    /// False when the search could only look at words.
    pub used_meaning: bool,
    /// Pieces that still wait to be made findable by meaning.
    pub waiting: u64,
}

/// One text for the AI to read, and where it came from.
#[derive(Debug, Clone, PartialEq)]
pub struct SearchSource {
    /// 1 for the best one. The AI names its sources by this number.
    pub number: u32,
    /// Like `#pricing · 2026-03-04` or `Handbook › Leave`.
    pub title: String,
    /// `chat` or `doc`.
    pub kind: String,
    /// What the AI reads. For a message: the lines around it too.
    pub text: String,
    /// The piece, to open it on a click.
    pub hit: SearchHit,
}

/// Where smart search (finding by meaning) stands.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum SmartStep {
    /// Not asked for.
    #[default]
    Off,
    /// The model is being downloaded.
    Downloading,
    /// The model is here and works through the index.
    Working,
    /// Everything can be found by meaning.
    Ready,
    /// It stopped. See `problem`.
    Failed,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SmartStatus {
    pub step: SmartStep,
    /// How much of the model is here, and how big it is, in bytes.
    pub bytes_done: u64,
    pub bytes_total: u64,
    /// Pieces that can be found by meaning, and pieces that still wait.
    pub done: u64,
    pub waiting: u64,
    /// What went wrong, in plain words.
    pub problem: Option<String>,
}

/// What the index holds and what it is doing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchStatus {
    /// False: search is turned off and nothing is kept on this device.
    pub on: bool,
    /// True: the background work waits.
    pub paused: bool,
    /// Messages and docs that can be found now.
    pub messages: u64,
    pub docs: u64,
    /// Chats whose whole history was read, and chats in all.
    pub chats_done: u32,
    pub chats: u32,
    /// Messages that could not be read because this device has no key.
    pub unreadable: u64,
    /// The size of the index on disk.
    pub bytes: u64,
    pub smart: SmartStatus,
    /// What is wrong with the index, in plain words.
    pub problem: Option<String>,
}

impl Default for SearchStatus {
    fn default() -> Self {
        SearchStatus {
            on: true,
            paused: false,
            messages: 0,
            docs: 0,
            chats_done: 0,
            chats: 0,
            unreadable: 0,
            bytes: 0,
            smart: SmartStatus::default(),
            problem: None,
        }
    }
}

/// A doc and a short text that changes whenever the doc changes (its
/// version). See
/// [`WrenCore::search_docs_to_feed`](crate::WrenCore::search_docs_to_feed).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DocStamp {
    pub id: String,
    pub stamp: String,
}

/// One doc to put into the index.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DocFeed {
    pub id: String,
    pub title: String,
    /// Who changed it last. May be empty.
    pub author_id: String,
    pub author_name: String,
    /// When it was changed last, in milliseconds.
    pub time_ms: i64,
    /// The same text as in [`DocStamp::stamp`] for this version.
    pub stamp: String,
    /// The doc as the editor saves it (its JSON, with block ids).
    pub body_json: String,
}
