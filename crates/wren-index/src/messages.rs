//! Chat messages that change: edits, and messages removed for good.
//!
//! A chat is not read in order. New messages come as they are written, old
//! ones are read backwards, page by page, and a page may be read twice. So
//! an edit can come before the message it changes, an old edit after a new
//! one, and a removal before the text it removes. The calls here take the
//! versions in any order and always end with the same result:
//!
//! - the newest edit by the writer wins, whatever came first;
//! - the time and the writer stay those of the first version;
//! - a message that was removed for good never comes back.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::{
    error::{IndexError, Result},
    index::{lock, put, remove, tidy, Index, Numbers},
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
}

impl MessageVersion {
    /// The message as it was first written.
    pub fn first(piece: Piece) -> MessageVersion {
        MessageVersion {
            piece,
            edit_id: String::new(),
            edited_ms: 0,
        }
    }

    /// The message as an edit left it.
    pub fn edit(piece: Piece, edit_id: impl Into<String>, edited_ms: i64) -> MessageVersion {
        MessageVersion {
            piece,
            edit_id: edit_id.into(),
            edited_ms,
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
}

fn stored(tx: &Transaction<'_>, id: &str) -> Result<Option<Stored>> {
    Ok(tx
        .prepare_cached(
            "SELECT p.rev, p.rev_id, a.id, p.time_ms, p.text, p.context
             FROM piece p JOIN author a ON a.n = p.author WHERE p.id = ?1",
        )?
        .query_row([id], |r| {
            Ok(Stored {
                rev: r.get(0)?,
                rev_id: r.get(1)?,
                author_id: r.get(2)?,
                time_ms: r.get(3)?,
                text: r.get(4)?,
                context: r.get(5)?,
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
    ///   and comes from the person who wrote the message. The time and the
    ///   writer of the message stay. An older edit changes nothing.
    /// - An edit of a message we do not have yet is stored as the message.
    ///   When the first version comes later, it only sets the time.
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
    /// that is fed later brings them back. `ids` are ids of messages or of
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
            // The message itself.
            let own: Option<i64> = tx
                .prepare_cached(
                    "SELECT p.n FROM piece p JOIN source s ON s.n = p.source
                     WHERE p.id = ?1 AND s.id = ?2",
                )?
                .query_row([id.as_str(), source_id], |r| r.get(0))
                .optional()?;
            if let Some(n) = own {
                remove(&tx, n)?;
                removed = true;
                continue;
            }
            // Or the edit whose text a message shows.
            let edited: Option<(i64, String)> = tx
                .prepare_cached(
                    "SELECT p.n, p.id FROM piece p JOIN source s ON s.n = p.source
                     WHERE p.rev_id = ?1 AND s.id = ?2",
                )?
                .query_row([id.as_str(), source_id], |r| Ok((r.get(0)?, r.get(1)?)))
                .optional()?;
            if let Some((n, message_id)) = edited {
                remove(&tx, n)?;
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

/// Stores one version by the rules of [`Index::upsert_messages`]. True
/// when the index changed.
fn store_version(
    tx: &Transaction<'_>,
    version: &MessageVersion,
    numbers: &mut Numbers,
) -> Result<bool> {
    let piece = &version.piece;
    let room = piece.source_id.as_str();
    if is_gone(tx, room, &piece.id)? || (version.is_edit() && is_gone(tx, room, &version.edit_id)?)
    {
        return Ok(false);
    }
    let rev = version.rev();

    let Some(old) = stored(tx, &piece.id)? else {
        let (n, _) = put(tx, piece, numbers)?;
        if rev != 0 {
            set_rev(tx, n, rev, &version.edit_id)?;
        }
        return Ok(true);
    };

    if !version.is_edit() {
        if old.rev == 0 {
            return Ok(put(tx, piece, numbers)?.1);
        }
        // An edit came first. If it is by the writer, keep its text and
        // take only the time and the place from the first version.
        if old.author_id == piece.author_id {
            let kept = Piece {
                text: old.text,
                context: old.context,
                ..piece.clone()
            };
            return Ok(put(tx, &kept, numbers)?.1);
        }
        // The edit was by someone else, so it never counted.
        let (n, _) = put(tx, piece, numbers)?;
        set_rev(tx, n, 0, "")?;
        return Ok(true);
    }

    // An edit of a message we have. Only the writer can edit.
    if old.author_id != piece.author_id {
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
    Ok(changed || newer)
}
