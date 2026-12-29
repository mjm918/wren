//! Opening the encrypted file and laying out its tables.

use std::{os::raw::c_char, path::Path};

use rusqlite::{ffi, Connection, OpenFlags};
use zeroize::Zeroize;

use crate::error::{IndexError, Result};

/// Length of the key in bytes.
pub const KEY_LEN: usize = 32;

/// The layout of the tables. Raise it whenever a table, the way text is
/// stored for word search, or the way vectors are packed changes. An index
/// with another number is thrown away and built again.
pub const SCHEMA_VERSION: i64 = 4;

/// How much of the file the search side keeps in memory, in KiB. The
/// vectors of 100,000 pieces are about 44 MB. With them in memory a search
/// by meaning takes about half the time (measured: 45-60 ms against
/// 90-120 ms). Memory is only used once pages are read, and given back on
/// close.
const READ_CACHE_KIB: i64 = 64 * 1024;
/// The writing side needs little.
const WRITE_CACHE_KIB: i64 = 8 * 1024;

/// A piece can have this many vectors: a very long text is cut into parts
/// and every part gets one. A vector's row id is `piece * 16 + part`.
pub(crate) const MAX_PARTS: i64 = 16;

/// Which side a connection is for.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Side {
    Write,
    Read,
}

/// Opens the file with the key and gets it ready. Fails with
/// [`IndexError::WrongKey`] when the key does not fit.
pub(crate) fn connect(path: &Path, key: &[u8; KEY_LEN], side: Side) -> Result<Connection> {
    let flags = OpenFlags::SQLITE_OPEN_READ_WRITE
        | OpenFlags::SQLITE_OPEN_CREATE
        | OpenFlags::SQLITE_OPEN_NO_MUTEX;
    let conn = Connection::open_with_flags(path, flags)?;

    // The key goes in as 64 hex digits: SQLCipher then uses it as it is,
    // with no slow password step. It must be the first thing we do.
    let mut pragma = String::with_capacity(96);
    pragma.push_str("PRAGMA key = \"x'");
    for byte in key {
        pragma.push_str(&format!("{byte:02x}"));
    }
    pragma.push_str("'\";");
    let keyed = conn.execute_batch(&pragma);
    pragma.zeroize();
    keyed?;

    // The first real read tells us if the key fits.
    conn.query_row("SELECT count(*) FROM sqlite_master", [], |row| {
        row.get::<_, i64>(0)
    })?;

    // Without SQLCipher the key line above does nothing, and the file
    // would be plain. Refuse to work like that.
    let cipher: Option<String> = conn
        .query_row("PRAGMA cipher_version", [], |row| row.get(0))
        .ok();
    if cipher.is_none_or(|v| v.is_empty()) {
        return Err(IndexError::Database(
            "this build of SQLite has no SQLCipher, the index would not be encrypted".into(),
        ));
    }

    load_vector_functions(&conn)?;

    let cache = match side {
        Side::Write => WRITE_CACHE_KIB,
        Side::Read => READ_CACHE_KIB,
    };
    // WAL: a search can run while new pieces are written.
    // secure_delete: the bytes of a deleted piece are overwritten at once.
    conn.query_row("PRAGMA journal_mode = WAL", [], |row| {
        row.get::<_, String>(0)
    })?;
    conn.execute_batch(&format!(
        "PRAGMA synchronous = NORMAL;
         PRAGMA secure_delete = ON;
         PRAGMA cache_size = -{cache};
         PRAGMA journal_size_limit = 8388608;"
    ))?;
    conn.busy_timeout(std::time::Duration::from_secs(10))?;
    Ok(conn)
}

/// Adds the vector functions of `sqlite-vec` to this one connection.
///
/// The crate only offers its C start function, meant for SQLite's
/// "load into every connection of the process" hook. We do not want to
/// change other people's connections (the chat library has its own), so we
/// call the start function ourselves, for our connection only.
fn load_vector_functions(conn: &Connection) -> Result<()> {
    type Init = unsafe extern "C" fn(
        *mut ffi::sqlite3,
        *mut *mut c_char,
        *const ffi::sqlite3_api_routines,
    ) -> std::os::raw::c_int;
    // SAFETY: `sqlite3_vec_init` is SQLite's standard extension start
    // function with exactly this signature (the crate declares it without
    // arguments only because it never calls it). It is compiled into this
    // binary together with SQLite itself (SQLITE_CORE), so it does not use
    // the third argument. The handle is a live connection that we own.
    let code = unsafe {
        let init: Init = std::mem::transmute(sqlite_vec::sqlite3_vec_init as *const ());
        init(conn.handle(), std::ptr::null_mut(), std::ptr::null())
    };
    if code != ffi::SQLITE_OK {
        return Err(IndexError::Database(format!(
            "the vector functions did not load (code {code})"
        )));
    }
    Ok(())
}

