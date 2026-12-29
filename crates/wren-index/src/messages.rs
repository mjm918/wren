//! Chat messages that change: edits, and messages removed for good.
//!
//! A chat is not read in order. New messages come as they are written, old
//! ones are read backwards, page by page, and a page may be read twice. So
//! an edit can come before the message it changes, an old edit after a new
//! one, and a removal before the text it removes. The calls here take the
//! versions in any order and always end with the same result:
//!
//! - the newest edit by the writer wins, whatever came first, also when
//!   somebody else sent an "edit" of the same message, or somebody sent one
//!   in another room;
//! - the time and the writer stay those of the first version;
//! - a message that was removed for good never comes back.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::{
    error::{IndexError, Result},
    index::{forget_context, lock, put, remove, tidy, Index, Numbers},
    types::Piece,
};

/// One version of a chat message: as it was first written, or as one edit
/// left it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MessageVersion {
    /// The message with the text of this version. `id` is always the id of
    /// the first version (the event that edits point at), also for an edit.
    /// For an edit, `time_ms` and the author are those of the edit; the
    /// index keeps the ones of the first version when it knows them.
    pub piece: Piece,
    /// The id of the edit (its event id). Empty for the first version.
    pub edit_id: String,
    /// When the edit was made, in milliseconds since 1970. Not used for
    /// the first version.
    pub edited_ms: i64,
    /// Whose words `piece.context` holds: the id of the message of the
    /// same room that this short message answers (see
    /// [`message_context`](crate::message_context)). Empty: nobody's, or
    /// not known.
    ///
    /// With an id, the index takes the context from what that message
    /// reads as **in the index now**, not from the text the feeder saw.
    /// The feeder reads events, and an event still holds the words a later
    /// edit took out. A message that is not in the index (it was removed)
    /// gives no context at all.
    pub context_of: String,
}

impl MessageVersion {
    /// The message as it was first written.
    pub fn first(piece: Piece) -> MessageVersion {
        MessageVersion {
            piece,
            edit_id: String::new(),
            edited_ms: 0,
            context_of: String::new(),
        }
    }

    /// Says whose words the context holds. See [`MessageVersion::context_of`].
    pub fn with_context_of(mut self, message_id: impl Into<String>) -> MessageVersion {
        self.context_of = message_id.into();
        self
    }

    /// The message as an edit left it.
    pub fn edit(piece: Piece, edit_id: impl Into<String>, edited_ms: i64) -> MessageVersion {
        MessageVersion {
            piece,
            edit_id: edit_id.into(),
            edited_ms,
            context_of: String::new(),
        }
    }

    fn is_edit(&self) -> bool {
        !self.edit_id.is_empty()
    }

    /// The order of versions: 0 for the first one, then by time. An edit
    /// is never 0, also when its clock says so.
    fn rev(&self) -> i64 {
        if self.is_edit() {
            self.edited_ms.max(1)
        } else {
            0
        }
    }
}

/// What the index holds for a message right now.
struct Stored {
    rev: i64,
    rev_id: String,
    author_id: String,
    time_ms: i64,
    text: String,
    context: String,
    /// The number of the room it is in, and its id.
    source: i64,
    room: String,
}

fn stored(tx: &Transaction<'_>, id: &str) -> Result<Option<Stored>> {
    Ok(tx
        .prepare_cached(
            "SELECT p.rev, p.rev_id, a.id, p.time_ms, p.text, p.context, p.source, s.id
             FROM piece p JOIN author a ON a.n = p.author JOIN source s ON s.n = p.source
             WHERE p.id = ?1",
        )?
        .query_row([id], |r| {
            Ok(Stored {
                rev: r.get(0)?,
                rev_id: r.get(1)?,
                author_id: r.get(2)?,
                time_ms: r.get(3)?,
                text: r.get(4)?,
                context: r.get(5)?,
                source: r.get(6)?,
                room: r.get(7)?,
            })
        })
        .optional()?)
}

