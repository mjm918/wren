//! The index itself: open, store, remove, and the queue of pieces that
//! wait for their meaning numbers. Searching is in `search.rs`.

use std::{
    collections::{HashMap, HashSet},
    fs, io,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex, MutexGuard, RwLock,
    },
};

use rusqlite::{params, Connection, OptionalExtension, Transaction};
use sha2::{Digest, Sha256};

use crate::{
    db::{self, Side, KEY_LEN, MAX_PARTS},
    embed::{pack, EmbedFor, Embedder},
    error::{IndexError, Result},
    text,
    types::{Embedded, Piece, PieceKind, Progress, Stats, Waiting},
};

/// Name of the index file inside the folder given to [`Index::open`]. Two
/// more files with `-wal` and `-shm` at the end sit next to it while the
/// index is open. All three are encrypted or hold no text.
pub const INDEX_FILE_NAME: &str = "wren-index.db";

/// A long text is cut into parts of about this many words, and every part
/// gets its own meaning numbers. The model reads about 128 word pieces at
/// once, which is 80-100 English words.
pub const PART_WORDS: usize = 80;

/// How many pieces [`Index::embed_waiting`] hands to the model at a time.
const EMBED_STEP: usize = 64;

/// `piece.state`: waits for its meaning numbers.
const WAITING: i64 = 0;
/// `piece.state`: has its meaning numbers.
const DONE: i64 = 1;
/// `piece.state`: has nothing to turn into numbers (empty text).
const NOTHING: i64 = 2;

/// The search index of one account on this device.
///
/// One encrypted file. Safe to share between threads (`Arc<Index>`):
/// writes wait for each other, and a search does not wait for a write.
/// See the crate docs for how to use it.
pub struct Index {
    dir: PathBuf,
    pub(crate) write: Mutex<Connection>,
    pub(crate) read: Mutex<Connection>,
    pub(crate) embedder: RwLock<Option<Arc<dyn Embedder>>>,
    /// True while a background thread loads the model for a search.
    pub(crate) warming: Arc<std::sync::atomic::AtomicBool>,
    started_empty: bool,
}

impl std::fmt::Debug for Index {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Index").field("dir", &self.dir).finish()
    }
}

/// Locks, and keeps going if another thread died while it held the lock.
/// A connection is still fine then: its open work was rolled back.
pub(crate) fn lock(mutex: &Mutex<Connection>) -> MutexGuard<'_, Connection> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// A number that changes when the text the model reads changes.
fn stamp_of(piece: &Piece) -> i64 {
    let mut hasher = Sha256::new();
    hasher.update(piece.context.as_bytes());
    hasher.update([0]);
    hasher.update(piece.text.as_bytes());
    let hash = hasher.finalize();
    i64::from_le_bytes(hash[..8].try_into().unwrap_or([0; 8]))
}

/// The range of vector row ids that belong to one piece.
fn vector_ids(piece: i64) -> (i64, i64) {
    (piece * MAX_PARTS, piece * MAX_PARTS + MAX_PARTS - 1)
}

impl Index {
    /// Opens the index in `dir`, or makes a new one. `dir` is made if it
    /// is missing.
    ///
    /// `key` is 32 random bytes. Make them once (with the system's random
    /// source), keep them in the app's vault, and pass the same key every
    /// time. The whole file is encrypted with it (SQLCipher, AES-256).
    ///
    /// - A wrong key gives [`IndexError::WrongKey`] and changes nothing.
    /// - An index written by an older or newer layout
    ///   ([`SCHEMA_VERSION`](crate::SCHEMA_VERSION)) is thrown away and
    ///   started new. [`started_empty`](Index::started_empty) then says
    ///   `true`, and all marks are gone, so the app feeds everything again.
    pub fn open(dir: impl AsRef<Path>, key: &[u8; KEY_LEN]) -> Result<Index> {
        let dir = dir.as_ref().to_path_buf();
        fs::create_dir_all(&dir)?;
        let path = dir.join(INDEX_FILE_NAME);

        let mut write = db::connect(&path, key, Side::Write)?;
        let mut started_empty = false;
        if db::is_empty(&write)? {
            db::create(&mut write)?;
            started_empty = true;
        } else if db::stored_version(&write)? != db::SCHEMA_VERSION {
            drop(write);
            Index::delete_files(&dir)?;
            write = db::connect(&path, key, Side::Write)?;
            db::create(&mut write)?;
            started_empty = true;
        } else {
            db::add_missing(&write)?;
        }
        let read = db::connect(&path, key, Side::Read)?;

        Ok(Index {
            dir,
            write: Mutex::new(write),
            read: Mutex::new(read),
            embedder: RwLock::new(None),
            warming: Arc::new(std::sync::atomic::AtomicBool::new(false)),
            started_empty,
        })
    }

