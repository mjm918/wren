//! Search for the Flutter app: one private index of the chats and docs of
//! the signed-in account. A thin layer over the search part of `wren-core`.
//!
//! The index is one encrypted file in `<data folder>/search`. Its key is 32
//! random bytes, made once and kept in the app's vault under
//! [`INDEX_KEY_NAME`]. Sign-out deletes the file and the key.

use std::path::{Path, PathBuf};

use wren_core::{DocFeed, DocStamp, SearchHit, SearchQuery, SearchSetup, SearchSource, SearchStatus, SmartStep};

use super::core::{core, core_dir, pump_map, Failure};
use super::vault::vault_at;
use crate::frb_generated::StreamSink;

type Res<T> = Result<T, Failure>;

/// The name of the index key in the vault.
pub const INDEX_KEY_NAME: &str = "search.index.key";

/// One search, as the person set it up.
pub struct IndexQuery {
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
pub struct IndexSnippetPart {
    pub text: String,
    pub hit: bool,
}

/// One thing that was found: a chat message or a part of a doc.
pub struct IndexHit {
    /// Never changes for this piece.
    pub id: String,
    /// True for a part of a doc, false for a chat message.
    pub is_doc: bool,
    /// The room id of a message, the doc id of a doc part.
    pub source_id: String,
    /// The name of the chat or the title of the doc.
    pub source_title: String,
    /// Where to jump: the event id of a message, the block id of a doc part.
    pub anchor: String,
    pub author_id: String,
    pub author_name: String,
    pub time_ms: i64,
    pub snippet: Vec<IndexSnippetPart>,
    /// 0 to 1. Only to compare hits of one search.
    pub score: f64,
    /// True when it was found by what it means and holds none of the words.
    pub by_meaning: bool,
}

pub struct IndexResults {
    /// Best first.
    pub hits: Vec<IndexHit>,
    /// False when the search could only look at words.
    pub used_meaning: bool,
    /// Pieces that still wait to be made findable by meaning.
    pub waiting: i64,
}

/// One text for the AI to read, and where it came from.
pub struct IndexSource {
    /// 1 for the best one. The AI names its sources by this number.
    pub number: u32,
    pub title: String,
    /// `chat` or `doc`.
    pub kind: String,
    pub text: String,
    pub hit: IndexHit,
}

/// Where smart search (finding by meaning) stands.
pub enum IndexSmartStep {
    Off,
    Downloading,
    Working,
    Ready,
    Failed,
}

/// What the index holds and what it is doing.
pub struct IndexState {
    /// False: search is turned off and nothing is kept on this device.
    pub on: bool,
    /// True: the background work waits.
    pub paused: bool,
    /// Messages and docs that can be found now.
    pub messages: i64,
    pub docs: i64,
    /// Chats whose whole history was read, and chats in all.
    pub chats_done: u32,
    pub chats: u32,
    /// Messages that could not be read because this device has no key.
    pub unreadable: i64,
    /// The size of the index on disk.
    pub bytes: i64,
    pub smart: IndexSmartStep,
    /// How much of the model is here, and how big it is, in bytes.
    pub smart_bytes_done: i64,
    pub smart_bytes_total: i64,
    /// Pieces that can be found by meaning, and pieces that still wait.
    pub smart_done: i64,
    pub smart_waiting: i64,
    /// What went wrong with smart search, in plain words.
    pub smart_problem: Option<String>,
    /// What is wrong with the index, in plain words.
    pub problem: Option<String>,
}

/// A doc and a short text that changes whenever the doc changes.
pub struct IndexDocStamp {
    pub id: String,
    pub stamp: String,
}

/// One doc to put into the index.
pub struct IndexDoc {
    pub id: String,
    pub title: String,
    /// Who changed it last. May be empty.
    pub author_id: String,
    pub author_name: String,
    /// When it was changed last, in milliseconds.
    pub time_ms: i64,
    /// The same text as in [`IndexDocStamp::stamp`] for this version.
    pub stamp: String,
    /// The doc as the editor saves it (its JSON, with block ids).
    pub body_json: String,
}

fn count(n: u64) -> i64 {
    i64::try_from(n).unwrap_or(i64::MAX)
}

fn hit(h: SearchHit) -> IndexHit {
    IndexHit {
        id: h.id,
        is_doc: h.is_doc,
        source_id: h.source_id,
        source_title: h.source_title,
        anchor: h.anchor,
        author_id: h.author_id,
        author_name: h.author_name,
        time_ms: h.time_ms,
        snippet: h.snippet.into_iter().map(|p| IndexSnippetPart { text: p.text, hit: p.hit }).collect(),
        score: f64::from(h.score),
        by_meaning: h.by_meaning,
    }
}

fn source(s: SearchSource) -> IndexSource {
    IndexSource { number: s.number, title: s.title, kind: s.kind, text: s.text, hit: hit(s.hit) }
}

fn state(s: SearchStatus) -> IndexState {
    IndexState {
        on: s.on,
        paused: s.paused,
        messages: count(s.messages),
        docs: count(s.docs),
        chats_done: s.chats_done,
        chats: s.chats,
        unreadable: count(s.unreadable),
        bytes: count(s.bytes),
        smart: match s.smart.step {
            SmartStep::Off => IndexSmartStep::Off,
            SmartStep::Downloading => IndexSmartStep::Downloading,
            SmartStep::Working => IndexSmartStep::Working,
            SmartStep::Ready => IndexSmartStep::Ready,
            SmartStep::Failed => IndexSmartStep::Failed,
        },
        smart_bytes_done: count(s.smart.bytes_done),
        smart_bytes_total: count(s.smart.bytes_total),
        smart_done: count(s.smart.done),
        smart_waiting: count(s.smart.waiting),
        smart_problem: s.smart.problem,
        problem: s.problem,
    }
}

fn keys_failure() -> Failure {
    Failure { kind: "Other".into(), message: "The app could not reach its saved keys.".into() }
}

fn to_hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// 32 bytes from 64 hex letters. `None` for anything else.
fn from_hex(text: &str) -> Option<Vec<u8>> {
    let text = text.trim();
    if text.len() != 64 || !text.is_ascii() {
        return None;
    }
    (0..32).map(|i| u8::from_str_radix(&text[i * 2..i * 2 + 2], 16).ok()).collect()
}

/// The vault is in the app folder: the one above the core's data folder.
fn vault_dir(data_dir: &Path) -> PathBuf {
    data_dir.parent().map(PathBuf::from).unwrap_or_else(|| data_dir.to_path_buf())
}

/// The key of the index, from the vault. Makes one when there is none (or
/// when what is there is not a key): the index then starts empty and is
/// read again from the chats.
async fn index_key(data_dir: &Path) -> Res<Vec<u8>> {
    let dir = vault_dir(data_dir);
    tokio::task::spawn_blocking(move || -> Res<Vec<u8>> {
        let vault = vault_at(&dir)?;
        if let Some(key) = vault.get(INDEX_KEY_NAME)?.as_deref().and_then(from_hex) {
            return Ok(key);
        }
        let mut key = vec![0u8; 32];
        getrandom::fill(&mut key).map_err(|_| keys_failure())?;
        vault.set(INDEX_KEY_NAME, &to_hex(&key))?;
        Ok(key)
    })
    .await
    .map_err(|_| keys_failure())?
}

/// Forgets the key of the index. Without it nobody can read an index file
/// that was left behind.
pub(crate) async fn forget_index_key(data_dir: &Path) {
    let dir = vault_dir(data_dir);
    let _ = tokio::task::spawn_blocking(move || vault_at(&dir).and_then(|vault| vault.delete(INDEX_KEY_NAME))).await;
}

/// Starts search for the signed-in account. Call it once after sign-in;
/// calling it again does nothing. `model_dir` is where the language model
/// of smart search is kept, one folder for the whole app
/// (`<app support>/models/minilm`).
///
/// It opens the index (or makes it) and reads the chats in the background.
pub async fn index_start(model_dir: String) -> Res<()> {
    let core = core()?;
    let data_dir = core_dir().ok_or_else(keys_failure)?;
    let key = index_key(&data_dir).await?;
    core.search_start(SearchSetup { key, model_dir: PathBuf::from(model_dir), embedder: None, page_size: 0 }).await?;
    Ok(())
}

/// What the index holds and does: the state now, then every change.
pub async fn index_watch_state(sink: StreamSink<IndexState>) -> Res<()> {
    pump_map(core()?.search_status(), sink, state);
    Ok(())
}

/// Finds messages and docs. Works offline and sends nothing out.
pub async fn index_search(query: IndexQuery) -> Res<IndexResults> {
    let found = core()?.search(search_query(query)).await?;
    Ok(IndexResults { hits: found.hits.into_iter().map(hit).collect(), used_meaning: found.used_meaning, waiting: count(found.waiting) })
}

/// The pieces that best answer a question (`query.text`), as texts for the
/// AI to read, best first. The filters of `query` pick what is found: only
/// in those chats and docs, by those people, from those times, of those
/// kinds. A found chat message comes with the lines around it from the
/// same chat. `query.limit` is not used. `utc_offset_minutes` is the
/// person's clock, for the dates in the texts.
pub async fn index_sources(query: IndexQuery, utc_offset_minutes: i32) -> Res<Vec<IndexSource>> {
    let found = core()?.search_sources(search_query(query), utc_offset_minutes).await?;
    Ok(found.into_iter().map(source).collect())
}

fn search_query(query: IndexQuery) -> SearchQuery {
    SearchQuery {
        text: query.text,
        messages: query.messages,
        docs: query.docs,
        source_ids: query.source_ids,
        author_ids: query.author_ids,
        from_ms: query.from_ms,
        to_ms: query.to_ms,
        limit: query.limit,
    }
}

/// Off deletes the index from this device and remembers the choice, and
/// the key of the index leaves the vault. On builds it again from the
/// chats, with a new key; feed the docs again after it.
pub async fn index_set_on(on: bool) -> Res<()> {
    let core = core()?;
    let data_dir = core_dir().ok_or_else(keys_failure)?;
    if on {
        // The same key when search is on already, a new one after "off".
        core.search_new_key(index_key(&data_dir).await?).await?;
        return Ok(core.search_set_on(true).await?);
    }
    let result = core.search_set_on(false).await;
    // Also when a file could not be deleted now: without the key nobody
    // can read what was left behind. Not when search is still on.
    if !core.search_is_on() {
        forget_index_key(&data_dir).await;
    }
    Ok(result?)
}

/// Stops and starts the background work: reading old messages and smart
/// search. Search still works on what is there.
pub async fn index_set_paused(paused: bool) -> Res<()> {
    Ok(core()?.search_set_paused(paused).await?)
}

/// Throws the index away and builds it again from the chats. Feed the docs
/// again after it.
pub async fn index_rebuild() -> Res<()> {
    Ok(core()?.search_rebuild().await?)
}

/// On: downloads the language model (about 479 MB, once) and makes
/// everything findable by meaning, in the background. Off: stops and
/// deletes the model. Returns at once; follow `index_watch_state`.
pub async fn index_set_smart(on: bool) -> Res<()> {
    Ok(core()?.search_set_smart(on).await?)
}

/// Which of these docs the index does not have in this version. Ask before
/// reading doc texts, then feed only the docs named here.
pub async fn index_docs_to_feed(docs: Vec<IndexDocStamp>) -> Res<Vec<String>> {
    let docs = docs.into_iter().map(|d| DocStamp { id: d.id, stamp: d.stamp }).collect();
    Ok(core()?.search_docs_to_feed(docs).await?)
}

/// Puts one doc into the index, in place of what the index had of it.
pub async fn index_feed_doc(doc: IndexDoc) -> Res<()> {
    Ok(core()?
        .search_feed_doc(DocFeed {
            id: doc.id,
            title: doc.title,
            author_id: doc.author_id,
            author_name: doc.author_name,
            time_ms: doc.time_ms,
            stamp: doc.stamp,
            body_json: doc.body_json,
        })
        .await?)
}

/// Says which docs the person can open right now. Every other doc leaves
/// the index. Gives back how many docs were removed.
pub async fn index_keep_docs(doc_ids: Vec<String>) -> Res<u32> {
    Ok(core()?.search_keep_docs(doc_ids).await?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_key_survives_the_trip_through_the_vault_text() {
        let key: Vec<u8> = (0u8..32).map(|i| i.wrapping_mul(9)).collect();
        let text = to_hex(&key);
        assert_eq!(text.len(), 64);
        assert_eq!(from_hex(&text), Some(key.clone()));
        assert_eq!(from_hex(&format!(" {text}\n")), Some(key));
        // Not a key: too short, not hex, not plain letters.
        assert_eq!(from_hex(""), None);
        assert_eq!(from_hex(&text[..62]), None);
        assert_eq!(from_hex(&"g".repeat(64)), None);
        assert_eq!(from_hex(&"é".repeat(32)), None);
    }

    #[test]
    fn the_vault_is_in_the_folder_above_the_data_folder() {
        assert_eq!(vault_dir(Path::new("/a/wren/matrix")), PathBuf::from("/a/wren"));
        assert_eq!(vault_dir(Path::new("/")), PathBuf::from("/"));
    }
}