/// The version number stored in the file. 0 for a new file.
pub(crate) fn stored_version(conn: &Connection) -> Result<i64> {
    Ok(conn.query_row("PRAGMA user_version", [], |row| row.get(0))?)
}

/// True when the file has no table yet.
pub(crate) fn is_empty(conn: &Connection) -> Result<bool> {
    let tables: i64 = conn.query_row("SELECT count(*) FROM sqlite_master", [], |row| row.get(0))?;
    Ok(tables == 0)
}

/// Makes all tables in a new file.
///
/// - `source`, `author`: every room, doc and person once, with a small
///   number. Pieces point at the number.
/// - `piece`: one row for every piece. `state`: 0 waits for its meaning
///   numbers, 1 has them, 2 has nothing to turn into numbers. `rev` and
///   `rev_id` say which edit of a chat message the text is from (0 and
///   empty: as first written). See `messages.rs`.
/// - `words`: the word index (FTS5). Row id = the piece's number.
/// - `vector`: the meaning numbers, one byte a number. The filter columns
///   are copied here so a search by meaning never has to open `piece`.
/// - `meta`: the model the numbers come from.
/// - `mark`: one free text for every source, for the app's "read up to
///   here".
/// - `gone`: the ids of chat messages and edits that were removed for
///   good, so nothing fed later brings them back. Ids only, no text, and
///   each with its room: a removal in one room never blocks a message of
///   another.
/// - `early`: made by [`add_missing`].
pub(crate) fn create(conn: &mut Connection) -> Result<()> {
    let tx = conn.transaction()?;
    tx.execute_batch(&format!(
        r#"
        CREATE TABLE source(
            n     INTEGER PRIMARY KEY,
            id    TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL
        );
        CREATE TABLE author(
            n    INTEGER PRIMARY KEY,
            id   TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL
        );
        CREATE TABLE piece(
            n       INTEGER PRIMARY KEY,
            id      TEXT NOT NULL UNIQUE,
            kind    INTEGER NOT NULL,
            source  INTEGER NOT NULL,
            author  INTEGER NOT NULL,
            time_ms INTEGER NOT NULL,
            anchor  TEXT NOT NULL,
            text    TEXT NOT NULL,
            context TEXT NOT NULL,
            stamp   INTEGER NOT NULL,
            state   INTEGER NOT NULL,
            rev     INTEGER NOT NULL DEFAULT 0,
            rev_id  TEXT NOT NULL DEFAULT ''
        );
        CREATE INDEX piece_source ON piece(source, time_ms);
        CREATE INDEX piece_author ON piece(author, kind, state);
        CREATE INDEX piece_waiting ON piece(time_ms) WHERE state = 0;
        -- All a filter needs, without the text: a word search with a
        -- filter reads this small index and not the big table.
        CREATE INDEX piece_filter ON piece(n, kind, source, author, time_ms);
        -- Only edited messages are in here, so it stays tiny.
        CREATE INDEX piece_rev ON piece(rev_id) WHERE rev_id != '';
        -- Only short chat messages that kept the start of the message they
        -- answer are in here. When that message has to go, they are found
        -- at once and give its words back (see `forget_context`).
        CREATE INDEX piece_context ON piece(source, context) WHERE kind = 0 AND context != '';

        CREATE VIRTUAL TABLE words USING fts5(
            text, context,
            tokenize = "unicode61 remove_diacritics 2"
        );
        INSERT INTO words(words, rank) VALUES('secure-delete', 1);

        CREATE TABLE vector(
            id        INTEGER PRIMARY KEY,
            kind      INTEGER NOT NULL,
            source    INTEGER NOT NULL,
            author    INTEGER NOT NULL,
            time_ms   INTEGER NOT NULL,
            embedding BLOB NOT NULL
        );
        CREATE INDEX vector_source ON vector(source, time_ms);

        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE mark(source TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE gone(source TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(source, id)) WITHOUT ROWID;

        PRAGMA user_version = {SCHEMA_VERSION};
        "#
    ))?;
    tx.commit()?;
    add_missing(conn)
}

/// Makes the tables that came after layout 4 and that an older file can do
/// without: such a file keeps everything it holds and is not built again.
///
/// - `early`: edits of chat messages whose first version was not read yet,
///   the newest one of each person. Only the writer may edit a message, and
///   who that is, only the first version says. The rows of a message go
///   when its first version comes. Each edit is kept with the room it was
///   sent in: only one from the message's own room counts. See
///   `messages.rs`.
pub(crate) fn add_missing(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS early(
             source TEXT NOT NULL,
             id     TEXT NOT NULL,
             author TEXT NOT NULL,
             rev    INTEGER NOT NULL,
             rev_id TEXT NOT NULL,
             text   TEXT NOT NULL,
             PRIMARY KEY(id, source, author)
         ) WITHOUT ROWID;
         CREATE INDEX IF NOT EXISTS early_rev ON early(source, rev_id);",
    )?;
    Ok(())
}