    /// Like [`open`](Index::open), but when the file cannot be opened with
    /// this key (wrong key, or the file is damaged) it is deleted and a new
    /// empty index is made.
    ///
    /// This is safe: the index holds nothing that the chat store and the
    /// docs do not hold. Use it at app start, so a lost key or a broken
    /// file never blocks the user.
    pub fn open_or_rebuild(dir: impl AsRef<Path>, key: &[u8; KEY_LEN]) -> Result<Index> {
        match Index::open(&dir, key) {
            Err(IndexError::WrongKey) => {
                Index::delete_files(&dir)?;
                Index::open(&dir, key)
            }
            other => other,
        }
    }

    /// True when this open made a new, empty index: first start, layout
    /// change, or rebuilt after a wrong key. Everything must be fed again.
    pub fn started_empty(&self) -> bool {
        self.started_empty
    }

    /// The folder this index lives in.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Closes the index and writes everything into the one main file. The
    /// `-wal` and `-shm` files are gone after this. Dropping the index
    /// does the same, but cannot tell you about an error.
    pub fn close(self) -> Result<()> {
        let Index { write, read, .. } = self;
        let read = read.into_inner().unwrap_or_else(|p| p.into_inner());
        read.close().map_err(|(_, e)| IndexError::from(e))?;
        let write = write.into_inner().unwrap_or_else(|p| p.into_inner());
        write.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))?;
        write.close().map_err(|(_, e)| IndexError::from(e))?;
        Ok(())
    }

    /// Deletes the index files in `dir`. The index must not be open. Use
    /// it on sign-out, or to start over. Missing files are fine.
    pub fn delete_files(dir: impl AsRef<Path>) -> Result<()> {
        for suffix in ["", "-wal", "-shm"] {
            let path = dir.as_ref().join(format!("{INDEX_FILE_NAME}{suffix}"));
            match fs::remove_file(&path) {
                Ok(()) => {}
                Err(e) if e.kind() == io::ErrorKind::NotFound => {}
                Err(e) => return Err(e.into()),
            }
        }
        Ok(())
    }

    /// Removes every piece and every mark, and makes the file small again.
    /// The index stays open and keeps its model setting.
    pub fn clear(&self) -> Result<()> {
        let mut conn = lock(&self.write);
        let tx = conn.transaction()?;
        tx.execute_batch(
            r#"
            DELETE FROM vector;
            DELETE FROM piece;
            DELETE FROM source;
            DELETE FROM author;
            DELETE FROM mark;
            DELETE FROM gone;
            DELETE FROM early;
            DROP TABLE words;
            CREATE VIRTUAL TABLE words USING fts5(
                text, context,
                tokenize = "unicode61 remove_diacritics 2"
            );
            INSERT INTO words(words, rank) VALUES('secure-delete', 1);
            "#,
        )?;
        tx.commit()?;
        // Give the space back. If a search is running right now this can
        // fail; the file then stays big until the next clear. No harm.
        let _ = conn.execute_batch("VACUUM;");
        Ok(())
    }

    /// Gives back the memory the index holds for speed (up to about 70 MB
    /// after searches in a big index). Search is a bit slower once after
    /// this. Call it when search has not been used for a while, together
    /// with `LocalModel::unload`.
    pub fn trim_memory(&self) -> Result<()> {
        for conn in [&self.read, &self.write] {
            lock(conn).execute_batch("PRAGMA shrink_memory;")?;
        }
        Ok(())
    }

    /// Makes the file as small as it can be. Removed pieces are wiped at
    /// once, but their room in the file is only used again, not given
    /// back to the disk, until this is called.
    ///
    /// Worth calling after the first big pass of meaning numbers and after
    /// leaving a big room. Not needed otherwise. It rewrites the whole
    /// file: a few seconds for 100,000 pieces, and it needs free disk
    /// space of about the size of the file. Storing waits while it runs;
    /// searching goes on.
    pub fn compact(&self) -> Result<()> {
        let conn = lock(&self.write);
        conn.execute_batch("VACUUM;")?;
        // Fold the rewrite into the main file now and empty the log.
        conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))?;
        Ok(())
    }

    /// Counts about the index. Cheap enough to call for a settings page,
    /// not for every frame.
    pub fn stats(&self) -> Result<Stats> {
        let conn = lock(&self.read);
        let mut stats = Stats::default();
        {
            let mut stmt = conn
                .prepare_cached("SELECT kind, state, count(*) FROM piece GROUP BY kind, state")?;
            let mut rows = stmt.query([])?;
            while let Some(row) = rows.next()? {
                let kind: i64 = row.get(0)?;
                let state: i64 = row.get(1)?;
                let count = row.get::<_, i64>(2)? as u64;
                stats.pieces += count;
                match PieceKind::from_code(kind) {
                    PieceKind::Message => stats.messages += count,
                    PieceKind::Doc => stats.doc_parts += count,
                }
                match state {
                    WAITING => stats.waiting += count,
                    DONE => stats.embedded += count,
                    _ => {}
                }
            }
        }
        stats.sources =
            conn.query_row("SELECT count(*) FROM source", [], |r| r.get::<_, i64>(0))? as u64;
        stats.model_id = meta(&conn, "model")?;
        drop(conn);
        for suffix in ["", "-wal"] {
            let path = self.dir.join(format!("{INDEX_FILE_NAME}{suffix}"));
            stats.file_bytes += fs::metadata(path).map(|m| m.len()).unwrap_or(0);
        }
        Ok(stats)
    }

    /// Stores pieces. A piece with an id we already have replaces the old
    /// one. All of it happens, or none of it.
    ///
    /// Gives back how many pieces were new or changed. Passing the same
    /// piece again costs almost nothing and keeps its meaning numbers, so
    /// when in doubt, feed again.
    ///
    /// The words can be found as soon as this returns. The meaning numbers
    /// are made later by [`embed_waiting`](Index::embed_waiting).
    ///
    /// A piece needs an `id` and a `source_id`, or the call fails with
    /// [`IndexError::Invalid`]. Empty text is fine: the piece is kept but
    /// cannot be found.
    pub fn upsert(&self, pieces: &[Piece]) -> Result<usize> {
        let mut conn = lock(&self.write);
        let tx = conn.transaction()?;
        let mut numbers = Numbers::default();
        let mut changed = 0;
        for piece in pieces {
            if put(&tx, piece, &mut numbers)?.1 {
                changed += 1;
            }
        }
        tx.commit()?;
        Ok(changed)
    }

    /// Makes `pieces` the whole content of one source: stores them, and
    /// removes every other piece of that source. All or nothing.
    ///
    /// This is the call for docs: after a doc changed, cut it again with
    /// [`doc_pieces`](crate::doc_pieces) and pass the result. Parts that
    /// did not change keep their meaning numbers.
    ///
    /// Every piece must have this `source_id`. Gives back how many pieces
    /// were new, changed or removed.
    pub fn replace_source(&self, source_id: &str, pieces: &[Piece]) -> Result<usize> {
        if let Some(wrong) = pieces.iter().find(|p| p.source_id != source_id) {
            return Err(IndexError::Invalid(format!(
                "piece {} belongs to another source",
                wrong.id
            )));
        }
        let mut conn = lock(&self.write);
        let tx = conn.transaction()?;

        let mut old: HashMap<String, i64> = HashMap::new();
        if let Some(source) = source_number(&tx, source_id)? {
            let mut stmt = tx.prepare_cached("SELECT id, n FROM piece WHERE source = ?1")?;
            let mut rows = stmt.query([source])?;
            while let Some(row) = rows.next()? {
                old.insert(row.get(0)?, row.get(1)?);
            }
        }

        let mut numbers = Numbers::default();
        let mut changed = 0;
        let keep: HashSet<&str> = pieces.iter().map(|p| p.id.as_str()).collect();
        for piece in pieces {
            if put(&tx, piece, &mut numbers)?.1 {
                changed += 1;
            }
        }
        for (id, n) in &old {
            if !keep.contains(id.as_str()) {
                remove(&tx, *n)?;
                changed += 1;
            }
        }
        tidy(&tx)?;
        tx.commit()?;
        Ok(changed)
    }

    /// Removes pieces by id, at once: words, meaning numbers and text.
    /// Ids we do not have are skipped. Gives back how many were removed.
    pub fn delete(&self, ids: &[String]) -> Result<usize> {
        let mut conn = lock(&self.write);
        let tx = conn.transaction()?;
        let mut removed = 0;
        for id in ids {
            let n: Option<i64> = tx
                .prepare_cached("SELECT n FROM piece WHERE id = ?1")?
                .query_row([id], |row| row.get(0))
                .optional()?;
            tx.prepare_cached("DELETE FROM early WHERE id = ?1")?
                .execute([id])?;
            if let Some(n) = n {
                remove(&tx, n)?;
                removed += 1;
            }
        }
        if removed > 0 {
            tidy(&tx)?;
        }
        tx.commit()?;
        Ok(removed)
    }

    /// Removes everything of one room or doc, its mark, and what
    /// [`delete_for_good`](Index::delete_for_good) remembers of it. Call it when
    /// the user leaves a room, loses access to a doc, or a doc is deleted.
    /// Gives back how many pieces were removed.
    pub fn delete_source(&self, source_id: &str) -> Result<usize> {
        let mut conn = lock(&self.write);
        let tx = conn.transaction()?;
        let mut removed = 0;
        if let Some(source) = source_number(&tx, source_id)? {
            tx.execute(
                "DELETE FROM words WHERE rowid IN (SELECT n FROM piece WHERE source = ?1)",
                [source],
            )?;
            tx.execute("DELETE FROM vector WHERE source = ?1", [source])?;
            removed = tx.execute("DELETE FROM piece WHERE source = ?1", [source])?;
        }
        tx.execute("DELETE FROM mark WHERE source = ?1", [source_id])?;
        tx.execute("DELETE FROM gone WHERE source = ?1", [source_id])?;
        tx.execute("DELETE FROM early WHERE source = ?1", [source_id])?;
        tidy(&tx)?;
        tx.commit()?;
        Ok(removed)
    }

    /// The ids of all rooms (`PieceKind::Message`) or all docs
    /// (`PieceKind::Doc`) that have at least one piece in the index. Use
    /// it to find rooms and docs that should not be here any more.
    pub fn source_ids(&self, kind: PieceKind) -> Result<Vec<String>> {
        let conn = lock(&self.read);
        // A room holds only messages and a doc only doc parts, so one
        // piece tells the kind of its source.
        let mut stmt = conn.prepare_cached(
            "SELECT s.id FROM source s
             WHERE (SELECT p.kind FROM piece p WHERE p.source = s.n LIMIT 1) = ?1
             ORDER BY s.id",
        )?;
        let rows = stmt.query_map([kind.code()], |row| row.get(0))?;
        Ok(rows.collect::<std::result::Result<_, _>>()?)
    }

    /// Reads the mark of a source: the free text the app stored with
    /// [`set_mark`](Index::set_mark). `None` when there is none, which
    /// means "nothing of this source was fed yet".
    pub fn get_mark(&self, source_id: &str) -> Result<Option<String>> {
        let conn = lock(&self.read);
        let value = conn
            .prepare_cached("SELECT value FROM mark WHERE source = ?1")?
            .query_row([source_id], |row| row.get(0))
            .optional()?;
        Ok(value)
    }

    /// Stores a mark for a source: how far the app has fed it. Any text
    /// works: a paging token, an event id, a doc version.
    ///
    /// Set it after the [`upsert`](Index::upsert) that it covers. If the
    /// app dies between the two, the same pieces are fed again next time,
    /// which changes nothing.
    pub fn set_mark(&self, source_id: &str, value: &str) -> Result<()> {
        let conn = lock(&self.write);
        conn.prepare_cached(
            "INSERT INTO mark(source, value) VALUES(?1, ?2)
             ON CONFLICT(source) DO UPDATE SET value = excluded.value",
        )?
        .execute([source_id, value])?;
        Ok(())
    }

    /// Tells the index which model the meaning numbers come from.
    ///
    /// When `model_id` or `dims` differ from what is stored, every meaning
    /// number is thrown away and every piece waits again. The words stay.
    /// Gives back `true` when numbers were thrown away.
    ///
    /// [`set_embedder`](Index::set_embedder) calls this for you. Call it
    /// yourself only when you use [`next_unembedded`](Index::next_unembedded)
    /// and [`store_embeddings`](Index::store_embeddings) by hand.
    pub fn use_model(&self, model_id: &str, dims: usize) -> Result<bool> {
        if model_id.is_empty() || dims == 0 {
            return Err(IndexError::Invalid(
                "a model needs a name and a size".into(),
            ));
        }
        let mut conn = lock(&self.write);
        let old_id = meta(&conn, "model")?;
        let old_dims = meta(&conn, "dims")?;
        let dims_text = dims.to_string();
        if old_id.as_deref() == Some(model_id) && old_dims.as_deref() == Some(dims_text.as_str()) {
            return Ok(false);
        }
        let tx = conn.transaction()?;
        tx.execute("DELETE FROM vector", [])?;
        tx.execute(
            "UPDATE piece SET state = ?1 WHERE state != ?1 AND trim(text) != ''",
            [WAITING],
        )?;
        for (key, value) in [("model", model_id), ("dims", dims_text.as_str())] {
            tx.execute(
                "INSERT INTO meta(key, value) VALUES(?1, ?2)
                 ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                [key, value],
            )?;
        }
        tx.commit()?;
        Ok(old_id.is_some())
    }

    /// Gives the index its model, or takes it away with `None`.
    ///
    /// With a model, [`search`](Index::search) also finds by meaning and
    /// [`embed_waiting`](Index::embed_waiting) can work. Without one,
    /// search uses words only and says so.
    ///
    /// Gives back `true` when the model is another one than last time and
    /// the old meaning numbers were thrown away (see
    /// [`use_model`](Index::use_model)).
    pub fn set_embedder(&self, embedder: Option<Arc<dyn Embedder>>) -> Result<bool> {
        let reset = match &embedder {
            Some(e) => self.use_model(&e.id(), e.dims())?,
            None => false,
        };
        *self
            .embedder
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = embedder;
        Ok(reset)
    }

    /// The model given with [`set_embedder`](Index::set_embedder), if any.
    pub fn embedder(&self) -> Option<Arc<dyn Embedder>> {
        self.embedder
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    /// Up to `limit` pieces that wait for their meaning numbers, newest
    /// first. The same pieces come back until
    /// [`store_embeddings`](Index::store_embeddings) is called for them.
    ///
    /// Most apps never call this: [`embed_waiting`](Index::embed_waiting)
    /// does the whole loop.
    pub fn next_unembedded(&self, limit: usize) -> Result<Vec<Waiting>> {
        let conn = lock(&self.read);
        let mut stmt = conn.prepare_cached(
            "SELECT n, stamp, text, context FROM piece
             WHERE state = 0 ORDER BY time_ms DESC LIMIT ?1",
        )?;
        let mut rows = stmt.query([limit.min(i64::MAX as usize) as i64])?;
        let mut waiting = Vec::new();
        while let Some(row) = rows.next()? {
            let piece_text: String = row.get(2)?;
            let context: String = row.get(3)?;
            let context = context.trim();
            let mut parts = text::split_parts(&piece_text, PART_WORDS);
            parts.truncate(MAX_PARTS as usize);
            if !context.is_empty() {
                for part in &mut parts {
                    *part = format!("{context}\n{part}");
                }
            }
            waiting.push(Waiting {
                key: row.get(0)?,
                stamp: row.get(1)?,
                parts,
            });
        }
        Ok(waiting)
    }

    /// Stores meaning numbers made from [`next_unembedded`](Index::next_unembedded).
    ///
    /// `model_id` must be the model set with [`use_model`](Index::use_model),
    /// and every vector must have its size, or the call fails with
    /// [`IndexError::Invalid`] and stores nothing. Numbers for a piece that
    /// was changed or removed in the meantime are dropped without a word.
    /// Gives back how many pieces got their numbers.
    pub fn store_embeddings(&self, model_id: &str, done: &[Embedded]) -> Result<usize> {
        let mut conn = lock(&self.write);
        let current = meta(&conn, "model")?;
        if current.as_deref() != Some(model_id) {
            return Err(IndexError::Invalid(
                "these numbers come from another model than the index uses".into(),
            ));
        }
        let dims: usize = meta(&conn, "dims")?
            .and_then(|d| d.parse().ok())
            .unwrap_or(0);

        let tx = conn.transaction()?;
        let mut stored = 0;
        for item in done {
            let row: Option<(i64, i64, i64, i64)> = tx
                .prepare_cached(
                    "SELECT kind, source, author, time_ms FROM piece
                     WHERE n = ?1 AND stamp = ?2 AND state = 0",
                )?
                .query_row([item.key, item.stamp], |r| {
                    Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
                })
                .optional()?;
            let Some((kind, source, author, time_ms)) = row else {
                continue;
            };
            let (first, _) = vector_ids(item.key);
            let mut kept = 0;
            for (part, vector) in item.vectors.iter().take(MAX_PARTS as usize).enumerate() {
                if vector.len() != dims {
                    return Err(IndexError::Invalid(format!(
                        "a vector has {} numbers, the model has {dims}",
                        vector.len()
                    )));
                }
                let Some(bytes) = pack(vector) else {
                    continue;
                };
                tx.prepare_cached(
                    "INSERT OR REPLACE INTO vector(id, kind, source, author, time_ms, embedding)
                     VALUES(?1, ?2, ?3, ?4, ?5, ?6)",
                )?
                .execute(params![
                    first + part as i64,
                    kind,
                    source,
                    author,
                    time_ms,
                    bytes
                ])?;
                kept += 1;
            }
            let state = if kept > 0 { DONE } else { NOTHING };
            tx.prepare_cached("UPDATE piece SET state = ?1 WHERE n = ?2")?
                .execute([state, item.key])?;
            stored += 1;
        }
        tx.commit()?;
        Ok(stored)
    }

    /// Makes the meaning numbers for every piece that waits, newest first.
    ///
    /// This call blocks until all is done, so run it on a background
    /// thread. It is slow work: about 90-150 pieces a second on an Apple
    /// M1 with the real model.
    ///
    /// - **Pause:** set `stop` to `true`. The call returns after the step
    ///   it is in (a second or less). Nothing is lost. Call again to go on.
    /// - **Progress:** `on_progress` is called after every step.
    /// - Search and [`upsert`](Index::upsert) work the whole time.
    ///
    /// Fails with [`IndexError::ModelMissing`] when no model was set. An
    /// error from the model ends the call; what was done so far is kept.
    pub fn embed_waiting(
        &self,
        stop: &AtomicBool,
        on_progress: &mut dyn FnMut(Progress),
    ) -> Result<Progress> {
        let embedder = self
            .embedder()
            .ok_or_else(|| IndexError::ModelMissing("no model was given to the index".into()))?;
        let model_id = embedder.id();
        let mut done_now = 0u64;
        loop {
            if stop.load(Ordering::Relaxed) {
                break;
            }
            let waiting = self.next_unembedded(EMBED_STEP)?;
            if waiting.is_empty() {
                break;
            }
            let texts: Vec<String> = waiting
                .iter()
                .flat_map(|w| w.parts.iter().cloned())
                .collect();
            let mut vectors = if texts.is_empty() {
                Vec::new()
            } else {
                embedder.embed(&texts, EmbedFor::Passage)?
            };
            if vectors.len() != texts.len() {
                return Err(IndexError::Model(format!(
                    "asked for {} vectors, got {}",
                    texts.len(),
                    vectors.len()
                )));
            }
            let mut done = Vec::with_capacity(waiting.len());
            for item in waiting.into_iter().rev() {
                let tail = vectors.split_off(vectors.len() - item.parts.len());
                done.push(Embedded {
                    key: item.key,
                    stamp: item.stamp,
                    vectors: tail,
                });
            }
            // A piece that changed while the model worked is skipped here.
            // It waits again with its new text and comes back next round.
            done_now += self.store_embeddings(&model_id, &done)? as u64;
            on_progress(self.progress(done_now)?);
        }
        self.progress(done_now)
    }

    fn progress(&self, done_now: u64) -> Result<Progress> {
        let conn = lock(&self.read);
        let mut stmt = conn.prepare_cached(
            "SELECT count(*) FILTER (WHERE state = 0), count(*) FILTER (WHERE state = 1) FROM piece",
        )?;
        let (waiting, embedded): (i64, i64) =
            stmt.query_row([], |row| Ok((row.get(0)?, row.get(1)?)))?;
        Ok(Progress {
            done_now,
            embedded: embedded as u64,
            waiting: waiting as u64,
        })
    }
}