/// True when this id was removed for good in this room. A removal seen
/// in another room does not count: it cannot remove a message from here.
fn is_gone(tx: &Transaction<'_>, source_id: &str, id: &str) -> Result<bool> {
    Ok(tx
        .prepare_cached("SELECT 1 FROM gone WHERE source = ?1 AND id = ?2")?
        .query_row([source_id, id], |_| Ok(()))
        .optional()?
        .is_some())
}

fn set_rev(tx: &Transaction<'_>, n: i64, rev: i64, rev_id: &str) -> Result<()> {
    tx.prepare_cached("UPDATE piece SET rev = ?1, rev_id = ?2 WHERE n = ?3")?
        .execute(params![rev, rev_id, n])?;
    Ok(())
}

impl Index {
    /// Stores chat messages that can be edited. Use this, not
    /// [`upsert`](Index::upsert), for everything that comes out of a chat.
    ///
    /// The versions can come in any order and more than once:
    ///
    /// - The first version of a message we do not have is stored.
    /// - An edit replaces the text when it is newer than the edit we have
    ///   and comes from the person who wrote the message, in the same room.
    ///   The time and the writer of the message stay. An older edit changes
    ///   nothing.
    /// - An edit of a message we do not have yet is stored as the message.
    ///   When the first version comes later, it only sets the time. If it
    ///   turns out that somebody else wrote the message, the newest edit by
    ///   that person takes the place, or else the first version itself.
    /// - A message or an edit that was removed with
    ///   [`delete_for_good`](Index::delete_for_good) is skipped.
    ///
    /// Gives back how many pieces were new or changed. All or nothing.
    pub fn upsert_messages(&self, versions: &[MessageVersion]) -> Result<usize> {
        let mut conn = lock(&self.write);
        let tx = conn.transaction()?;
        let mut numbers = Numbers::default();
        let mut changed = 0;
        for version in versions {
            if store_version(&tx, version, &mut numbers)? {
                changed += 1;
            }
        }
        tx.commit()?;
        Ok(changed)
    }

    /// Removes chat messages for good (the chat says they were deleted):
    /// the text, the words and the meaning numbers go at once, and nothing
    /// that is fed later brings them back. A short answer that kept the
    /// start of a removed message as its context gives that back too.
    /// `ids` are ids of messages or of
    /// edits, all of the room `source_id`; a message of another room is
    /// not touched.
    ///
    /// When an **edit** is removed and the message shows the text of that
    /// edit, the whole message leaves the index, because the text it
    /// should show now is not known here. The ids of such messages are
    /// given back: feed their first version again.
    pub fn delete_for_good(&self, source_id: &str, ids: &[String]) -> Result<Vec<String>> {
        if source_id.is_empty() {
            return Err(IndexError::Invalid("no source id".into()));
        }
        let mut conn = lock(&self.write);
        let tx = conn.transaction()?;
        let mut lost_text = Vec::new();
        let mut removed = false;
        for id in ids {
            if id.is_empty() {
                continue;
            }
            tx.prepare_cached("INSERT OR IGNORE INTO gone(source, id) VALUES(?1, ?2)")?
                .execute([source_id, id.as_str()])?;
            // Edits that wait for their message, or the edit itself.
            tx.prepare_cached("DELETE FROM early WHERE source = ?1 AND (id = ?2 OR rev_id = ?2)")?
                .execute([source_id, id.as_str()])?;
            // The message itself.
            let own: Option<(i64, i64, String)> = tx
                .prepare_cached(
                    "SELECT p.n, p.source, p.text FROM piece p JOIN source s ON s.n = p.source
                     WHERE p.id = ?1 AND s.id = ?2",
                )?
                .query_row([id.as_str(), source_id], |r| {
                    Ok((r.get(0)?, r.get(1)?, r.get(2)?))
                })
                .optional()?;
            if let Some((n, source, text)) = own {
                remove(&tx, n)?;
                forget_context(&tx, source, &text)?;
                removed = true;
                continue;
            }
            // Or the edit whose text a message shows.
            let edited: Option<(i64, String, i64, String)> = tx
                .prepare_cached(
                    "SELECT p.n, p.id, p.source, p.text FROM piece p JOIN source s ON s.n = p.source
                     WHERE p.rev_id = ?1 AND s.id = ?2",
                )?
                .query_row([id.as_str(), source_id], |r| {
                    Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
                })
                .optional()?;
            if let Some((n, message_id, source, text)) = edited {
                remove(&tx, n)?;
                forget_context(&tx, source, &text)?;
                removed = true;
                lost_text.push(message_id);
            }
        }
        if removed {
            tidy(&tx)?;
        }
        tx.commit()?;
        Ok(lost_text)
    }
}

