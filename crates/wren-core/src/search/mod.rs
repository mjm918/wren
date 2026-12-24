//! Search over everything the signed-in person can read.
//!
//! One private index (`wren-index`) lives in `<data folder>/search`, in one
//! encrypted file. This module keeps it true:
//!
//! - `reader.rs` feeds the chats: new messages as they come, and the whole
//!   history, read backwards in the background.
//! - Docs are handed in by the app ([`WrenCore::search_feed_doc`]).
//! - `smart.rs` runs the language model that finds by meaning, when the
//!   person asked for it.
//!
//! Nothing here sends a message, a doc or a question to any server. The
//! only download is the language model, and only when smart search is
//! turned on.

mod feed;
mod reader;
mod smart;
mod types;

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc, Mutex as StdMutex, MutexGuard, RwLock as StdRwLock,
    },
    time::Duration,
};

use futures::future::{AbortHandle, Abortable};
use serde::{Deserialize, Serialize};
use tokio::{
    sync::{oneshot, watch, Mutex as AsyncMutex, Notify},
    task::JoinHandle,
};
use tokio_stream::wrappers::WatchStream;
use wren_index::{
    blocks_from_editor_json, doc_pieces, ContextOptions, DocBlock, DocInfo, Hit, Index, IndexError,
    Piece, PieceKind, Query, Why, KEY_LEN,
};

pub(crate) use self::reader::{key_stream, KeyStream};
pub use self::types::*;
use crate::{
    core::{Channels, Session},
    error::{Result, WrenError},
    WrenCore, WrenStream,
};

/// The folder of the index inside the data folder.
pub(crate) const SEARCH_DIR: &str = "search";
/// What the person chose, kept next to the index.
const SETTINGS_FILE: &str = "settings.json";
/// The status is sent at most this often.
const STATUS_EVERY: Duration = Duration::from_millis(300);
/// Stopping smart search waits this long for its thread. A thread that
/// needs longer (it loads the model into memory) is let go and ends by
/// itself.
const SMART_STOP_WAIT: Duration = Duration::from_millis(1500);
/// When the index files could not be deleted, the next try comes after
/// this long, then twice as long, and so on up to [`MAX_CLEAN_WAIT`].
const FIRST_CLEAN_WAIT: Duration = if cfg!(test) {
    Duration::from_millis(50)
} else {
    Duration::from_secs(5)
};
const MAX_CLEAN_WAIT: Duration = Duration::from_secs(300);

/// How long to wait before try number `tries + 1` of deleting the files.
fn clean_wait(tries: u32) -> Duration {
    let factor = 1u32 << tries.saturating_sub(1).min(16);
    FIRST_CLEAN_WAIT.saturating_mul(factor).min(MAX_CLEAN_WAIT)
}

/// Settings only tests use. See [`WrenCore::search_test_knobs`].
#[derive(Debug, Clone, Default)]
pub(crate) struct Knobs {
    /// Where the language model is downloaded from.
    pub(crate) model_host: Option<String>,
    /// How many missing keys of one chat are remembered by name.
    pub(crate) max_named_keys: Option<usize>,
}

impl From<IndexError> for WrenError {
    fn from(error: IndexError) -> Self {
        tracing::warn!(%error, "search index error");
        // Shown to the person as it is: a short plain sentence.
        WrenError::Search {
            message: error.user_message(),
        }
    }
}

/// What the person chose. `paused` is not in here on purpose: a pause
/// that outlives the app would quietly leave search out of date.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
struct Settings {
    /// False: no index is kept on this device.
    #[serde(default = "yes")]
    on: bool,
    /// True: the person asked for smart search.
    #[serde(default)]
    smart: bool,
}

fn yes() -> bool {
    true
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            on: true,
            smart: false,
        }
    }
}

impl Settings {
    fn load(dir: &Path) -> Settings {
        std::fs::read(dir.join(SETTINGS_FILE))
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default()
    }

    fn save(&self, dir: &Path) -> Result<()> {
        std::fs::create_dir_all(dir)?;
        let temp = dir.join(format!("{SETTINGS_FILE}.new"));
        std::fs::write(&temp, serde_json::to_vec(self).map_err(WrenError::other)?)?;
        std::fs::rename(temp, dir.join(SETTINGS_FILE))?;
        Ok(())
    }
}

/// The search of one signed-in account.
pub(crate) struct Search {
    dir: PathBuf,
    /// The key of the index file. A new one comes when search is turned
    /// on again after it was off (`search_new_key`).
    key: StdMutex<[u8; KEY_LEN]>,
    settings: StdMutex<Settings>,
    index: StdRwLock<Option<Arc<Index>>>,
    paused: watch::Sender<bool>,
    /// What the chat reader last counted.
    counts: StdMutex<reader::Counts>,
    problem: StdMutex<Option<String>>,
    smart: Arc<smart::Smart>,
    channels: Arc<Channels>,
    /// Wakes the task that sends the status.
    stale: Arc<Notify>,
    /// How many events one request for history asks for.
    page_size: u32,
    /// How many missing keys of one chat the reader remembers by name.
    pub(crate) max_named_keys: usize,
    /// How many pages of messages the reader asked the server for.
    page_requests: AtomicU64,
    /// The task that reads the chats: how to stop it, and a channel that
    /// closes when it has ended.
    reader: StdMutex<Option<(AbortHandle, oneshot::Receiver<()>)>>,
    publisher: StdMutex<Option<JoinHandle<()>>>,
    /// Tries again to delete index files that could not be deleted.
    cleaner: StdMutex<Option<JoinHandle<()>>>,
    /// True once this search was ended for good (quit, sign-out). Nothing
    /// is opened after that.
    ended: AtomicBool,
    /// On, off, rebuild and smart search change one at a time.
    change: AsyncMutex<()>,
}