/// Reads one value of the `meta` table.
pub(crate) fn meta(conn: &Connection, key: &str) -> Result<Option<String>> {
    Ok(conn
        .prepare_cached("SELECT value FROM meta WHERE key = ?1")?
        .query_row([key], |row| row.get(0))
        .optional()?)
}

/// The small number of a source, if we know the source.
pub(crate) fn source_number(conn: &Connection, source_id: &str) -> Result<Option<i64>> {
    Ok(conn
        .prepare_cached("SELECT n FROM source WHERE id = ?1")?
        .query_row([source_id], |row| row.get(0))
        .optional()?)
}

/// The small number of an author, if we know the author.
pub(crate) fn author_number(conn: &Connection, author_id: &str) -> Result<Option<i64>> {
    Ok(conn
        .prepare_cached("SELECT n FROM author WHERE id = ?1")?
        .query_row([author_id], |row| row.get(0))
        .optional()?)
}

/// Source and author numbers already looked up in this transaction.
#[derive(Default)]
pub(crate) struct Numbers {
    sources: HashMap<(String, String), i64>,
    authors: HashMap<(String, String), i64>,
}

/// Stores one piece. Gives back its number and whether anything changed.
pub(crate) fn put(
    tx: &Transaction<'_>,
    piece: &Piece,
    numbers: &mut Numbers,
) -> Result<(i64, bool)> {
    if piece.id.is_empty() {
        return Err(IndexError::Invalid("a piece has no id".into()));
    }
    if piece.source_id.is_empty() {
        return Err(IndexError::Invalid(format!(
            "piece {} has no source id",
            piece.id
        )));
    }

    let source_key = (piece.source_id.clone(), piece.source_title.clone());
    let source = match numbers.sources.get(&source_key) {
        Some(n) => *n,
        None => {
            let n: i64 = tx
                .prepare_cached(
                    "INSERT INTO source(id, title) VALUES(?1, ?2)
                     ON CONFLICT(id) DO UPDATE SET title =
                         CASE WHEN excluded.title = '' THEN title ELSE excluded.title END
                     RETURNING n",
                )?
                .query_row([&piece.source_id, &piece.source_title], |row| row.get(0))?;
            numbers.sources.insert(source_key, n);
            n
        }
    };
    let author_key = (piece.author_id.clone(), piece.author_name.clone());
    let author = match numbers.authors.get(&author_key) {
        Some(n) => *n,
        None => {
            let n: i64 = tx
                .prepare_cached(
                    "INSERT INTO author(id, name) VALUES(?1, ?2)
                     ON CONFLICT(id) DO UPDATE SET name =
                         CASE WHEN excluded.name = '' THEN name ELSE excluded.name END
                     RETURNING n",
                )?
                .query_row([&piece.author_id, &piece.author_name], |row| row.get(0))?;
            numbers.authors.insert(author_key, n);
            n
        }
    };

    let kind = piece.kind.code();
    let stamp = stamp_of(piece);
    let fresh_state = if piece.text.trim().is_empty() {
        NOTHING
    } else {
        WAITING
    };
    // Word search reads the context of doc parts only (the heading path).
    let word_context = match piece.kind {
        PieceKind::Doc => text::index_text(&piece.context),
        _ => String::new(),
    };

    type Old = (i64, i64, i64, i64, i64, i64, String);
    let old: Option<Old> = tx
        .prepare_cached(
            "SELECT n, kind, source, author, time_ms, stamp, anchor FROM piece WHERE id = ?1",
        )?
        .query_row([&piece.id], |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
                r.get(6)?,
            ))
        })
        .optional()?;

    let Some((n, old_kind, old_source, old_author, old_time, old_stamp, old_anchor)) = old else {
        tx.prepare_cached(
            "INSERT INTO piece(id, kind, source, author, time_ms, anchor, text, context, stamp, state)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
        )?
        .execute(params![
            piece.id,
            kind,
            source,
            author,
            piece.time_ms,
            piece.anchor,
            piece.text,
            piece.context,
            stamp,
            fresh_state
        ])?;
        let n = tx.last_insert_rowid();
        tx.prepare_cached("INSERT INTO words(rowid, text, context) VALUES(?1, ?2, ?3)")?
            .execute(params![n, text::index_text(&piece.text), word_context])?;
        return Ok((n, true));
    };

    let same_text = old_stamp == stamp;
    let same_place = old_kind == kind
        && old_source == source
        && old_author == author
        && old_time == piece.time_ms;
    if same_text && same_place && old_anchor == piece.anchor {
        return Ok((n, false));
    }

    if same_text {
        tx.prepare_cached(
            "UPDATE piece SET kind = ?1, source = ?2, author = ?3, time_ms = ?4, anchor = ?5
             WHERE n = ?6",
        )?
        .execute(params![
            kind,
            source,
            author,
            piece.time_ms,
            piece.anchor,
            n
        ])?;
        if !same_place {
            let (first, last) = vector_ids(n);
            tx.prepare_cached(
                "UPDATE vector SET kind = ?1, source = ?2, author = ?3, time_ms = ?4
                 WHERE id BETWEEN ?5 AND ?6",
            )?
            .execute(params![kind, source, author, piece.time_ms, first, last])?;
        }
    } else {
        tx.prepare_cached(
            "UPDATE piece SET kind = ?1, source = ?2, author = ?3, time_ms = ?4, anchor = ?5,
                 text = ?6, context = ?7, stamp = ?8, state = ?9
             WHERE n = ?10",
        )?
        .execute(params![
            kind,
            source,
            author,
            piece.time_ms,
            piece.anchor,
            piece.text,
            piece.context,
            stamp,
            fresh_state,
            n
        ])?;
        let (first, last) = vector_ids(n);
        tx.prepare_cached("DELETE FROM vector WHERE id BETWEEN ?1 AND ?2")?
            .execute([first, last])?;
    }
    if !same_text || old_kind != kind {
        tx.prepare_cached("UPDATE words SET text = ?1, context = ?2 WHERE rowid = ?3")?
            .execute(params![text::index_text(&piece.text), word_context, n])?;
    }
    Ok((n, true))
}