/// Remembers an edit until the first version of its message is read. Of one
/// person only the newest edit is kept.
fn keep_early(tx: &Transaction<'_>, version: &MessageVersion) -> Result<()> {
    tx.prepare_cached(
        "INSERT INTO early(source, id, author, rev, rev_id, text) VALUES(?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT(id, source, author) DO UPDATE SET
             rev = excluded.rev, rev_id = excluded.rev_id, text = excluded.text
         WHERE (excluded.rev, excluded.rev_id) > (rev, rev_id)",
    )?
    .execute(params![
        version.piece.source_id,
        version.piece.id,
        version.piece.author_id,
        version.rev(),
        version.edit_id,
        version.piece.text
    ])?;
    Ok(())
}

/// True while edits of this message wait for its first version, whatever
/// room they were sent in: a message is in one room only, and which one is
/// not known before.
fn has_early(tx: &Transaction<'_>, id: &str) -> Result<bool> {
    Ok(tx
        .prepare_cached("SELECT 1 FROM early WHERE id = ?1 LIMIT 1")?
        .query_row([id], |_| Ok(()))
        .optional()?
        .is_some())
}

/// The first version is here, so the writer and the room are known: gives
/// the newest edit by the writer in that room that came before it (its
/// order, its id and its text), and forgets all edits that waited.
fn take_early(tx: &Transaction<'_>, first: &Piece) -> Result<Option<(i64, String, String)>> {
    let own = tx
        .prepare_cached(
            "SELECT rev, rev_id, text FROM early WHERE source = ?1 AND id = ?2 AND author = ?3",
        )?
        .query_row(
            [
                first.source_id.as_str(),
                first.id.as_str(),
                first.author_id.as_str(),
            ],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    tx.prepare_cached("DELETE FROM early WHERE id = ?1")?
        .execute([first.id.as_str()])?;
    Ok(own)
}

/// Stores the first version of a message, with the text of the writer's own
/// edit when one came earlier. Gives back the text that is stored now.
fn put_first(
    tx: &Transaction<'_>,
    piece: &Piece,
    early: Option<(i64, String, String)>,
    numbers: &mut Numbers,
) -> Result<String> {
    let Some((rev, rev_id, text)) = early else {
        let (n, _) = put(tx, piece, numbers)?;
        set_rev(tx, n, 0, "")?;
        return Ok(piece.text.clone());
    };
    // Like every edit: the new text stands alone, without borrowed words.
    let edited = Piece {
        text,
        context: String::new(),
        ..piece.clone()
    };
    let (n, _) = put(tx, &edited, numbers)?;
    set_rev(tx, n, rev, &rev_id)?;
    Ok(edited.text)
}

/// The context of a message that borrowed it from another one
/// ([`MessageVersion::context_of`]), as that message reads in the index
/// now: its start, or nothing when it is not there. `None` when the
/// version says nothing about whose words its context holds.
fn context_now(tx: &Transaction<'_>, version: &MessageVersion) -> Result<Option<String>> {
    if version.context_of.is_empty() || version.piece.context.is_empty() {
        return Ok(None);
    }
    let text: Option<String> = tx
        .prepare_cached(
            "SELECT p.text FROM piece p JOIN source s ON s.n = p.source
             WHERE p.id = ?1 AND s.id = ?2 AND p.kind = 0",
        )?
        .query_row(
            [
                version.context_of.as_str(),
                version.piece.source_id.as_str(),
            ],
            |r| r.get(0),
        )
        .optional()?;
    Ok(Some(
        text.map(|text| crate::chunk::borrowed(&text))
            .unwrap_or_default(),
    ))
}

/// Stores one version by the rules of [`Index::upsert_messages`]. True
/// when the index changed.
fn store_version(
    tx: &Transaction<'_>,
    version: &MessageVersion,
    numbers: &mut Numbers,
) -> Result<bool> {
    let room = version.piece.source_id.as_str();
    if is_gone(tx, room, &version.piece.id)?
        || (version.is_edit() && is_gone(tx, room, &version.edit_id)?)
    {
        return Ok(false);
    }
    // Borrowed words come from the index, not from the feeder.
    let checked;
    let piece = match context_now(tx, version)? {
        Some(context) if context != version.piece.context => {
            checked = Piece {
                context,
                ..version.piece.clone()
            };
            &checked
        }
        _ => &version.piece,
    };
    let rev = version.rev();
    let early = if version.is_edit() {
        None
    } else {
        take_early(tx, piece)?
    };

    let Some(old) = stored(tx, &piece.id)? else {
        if version.is_edit() {
            let (n, _) = put(tx, piece, numbers)?;
            set_rev(tx, n, rev, &version.edit_id)?;
            keep_early(tx, version)?;
        } else {
            put_first(tx, piece, early, numbers)?;
        }
        return Ok(true);
    };

    if !version.is_edit() {
        if old.rev == 0 {
            return Ok(put(tx, piece, numbers)?.1);
        }
        // An edit came first. If it is by the writer, keep its text and
        // take only the time and the place from the first version. (A newer
        // one can wait: the message may have shown somebody else's edit
        // when it was read.)
        let newer = early
            .as_ref()
            .is_some_and(|(rev, rev_id, _)| (*rev, rev_id) > (old.rev, &old.rev_id));
        if old.author_id == piece.author_id && old.room == room && !newer {
            let kept = Piece {
                text: old.text,
                context: old.context,
                ..piece.clone()
            };
            return Ok(put(tx, &kept, numbers)?.1);
        }
        // The edit was by someone else or sent in another room, so it never
        // counted, or it is not the newest. The writer's own newest edit
        // does, also when it was read in between.
        let text = put_first(tx, piece, early, numbers)?;
        if old.text != text {
            forget_context(tx, old.source, &old.text)?;
        }
        return Ok(true);
    }

    // Who wrote the message is not known yet: this may be the edit that
    // counts, also when the message shows the edit of someone else now.
    if has_early(tx, &piece.id)? {
        keep_early(tx, version)?;
    }
    // An edit of a message we have. Only the writer can edit, and only in
    // the room the message is in.
    if old.author_id != piece.author_id || old.room != room {
        return Ok(false);
    }
    let newer = rev > old.rev || (rev == old.rev && version.edit_id > old.rev_id);
    let same = rev == old.rev && version.edit_id == old.rev_id;
    if !newer && !same {
        return Ok(false);
    }
    let edited = Piece {
        time_ms: old.time_ms,
        ..piece.clone()
    };
    let (n, changed) = put(tx, &edited, numbers)?;
    if newer {
        set_rev(tx, n, rev, &version.edit_id)?;
    }
    // The old words must not stay with a short answer that kept them.
    if old.text != edited.text {
        forget_context(tx, old.source, &old.text)?;
    }
    Ok(changed || newer)
}