fn locked<T>(mutex: &StdMutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|p| p.into_inner())
}

/// Runs index work on a thread that may block.
async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> wren_index::Result<T> + Send + 'static,
) -> Result<T> {
    match tokio::task::spawn_blocking(work).await {
        Ok(result) => Ok(result?),
        Err(error) => Err(WrenError::other(error)),
    }
}

impl Search {
    fn new(
        data_dir: &Path,
        channels: Arc<Channels>,
        setup: SearchSetup,
        knobs: Knobs,
    ) -> Result<Arc<Search>> {
        let key = key_of(&setup.key)?;
        let dir = data_dir.join(SEARCH_DIR);
        std::fs::create_dir_all(&dir)?;
        let stale = Arc::new(Notify::new());
        let changed = {
            let stale = stale.clone();
            Box::new(move || stale.notify_one())
        };
        Ok(Arc::new(Search {
            settings: StdMutex::new(Settings::load(&dir)),
            dir,
            key: StdMutex::new(key),
            index: StdRwLock::new(None),
            paused: watch::Sender::new(false),
            counts: StdMutex::new(reader::Counts::default()),
            problem: StdMutex::new(None),
            smart: Arc::new(smart::Smart::new(
                setup.model_dir,
                setup.embedder,
                knobs.model_host,
                changed,
            )),
            channels,
            stale,
            page_size: setup.page_size,
            max_named_keys: knobs.max_named_keys.unwrap_or(reader::MAX_NAMED_KEYS),
            page_requests: AtomicU64::new(0),
            reader: StdMutex::new(None),
            publisher: StdMutex::new(None),
            cleaner: StdMutex::new(None),
            ended: AtomicBool::new(false),
            change: AsyncMutex::new(()),
        }))
    }

    fn settings(&self) -> Settings {
        *locked(&self.settings)
    }

    fn save_settings(&self, change: impl FnOnce(&mut Settings)) -> Result<()> {
        let mut settings = locked(&self.settings);
        let mut next = *settings;
        change(&mut next);
        next.save(&self.dir)?;
        *settings = next;
        Ok(())
    }

    /// The open index, if search is on.
    pub(crate) fn index(&self) -> Option<Arc<Index>> {
        self.index.read().ok().and_then(|index| index.clone())
    }

    /// Asks for a fresh status soon.
    pub(crate) fn touch(&self) {
        self.stale.notify_one();
    }

    pub(crate) fn set_counts(&self, counts: reader::Counts) {
        let mut slot = locked(&self.counts);
        if *slot != counts {
            *slot = counts;
            drop(slot);
            self.touch();
        }
    }

    pub(crate) fn set_problem(&self, problem: Option<String>) {
        let mut slot = locked(&self.problem);
        if *slot != problem {
            *slot = problem;
            drop(slot);
            self.touch();
        }
    }

    /// New pieces went in: the smart search thread has work.
    pub(crate) fn fed(&self) {
        self.smart.kick();
        self.touch();
    }

    pub(crate) fn paused(&self) -> watch::Receiver<bool> {
        self.paused.subscribe()
    }

    /// The reader asked the server for one more page of messages.
    pub(crate) fn count_page_request(&self) {
        self.page_requests.fetch_add(1, Ordering::Relaxed);
    }

    /// The status as it is now. Reads the index, so call it on a thread
    /// that may block.
    fn status_now(&self) -> SearchStatus {
        let settings = self.settings();
        let mut status = SearchStatus {
            on: settings.on,
            paused: *self.paused.borrow(),
            problem: locked(&self.problem).clone(),
            ..SearchStatus::default()
        };
        let (mut done, mut waiting) = (0, 0);
        if let Some(index) = self.index() {
            match index.stats() {
                Ok(stats) => {
                    status.messages = stats.messages;
                    status.bytes = stats.file_bytes;
                    done = stats.embedded;
                    waiting = stats.waiting;
                }
                Err(error) => status.problem = Some(error.user_message()),
            }
            status.docs = index
                .source_ids(PieceKind::Doc)
                .map(|docs| docs.len() as u64)
                .unwrap_or_default();
            let counts = *locked(&self.counts);
            status.chats = counts.chats;
            status.chats_done = counts.chats_done;
            status.unreadable = counts.unreadable;
        }
        status.smart = self.smart.status(settings.smart, done, waiting);
        status
    }

    /// Sends the status as it is right now, if it changed.
    async fn publish(self: &Arc<Self>) {
        let search = self.clone();
        let Ok(now) = tokio::task::spawn_blocking(move || search.status_now()).await else {
            return;
        };
        self.channels.search.send_if_modified(|old| {
            let changed = *old != now;
            if changed {
                *old = now;
            }
            changed
        });
    }