/// Removes one piece: its words, its meaning numbers and its row.
pub(crate) fn remove(tx: &Transaction<'_>, n: i64) -> Result<()> {
    tx.prepare_cached("DELETE FROM words WHERE rowid = ?1")?
        .execute([n])?;
    let (first, last) = vector_ids(n);
    tx.prepare_cached("DELETE FROM vector WHERE id BETWEEN ?1 AND ?2")?
        .execute([first, last])?;
    tx.prepare_cached("DELETE FROM piece WHERE n = ?1")?
        .execute([n])?;
    Ok(())
}

/// Takes `text` out of every chat message of the room `source` that kept
/// its start as context (a short answer keeps the start of the message it
/// answers, see [`message_context`](crate::message_context)). Their
/// meaning numbers go too and are made again without it. Called when
/// `text` is removed for good or replaced by an edit, so that nothing of
/// it stays in the file. Gives back how many messages were changed.
pub(crate) fn forget_context(tx: &Transaction<'_>, source: i64, text: &str) -> Result<usize> {
    let head = crate::chunk::borrowed(text);
    if head.is_empty() {
        return Ok(0);
    }
    // Written so that the small index `piece_context` is used.
    let rows: Vec<(i64, String)> = tx
        .prepare_cached(
            "SELECT n, text FROM piece
             WHERE source = ?1 AND context = ?2 AND kind = 0 AND context != ''",
        )?
        .query_map(params![source, head], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    for (n, own_text) in &rows {
        let bare = Piece {
            text: own_text.clone(),
            ..Piece::default()
        };
        let state = if own_text.trim().is_empty() {
            NOTHING
        } else {
            WAITING
        };
        tx.prepare_cached("UPDATE piece SET context = '', stamp = ?1, state = ?2 WHERE n = ?3")?
            .execute(params![stamp_of(&bare), state, n])?;
        let (first, last) = vector_ids(*n);
        tx.prepare_cached("DELETE FROM vector WHERE id BETWEEN ?1 AND ?2")?
            .execute([first, last])?;
    }
    Ok(rows.len())
}

/// Removes rooms, docs and people that no piece points at any more, so
/// no name stays behind after its last piece is gone.
pub(crate) fn tidy(tx: &Transaction<'_>) -> Result<()> {
    tx.execute_batch(
        "DELETE FROM source WHERE NOT EXISTS (SELECT 1 FROM piece WHERE piece.source = source.n);
         DELETE FROM author WHERE NOT EXISTS (SELECT 1 FROM piece WHERE piece.author = author.n);",
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: [u8; KEY_LEN] = [3; KEY_LEN];

    fn piece(id: &str, text: &str) -> Piece {
        Piece {
            id: id.into(),
            source_id: "!room:wren.test".into(),
            text: text.into(),
            ..Piece::default()
        }
    }

    #[test]
    fn an_index_with_another_layout_is_thrown_away_and_started_new() {
        let dir = tempfile::tempdir().unwrap();
        {
            let index = Index::open(dir.path(), &KEY).unwrap();
            assert!(index.started_empty());
            index.upsert(&[piece("$1", "hello team")]).unwrap();
            index.set_mark("!room:wren.test", "token").unwrap();
            index.use_model("some-model", 8).unwrap();
            index.close().unwrap();
        }
        // The same layout: everything is kept.
        {
            let index = Index::open(dir.path(), &KEY).unwrap();
            assert!(!index.started_empty());
            assert_eq!(index.stats().unwrap().pieces, 1);
            index.close().unwrap();
        }
        // Pretend the file was written by another version of this crate.
        {
            let path = dir.path().join(INDEX_FILE_NAME);
            let conn = db::connect(&path, &KEY, Side::Write).unwrap();
            conn.execute_batch(&format!(
                "PRAGMA user_version = {};",
                db::SCHEMA_VERSION + 1
            ))
            .unwrap();
        }
        let index = Index::open(dir.path(), &KEY).unwrap();
        assert!(index.started_empty());
        let stats = index.stats().unwrap();
        assert_eq!(stats.pieces, 0);
        assert_eq!(stats.model_id, None);
        // The marks are gone too, so the app feeds everything again.
        assert_eq!(index.get_mark("!room:wren.test").unwrap(), None);
        // And it works.
        index.upsert(&[piece("$2", "fresh start")]).unwrap();
        assert_eq!(index.stats().unwrap().pieces, 1);
        index.close().unwrap();
        // The layout number is the current one again.
        let index = Index::open(dir.path(), &KEY).unwrap();
        assert!(!index.started_empty());
    }

    #[test]
    fn a_file_from_before_the_early_table_keeps_everything_and_gets_it() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(INDEX_FILE_NAME);
        {
            let index = Index::open(dir.path(), &KEY).unwrap();
            index.upsert(&[piece("$1", "hello team")]).unwrap();
            index.set_mark("!room:wren.test", "token").unwrap();
            index.close().unwrap();
        }
        // How version 0.4.0 of the app left it.
        db::connect(&path, &KEY, Side::Write)
            .unwrap()
            .execute_batch("DROP TABLE early;")
            .unwrap();
        let index = Index::open(dir.path(), &KEY).unwrap();
        assert!(!index.started_empty());
        assert_eq!(index.stats().unwrap().pieces, 1);
        let mark = index.get_mark("!room:wren.test").unwrap();
        assert_eq!(mark.as_deref(), Some("token"));
        // It is there and works.
        let rows: i64 = lock(&index.write)
            .query_row("SELECT count(*) FROM early", [], |row| row.get(0))
            .unwrap();
        assert_eq!(rows, 0);
        assert_eq!(index.delete(&["$1".to_owned()]).unwrap(), 1);
    }

    #[test]
    fn nothing_waits_any_more_once_the_first_version_is_read() {
        let dir = tempfile::tempdir().unwrap();
        let index = Index::open(dir.path(), &KEY).unwrap();
        let waiting = || -> i64 {
            lock(&index.write)
                .query_row("SELECT count(*) FROM early", [], |row| row.get(0))
                .unwrap()
        };
        let by = |author: &str, text: &str| Piece {
            author_id: author.into(),
            ..piece("$1", text)
        };
        use crate::MessageVersion;
        index
            .upsert_messages(&[
                MessageVersion::edit(by("@wei", "red"), "$bad", 5),
                MessageVersion::edit(by("@aina", "green"), "$e1", 3),
                MessageVersion::edit(by("@aina", "white"), "$e2", 4),
            ])
            .unwrap();
        assert_eq!(waiting(), 2, "the newest edit of each person");
        index
            .upsert_messages(&[MessageVersion::first(by("@aina", "blue"))])
            .unwrap();
        assert_eq!(waiting(), 0);
        // The writer is known now: edits do not wait.
        index
            .upsert_messages(&[MessageVersion::edit(by("@wei", "red"), "$bad", 5)])
            .unwrap();
        assert_eq!(waiting(), 0);
    }

    #[test]
    fn the_file_is_encrypted_with_sqlcipher() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(INDEX_FILE_NAME);
        let conn = db::connect(&path, &KEY, Side::Write).unwrap();
        let cipher: String = conn
            .query_row("PRAGMA cipher_version", [], |row| row.get(0))
            .unwrap();
        assert!(cipher.starts_with('4'), "{cipher}");
        // The vector functions are there, on this connection.
        let version: String = conn
            .query_row("SELECT vec_version()", [], |row| row.get(0))
            .unwrap();
        assert!(version.starts_with('v'), "{version}");
    }

    #[test]
    fn the_stamp_follows_text_and_context_only() {
        let mut a = piece("$1", "hello");
        let b = piece("$2", "hello");
        assert_eq!(stamp_of(&a), stamp_of(&b));
        a.author_name = "Someone".into();
        a.time_ms = 5;
        assert_eq!(stamp_of(&a), stamp_of(&b));
        a.context = "hi".into();
        assert_ne!(stamp_of(&a), stamp_of(&b));
        // "a" + "bc" is not "ab" + "c".
        let mut c = piece("$3", "bc");
        c.context = "a".into();
        let mut d = piece("$4", "c");
        d.context = "ab".into();
        assert_ne!(stamp_of(&c), stamp_of(&d));
    }
}