    /// Sends the status whenever something asked for it, but not too often.
    fn start_publisher(self: &Arc<Self>) {
        let me = Arc::downgrade(self);
        let stale = self.stale.clone();
        let task = tokio::spawn(async move {
            loop {
                let Some(search) = me.upgrade() else { return };
                search.publish().await;
                drop(search);
                stale.notified().await;
                tokio::time::sleep(STATUS_EVERY).await;
            }
        });
        if let Some(old) = locked(&self.publisher).replace(task) {
            old.abort();
        }
    }

    /// Opens the index and starts the background work, when search is on.
    async fn open(self: &Arc<Self>, session: &Arc<Session>) {
        if !self.settings().on {
            // Nobody will read them: the keys that came since the session
            // started are let go.
            locked(&session.early_keys).take();
        }
        // A call that waited while the person signed out opens nothing.
        if self.ended.load(Ordering::SeqCst) || !self.settings().on || self.index().is_some() {
            self.touch();
            return;
        }
        let (dir, key) = (self.dir.clone(), *locked(&self.key));
        let opened = blocking(move || Index::open_or_rebuild(dir, &key)).await;
        let index = match opened {
            Ok(index) => Arc::new(index),
            Err(error) => {
                self.set_problem(Some(error.to_string()));
                return;
            }
        };
        self.set_problem(None);
        if let Ok(mut slot) = self.index.write() {
            *slot = Some(index.clone());
        }

        // The reader is a task of the session, so it ends with it. It can
        // also be stopped alone (search turned off, index built again).
        let reader = reader::Reader::new(session.clone(), index.clone(), self.clone());
        let (stop, registration) = AbortHandle::new_pair();
        let (ended, has_ended) = oneshot::channel::<()>();
        session.spawn(async move {
            let _ = Abortable::new(reader.run(), registration).await;
            drop(ended);
        });
        if let Some((old, _)) = locked(&self.reader).replace((stop, has_ended)) {
            old.abort();
        }
        if self.settings().smart {
            self.smart.start(&index);
        }
        self.touch();
    }

    /// Stops the smart search thread and waits for it, but only a moment.
    ///
    /// The thread ends within a fraction of a second, also in the middle
    /// of a download, and also when the server has stopped answering. Only
    /// loading the model into memory cannot be interrupted: a thread that
    /// is there is let go. It ends by itself, and it can change nothing
    /// any more (see `smart.rs`).
    async fn stop_smart(&self) {
        let Some(thread) = self.smart.stop() else {
            return;
        };
        let give_up = tokio::time::Instant::now() + SMART_STOP_WAIT;
        while !thread.is_finished() && tokio::time::Instant::now() < give_up {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        if thread.is_finished() {
            let _ = thread.join();
        } else {
            tracing::debug!("the smart search thread is still busy: it is let go");
        }
    }

    /// Deletes the language model from the disk. Tried a few times: a
    /// thread that was let go may hold a file for a moment longer.
    async fn delete_model(&self) -> Result<()> {
        let mut tries = 0;
        loop {
            let smart = self.smart.clone();
            match blocking(move || smart.delete_model()).await {
                Ok(()) => return Ok(()),
                Err(error) if tries >= 3 => return Err(error),
                Err(_) => {
                    tries += 1;
                    tokio::time::sleep(Duration::from_millis(400)).await;
                }
            }
        }
    }

    /// Stops the background work and closes the index. After this nothing
    /// holds the files.
    async fn close(&self) {
        let reader = locked(&self.reader).take();
        if let Some((stop, has_ended)) = reader {
            stop.abort();
            let _ = has_ended.await;
        }
        self.stop_smart().await;
        let index = self.index.write().ok().and_then(|mut slot| slot.take());
        let Some(mut index) = index else { return };
        let _ = index.set_embedder(None);
        // A write that was already on its way finishes first.
        for _ in 0..200 {
            match Arc::try_unwrap(index) {
                Ok(index) => {
                    let _ = tokio::task::spawn_blocking(move || index.close()).await;
                    break;
                }
                Err(still_used) => {
                    index = still_used;
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
            }
        }
        self.set_counts(reader::Counts::default());
    }

    /// Ends everything for good (quit, sign-out).
    pub(crate) async fn shut(&self) {
        // First, so it does not wait for the lock below.
        if let Some(cleaner) = locked(&self.cleaner).take() {
            cleaner.abort();
        }
        let _guard = self.change.lock().await;
        self.ended.store(true, Ordering::SeqCst);
        self.close().await;
        if let Some(publisher) = locked(&self.publisher).take() {
            publisher.abort();
        }
        if let Some(cleaner) = locked(&self.cleaner).take() {
            cleaner.abort();
        }
    }

    async fn delete_files(&self) -> Result<()> {
        let dir = self.dir.clone();
        blocking(move || Index::delete_files(dir)).await
    }

    /// Search is off: nothing of the index stays on this device. Deletes
    /// the index files; the remembered choice stays. If a file cannot be
    /// deleted now (another program holds it), this is tried again in
    /// the background until it works, search is turned on, or the app
    /// ends. Call it with the `change` lock held.
    async fn delete_while_off(self: &Arc<Self>) -> Result<()> {
        let result = self.delete_files().await;
        if result.is_err() {
            self.delete_later();
        }
        result
    }

    fn delete_later(self: &Arc<Self>) {
        let me = Arc::downgrade(self);
        let task = tokio::spawn(async move {
            let mut tries = 0;
            loop {
                tries += 1;
                tokio::time::sleep(clean_wait(tries)).await;
                let Some(search) = me.upgrade() else { return };
                let _guard = search.change.lock().await;
                // The person turned search on again: the files are wanted.
                if search.ended.load(Ordering::SeqCst)
                    || search.settings().on
                    || search.index().is_some()
                {
                    return;
                }
                match search.delete_files().await {
                    Ok(()) => {
                        tracing::debug!(tries, "the index files are deleted now");
                        return;
                    }
                    Err(error) => {
                        tracing::debug!(%error, tries, "the index files are still there");
                    }
                }
            }
        });
        if let Some(old) = locked(&self.cleaner).replace(task) {
            old.abort();
        }
    }
}

impl Drop for Search {
    fn drop(&mut self) {
        // Best effort when nobody called `shut`.
        if let Some((stop, _)) = locked(&self.reader).take() {
            stop.abort();
        }
        if let Some(publisher) = locked(&self.publisher).take() {
            publisher.abort();
        }
        if let Some(cleaner) = locked(&self.cleaner).take() {
            cleaner.abort();
        }
        let _ = self.smart.stop();
    }
}

/// True for an id that cannot be the id of a doc: it is empty, or it
/// looks like the id of a room. Chats are kept in the index under their
/// room id, so a doc with such an id would take the place of a chat.
fn is_bad_doc_id(id: &str) -> bool {
    let id = id.trim();
    id.is_empty() || id.starts_with('!')
}

fn hit_from(hit: Hit) -> SearchHit {
    let by_meaning = hit.why == Why::Meaning;
    let snippet = hit
        .snippet
        .into_iter()
        .map(|part| SearchSnippetPart {
            text: part.text,
            hit: part.hit,
        })
        .collect();
    SearchHit {
        snippet,
        score: hit.score,
        by_meaning,
        ..hit_of_piece(hit.piece)
    }
}

/// How long the line of a piece without snippet marks is, in characters.
const LINE_CHARS: usize = 150;

/// The start of a text as one short line.
fn short_line(text: &str) -> String {
    let flat = text.split_whitespace().collect::<Vec<_>>().join(" ");
    match flat.char_indices().nth(LINE_CHARS) {
        Some((cut, _)) => {
            // End at a whole word when there is one near.
            let head = &flat[..cut];
            let head = match head.rfind(' ') {
                Some(space) if space > cut / 2 => &head[..space],
                _ => head,
            };
            format!("{}…", head.trim_end())
        }
        None => flat,
    }
}

/// A piece as a hit with no snippet marks: the start of its text.
fn hit_of_piece(piece: Piece) -> SearchHit {
    let start = short_line(&piece.text);
    SearchHit {
        is_doc: piece.kind == PieceKind::Doc,
        id: piece.id,
        source_id: piece.source_id,
        source_title: piece.source_title,
        anchor: piece.anchor,
        author_id: piece.author_id,
        author_name: piece.author_name,
        time_ms: piece.time_ms,
        snippet: vec![SearchSnippetPart {
            text: start,
            hit: false,
        }],
        score: 0.0,
        by_meaning: false,
    }
}

/// The blocks of a doc, for the index. Every block gets the id of the
/// top-level block it is in as its anchor (an item deep in a list points
/// at the list item at the top): the app scrolls to top-level blocks.
fn doc_blocks(body_json: &str) -> wren_index::Result<Vec<DocBlock>> {
    if body_json.trim().is_empty() {
        return Ok(Vec::new());
    }
    let value: serde_json::Value = serde_json::from_str(body_json)
        .map_err(|e| IndexError::Invalid(format!("the doc is not valid JSON: {e}")))?;
    let root = value.get("document").unwrap_or(&value);
    let Some(top) = root.get("children").and_then(|c| c.as_array()) else {
        return blocks_from_editor_json(body_json);
    };
    let mut blocks = Vec::new();
    for child in top {
        let anchor = child.get("id").and_then(|id| id.as_str()).unwrap_or("");
        for mut block in blocks_from_editor_json(&child.to_string())? {
            if !anchor.is_empty() {
                block.anchor = anchor.to_owned();
            }
            blocks.push(block);
        }
    }
    Ok(blocks)
}

fn key_of(bytes: &[u8]) -> Result<[u8; KEY_LEN]> {
    bytes
        .try_into()
        .map_err(|_| WrenError::invalid("the search key must be 32 bytes"))
}

fn query_from(query: SearchQuery) -> Query {
    let mut kinds = Vec::new();
    if query.messages != query.docs {
        kinds.push(if query.docs {
            PieceKind::Doc
        } else {
            PieceKind::Message
        });
    }
    Query {
        text: query.text,
        kinds,
        source_ids: query.source_ids,
        author_ids: query.author_ids,
        from_ms: query.from_ms,
        to_ms: query.to_ms,
        limit: query.limit,
    }
}

impl WrenCore {
    fn search_state(&self) -> Option<Arc<Search>> {
        self.inner.search.read().ok().and_then(|s| s.clone())
    }

    /// The search, or a plain "not started" error.
    fn search_or_err(&self) -> Result<Arc<Search>> {
        self.search_state().ok_or_else(|| WrenError::Search {
            message: "Search is still starting. Try again in a moment.".to_owned(),
        })
    }

    /// Starts search for the signed-in account: opens the index in
    /// `<data folder>/search` (or makes it), feeds it from the chats in
    /// the background, and keeps it up to date. Call it once after
    /// sign-in. Calling it again does nothing.
    ///
    /// Whether search is on, and whether smart search is on, is
    /// remembered in that folder. A new account starts with search on and
    /// smart search off.
    pub async fn search_start(&self, setup: SearchSetup) -> Result<()> {
        crate::boxed(async move {
            let _guard = self.inner.search_lock.lock().await;
            // Asked for under the lock: a sign-out that ran while this
            // call waited has taken the session away, and then nothing
            // is opened.
            let session = self.session()?;
            if self.search_state().is_some() {
                return Ok(());
            }
            let knobs = locked(&self.inner.search_knobs).clone();
            let search = Search::new(
                &self.inner.config.data_dir,
                self.inner.channels.clone(),
                setup,
                knobs,
            )?;
            if let Ok(mut slot) = self.inner.search.write() {
                *slot = Some(search.clone());
            }
            search.start_publisher();
            let _change = search.change.lock().await;
            // Smart search is off: no model stays on the disk. This also
            // clears what an account that signed out left behind.
            if !search.settings().smart {
                let smart = search.smart.clone();
                let _ = tokio::task::spawn_blocking(move || smart.delete_model()).await;
            }
            // Search is off: no index stays on the disk either. Files can
            // be left from a delete that did not work when it was turned
            // off, or from a copy of the folder.
            if !search.settings().on {
                if let Err(error) = search.delete_while_off().await {
                    tracing::warn!(%error, "could not delete the index files; trying again later");
                }
            }
            search.open(&session).await;
            // Whoever watches the status after this sees the real one first.
            search.publish().await;
            Ok(())
        })
        .await
    }

    /// Stops search and closes the index. The files stay.
    pub(crate) async fn search_stop(&self) {
        let _guard = self.inner.search_lock.lock().await;
        let search = self.inner.search.write().ok().and_then(|mut s| s.take());
        if let Some(search) = search {
            search.shut().await;
        }
        self.inner
            .channels
            .search
            .send_replace(SearchStatus::default());
    }

    /// For tests. Sets, for the next [`search_start`](WrenCore::search_start):
    /// where the language model is downloaded from, and how many missing
    /// keys of one chat are remembered by name.
    #[doc(hidden)]
    pub fn search_test_knobs(&self, model_host: Option<String>, max_named_keys: Option<usize>) {
        *locked(&self.inner.search_knobs) = Knobs {
            model_host,
            max_named_keys,
        };
    }

    /// For tests. How many pages of messages search asked the server for
    /// since it was started.
    #[doc(hidden)]
    pub fn search_page_requests(&self) -> u64 {
        self.search_state()
            .map(|search| search.page_requests.load(Ordering::Relaxed))
            .unwrap_or_default()
    }

    /// What the index holds and does. The state now comes first, then
    /// every change.
    pub fn search_status(&self) -> WrenStream<SearchStatus> {
        Box::pin(WatchStream::new(self.inner.channels.search.subscribe()))
    }

    /// Finds messages and docs. Works offline and sends nothing out. An
    /// empty text gives no hits; so does a search while search is off.
    pub async fn search(&self, query: SearchQuery) -> Result<SearchResults> {
        crate::boxed(async move {
            let search = self.search_or_err()?;
            let Some(index) = search.index() else {
                return Ok(SearchResults::default());
            };
            if query.text.trim().is_empty() {
                return Ok(SearchResults::default());
            }
            search.smart.used();
            let query = query_from(query);
            let results = blocking(move || index.search(&query)).await?;
            let mut hits: Vec<SearchHit> = results.hits.into_iter().map(hit_from).collect();
            self.name_chats(hits.iter_mut());
            Ok(SearchResults {
                hits,
                used_meaning: results.used_meaning,
                waiting: results.waiting,
            })
        })
        .await
    }

    /// The pieces that best answer a question, as texts for an AI to
    /// read, best first and cut to a size that fits a prompt.
    ///
    /// `query.text` is the question. Its filters (chats and docs, people,
    /// time, kind) pick what is found. A found chat message comes with
    /// the lines around it from the same chat, by anyone and from any
    /// time: an answer says little without the question before it.
    /// `query.limit` is not used. `utc_offset_minutes` is the person's
    /// clock (Malaysia: 480), for the dates in the texts.
    pub async fn search_sources(
        &self,
        query: SearchQuery,
        utc_offset_minutes: i32,
    ) -> Result<Vec<SearchSource>> {
        crate::boxed(async move {
            let search = self.search_or_err()?;
            let Some(index) = search.index() else {
                return Ok(Vec::new());
            };
            if query.text.trim().is_empty() {
                return Ok(Vec::new());
            }
            search.smart.used();
            // How many pieces are read is the index's choice, not the
            // length of a result list.
            let query = Query {
                limit: 0,
                ..query_from(query)
            };
            let options = ContextOptions {
                utc_offset_minutes,
                ..ContextOptions::default()
            };
            let mut sources: Vec<SearchSource> = blocking(move || {
                let blocks = index.context_for(&query, options)?;
                let ids: Vec<String> = blocks.iter().map(|b| b.piece_id.clone()).collect();
                let pieces = index.pieces(&ids)?;
                Ok(blocks
                    .into_iter()
                    .filter_map(|block| {
                        let piece = pieces.iter().find(|p| p.id == block.piece_id)?.clone();
                        Some(SearchSource {
                            number: block.number,
                            title: block.title,
                            kind: block.kind,
                            text: block.text,
                            hit: hit_of_piece(piece),
                        })
                    })
                    .collect())
            })
            .await?;
            self.name_chats(sources.iter_mut().map(|source| &mut source.hit));
            Ok(sources)
        })
        .await
    }

    /// Gives message hits the name their chat has now. The index keeps the
    /// name from when the message went in: the chat may have been renamed
    /// since, or its name was not known yet.
    fn name_chats<'a>(&self, hits: impl Iterator<Item = &'a mut SearchHit>) {
        let Ok(session) = self.session() else {
            return;
        };
        let mut names: HashMap<String, Option<String>> = HashMap::new();
        for hit in hits.filter(|hit| !hit.is_doc) {
            let name = names.entry(hit.source_id.clone()).or_insert_with(|| {
                let room_id = matrix_sdk::ruma::RoomId::parse(&hit.source_id).ok()?;
                let room = session.client.get_room(&room_id)?;
                Some(reader::title_of(&room)).filter(|name| !name.is_empty())
            });
            if let Some(name) = name {
                hit.source_title = name.clone();
            }
        }
    }

    /// Off deletes the index from this device and remembers the choice.
    /// On builds it again from the chats; the app feeds the docs again.
    pub async fn search_set_on(&self, on: bool) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let search = self.search_or_err()?;
            let _guard = search.change.lock().await;
            search.save_settings(|s| s.on = on)?;
            if on {
                search.open(&session).await;
            } else {
                search.close().await;
                search.set_problem(None);
                search.touch();
                // If a file cannot be deleted now, this says so, and the
                // delete is tried again in the background and at every
                // start of the app.
                search.delete_while_off().await?;
            }
            search.touch();
            Ok(())
        })
        .await
    }

    /// Is search on? False also when it was never started.
    pub fn search_is_on(&self) -> bool {
        self.search_state().is_some_and(|s| s.settings().on)
    }

    /// The key the index file gets from now on: 32 bytes.
    ///
    /// The app forgets the key when search is turned off, so that nobody
    /// can read an index file that was left behind. Before it turns search
    /// on again it makes a new key and gives it here. While the index is
    /// open its key cannot change: then only the same key is taken.
    pub async fn search_new_key(&self, key: Vec<u8>) -> Result<()> {
        crate::boxed(async move {
            let search = self.search_or_err()?;
            let key = key_of(&key)?;
            let _guard = search.change.lock().await;
            let mut now = locked(&search.key);
            if search.index().is_some() && *now != key {
                return Err(WrenError::invalid(
                    "the search key cannot change while search is on",
                ));
            }
            *now = key;
            Ok(())
        })
        .await
    }

    /// Stops and starts the background work: reading old messages and
    /// smart search. New messages still go in, and search still works. A
    /// pause ends when the app is closed.
    pub async fn search_set_paused(&self, paused: bool) -> Result<()> {
        crate::boxed(async move {
            let search = self.search_or_err()?;
            search.paused.send_replace(paused);
            search.smart.set_paused(paused);
            search.touch();
            Ok(())
        })
        .await
    }

    /// Throws the index away and builds it again from the chats. The app
    /// feeds the docs again.
    pub async fn search_rebuild(&self) -> Result<()> {
        crate::boxed(async move {
            let session = self.session()?;
            let search = self.search_or_err()?;
            let _guard = search.change.lock().await;
            if !search.settings().on {
                return Ok(());
            }
            search.close().await;
            search.delete_files().await?;
            search.open(&session).await;
            Ok(())
        })
        .await
    }

    /// On: gets the language model (about 479 MB, once; a download that
    /// stopped goes on where it was) and then makes everything findable
    /// by meaning, in the background. Off: stops, and deletes the model
    /// from this device. The choice is remembered.
    ///
    /// Returns at once. Follow [`search_status`](WrenCore::search_status).
    pub async fn search_set_smart(&self, on: bool) -> Result<()> {
        crate::boxed(async move {
            let search = self.search_or_err()?;
            let _guard = search.change.lock().await;
            search.save_settings(|s| s.smart = on)?;
            if on {
                // A second call while it runs changes nothing: `start`
                // never makes a second thread, so never a second download.
                if let Some(index) = search.index() {
                    search.smart.start(&index);
                }
            } else {
                search.stop_smart().await;
                if let Some(index) = search.index() {
                    blocking(move || index.set_embedder(None).map(|_| ())).await?;
                }
                search.delete_model().await?;
            }
            search.touch();
            Ok(())
        })
        .await
    }

    /// Which of these docs the index does not have in this version. Ask
    /// before reading doc texts, then feed only the docs named here.
    /// Empty while search is off.
    pub async fn search_docs_to_feed(&self, docs: Vec<DocStamp>) -> Result<Vec<String>> {
        crate::boxed(async move {
            let search = self.search_or_err()?;
            let Some(index) = search.index() else {
                return Ok(Vec::new());
            };
            blocking(move || {
                let mut need = Vec::new();
                for doc in docs {
                    if index.get_mark(&doc.id)?.as_deref() != Some(doc.stamp.as_str()) {
                        need.push(doc.id);
                    }
                }
                Ok(need)
            })
            .await
        })
        .await
    }

    /// Puts one doc into the index, in place of what the index had of it.
    /// Parts that did not change are not worked on again.
    pub async fn search_feed_doc(&self, doc: DocFeed) -> Result<()> {
        crate::boxed(async move {
            let search = self.search_or_err()?;
            let Some(index) = search.index() else {
                return Ok(());
            };
            // Before anything is written: a doc may never stand where a
            // chat stands.
            if is_bad_doc_id(&doc.id) {
                return Err(WrenError::invalid("this is not the id of a doc"));
            }
            blocking(move || {
                let blocks = doc_blocks(&doc.body_json)?;
                let info = DocInfo {
                    doc_id: doc.id.clone(),
                    title: doc.title,
                    author_id: doc.author_id,
                    author_name: doc.author_name,
                    time_ms: doc.time_ms,
                };
                index.replace_source(&doc.id, &doc_pieces(&info, &blocks))?;
                index.set_mark(&doc.id, &doc.stamp)
            })
            .await?;
            search.fed();
            Ok(())
        })
        .await
    }

    /// Says which docs the person can open right now. Every other doc
    /// leaves the index (it was deleted, or the person lost access).
    /// Gives back how many docs were removed.
    pub async fn search_keep_docs(&self, doc_ids: Vec<String>) -> Result<u32> {
        crate::boxed(async move {
            let search = self.search_or_err()?;
            let Some(index) = search.index() else {
                return Ok(0);
            };
            let removed = blocking(move || {
                let mut removed = 0;
                for id in index.source_ids(PieceKind::Doc)? {
                    if !doc_ids.contains(&id) {
                        index.delete_source(&id)?;
                        removed += 1;
                    }
                }
                Ok(removed)
            })
            .await?;
            if removed > 0 {
                search.touch();
            }
            Ok(removed)
        })
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_are_kept_and_a_broken_file_means_the_defaults() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(Settings::load(dir.path()), Settings::default());
        assert!(Settings::default().on && !Settings::default().smart);

        let chosen = Settings {
            on: false,
            smart: true,
        };
        chosen.save(dir.path()).unwrap();
        assert_eq!(Settings::load(dir.path()), chosen);

        // A file from a version that knew fewer settings.
        std::fs::write(dir.path().join(SETTINGS_FILE), b"{}").unwrap();
        assert_eq!(Settings::load(dir.path()), Settings::default());
        std::fs::write(dir.path().join(SETTINGS_FILE), b"not json").unwrap();
        assert_eq!(Settings::load(dir.path()), Settings::default());
    }

    #[test]
    fn a_doc_id_that_looks_like_a_room_id_is_refused() {
        assert!(is_bad_doc_id(""));
        assert!(is_bad_doc_id("   "));
        assert!(is_bad_doc_id("!abc:wren.test"));
        assert!(is_bad_doc_id("  !abc:wren.test"));
        assert!(!is_bad_doc_id("doc-1"));
        assert!(!is_bad_doc_id("0b1e7c3a-5d2f-4c1b-9a51-6d8f0c2e4a7b"));
        assert!(!is_bad_doc_id("$event:wren.test"));
    }

    #[test]
    fn deleting_the_files_is_tried_again_later_and_later() {
        assert_eq!(clean_wait(1), FIRST_CLEAN_WAIT);
        assert_eq!(clean_wait(2), FIRST_CLEAN_WAIT * 2);
        assert_eq!(clean_wait(60), MAX_CLEAN_WAIT);
    }

    fn setup(dir: &Path) -> SearchSetup {
        SearchSetup {
            key: vec![7; KEY_LEN],
            model_dir: dir.join("model"),
            embedder: None,
            page_size: 0,
        }
    }

    fn channels() -> Arc<Channels> {
        Arc::new(Channels::for_tests())
    }

    #[tokio::test]
    async fn files_that_cannot_be_deleted_while_search_is_off_are_deleted_later() {
        let data = tempfile::tempdir().unwrap();
        let dir = data.path().join(SEARCH_DIR);
        std::fs::create_dir_all(&dir).unwrap();
        Settings {
            on: false,
            smart: false,
        }
        .save(&dir)
        .unwrap();
        // Something that cannot be deleted as a file stands where the
        // index file is: a folder. The other files can go.
        let stuck = dir.join(wren_index::INDEX_FILE_NAME);
        std::fs::create_dir(&stuck).unwrap();

        let search = Search::new(
            data.path(),
            channels(),
            setup(data.path()),
            Knobs::default(),
        )
        .unwrap();
        {
            let _change = search.change.lock().await;
            assert!(search.delete_while_off().await.is_err());
        }
        // Some tries later it is still there, and the task still tries.
        tokio::time::sleep(FIRST_CLEAN_WAIT * 4).await;
        assert!(stuck.exists());
        assert!(locked(&search.cleaner)
            .as_ref()
            .is_some_and(|t| !t.is_finished()));

        // Now it can be deleted: a file, as the index is.
        std::fs::remove_dir(&stuck).unwrap();
        std::fs::write(&stuck, b"old index").unwrap();
        let gone = async {
            while stuck.exists() {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        };
        tokio::time::timeout(Duration::from_secs(20), gone)
            .await
            .expect("the file is deleted on a later try");
        // The remembered choice stays.
        assert!(!Settings::load(&dir).on);
    }

    #[tokio::test]
    async fn the_later_delete_stops_when_search_is_turned_on_again() {
        let data = tempfile::tempdir().unwrap();
        let dir = data.path().join(SEARCH_DIR);
        std::fs::create_dir_all(&dir).unwrap();
        let stuck = dir.join(wren_index::INDEX_FILE_NAME);
        std::fs::create_dir(&stuck).unwrap();

        let search = Search::new(
            data.path(),
            channels(),
            setup(data.path()),
            Knobs::default(),
        )
        .unwrap();
        search.save_settings(|s| s.on = false).unwrap();
        {
            let _change = search.change.lock().await;
            assert!(search.delete_while_off().await.is_err());
        }
        // On again: what is there now is the index the person wants.
        search.save_settings(|s| s.on = true).unwrap();
        std::fs::remove_dir(&stuck).unwrap();
        std::fs::write(&stuck, b"a new index").unwrap();
        let ended = async {
            loop {
                if locked(&search.cleaner)
                    .as_ref()
                    .is_none_or(|t| t.is_finished())
                {
                    return;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        };
        tokio::time::timeout(Duration::from_secs(20), ended)
            .await
            .expect("the task ends");
        assert!(stuck.exists());
    }

    #[test]
    fn doc_parts_point_at_the_top_level_block_they_are_in() {
        let body = serde_json::json!({ "document": { "type": "page", "children": [
            { "id": "h1", "type": "heading", "data": { "level": 1, "delta": [{ "insert": "Leave" }] } },
            { "id": "list", "type": "bulleted_list", "data": { "delta": [{ "insert": "Kinds of leave" }] },
              "children": [
                { "id": "deep", "type": "bulleted_list", "data": { "delta": [{ "insert": "Sick leave" }] } },
              ] },
            { "type": "paragraph", "data": { "delta": [{ "insert": "No id here" }] } },
            { "id": "pic", "type": "image", "data": { "url": "x" } },
        ] } })
        .to_string();
        let blocks = doc_blocks(&body).unwrap();
        let seen: Vec<(&str, &str, u8)> = blocks
            .iter()
            .map(|b| (b.anchor.as_str(), b.text.as_str(), b.heading))
            .collect();
        assert_eq!(
            seen,
            [
                ("h1", "Leave", 1),
                ("list", "Kinds of leave", 0),
                ("list", "Sick leave", 0),
                ("", "No id here", 0),
            ]
        );
        assert!(doc_blocks("").unwrap().is_empty());
        assert!(doc_blocks("  ").unwrap().is_empty());
        assert!(doc_blocks("{not json").is_err());
        assert!(doc_blocks(r#"{"document":{"type":"page"}}"#)
            .unwrap()
            .is_empty());
    }

    #[test]
    fn a_source_row_is_one_short_line() {
        assert_eq!(short_line("  two\n lines  "), "two lines");
        let long = "word ".repeat(100);
        let line = short_line(&long);
        assert!(line.ends_with("word…"), "{line}");
        assert!(line.chars().count() <= LINE_CHARS + 1);
        // One very long word is cut anyway.
        let line = short_line(&"x".repeat(400));
        assert_eq!(line.chars().count(), LINE_CHARS + 1);
        // Not only plain letters.
        let line = short_line(&"é".repeat(400));
        assert_eq!(line.chars().count(), LINE_CHARS + 1);
    }

    #[test]
    fn a_query_asks_for_one_kind_only_when_one_is_named() {
        let both = query_from(SearchQuery {
            text: "x".into(),
            ..SearchQuery::default()
        });
        assert!(both.kinds.is_empty());
        let all = query_from(SearchQuery {
            messages: true,
            docs: true,
            ..SearchQuery::default()
        });
        assert!(all.kinds.is_empty());
        let docs = query_from(SearchQuery {
            docs: true,
            ..SearchQuery::default()
        });
        assert_eq!(docs.kinds, [PieceKind::Doc]);
        let messages = query_from(SearchQuery {
            messages: true,
            ..SearchQuery::default()
        });
        assert_eq!(messages.kinds, [PieceKind::Message]);
    }

    #[test]
    fn a_piece_becomes_a_hit_that_opens_the_right_place() {
        let hit = hit_of_piece(Piece {
            id: "doc-1#3".into(),
            kind: PieceKind::Doc,
            source_id: "doc-1".into(),
            source_title: "Handbook".into(),
            anchor: "block-9".into(),
            author_id: "@aina:wren.test".into(),
            author_name: "Aina".into(),
            time_ms: 5,
            text: "x".repeat(500),
            context: "Handbook › Leave".into(),
        });
        assert!(hit.is_doc);
        assert_eq!(hit.source_id, "doc-1");
        assert_eq!(hit.anchor, "block-9");
        assert_eq!(hit.snippet.len(), 1);
        assert_eq!(hit.snippet[0].text.chars().count(), LINE_CHARS + 1);
    }
}
