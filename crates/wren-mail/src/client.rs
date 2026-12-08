//! [`MailClient`]: the public face of the crate.

use std::collections::{HashMap, VecDeque};
use std::future::Future;
use std::pin::Pin;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use async_imap::error::Error as ImapError;
use async_imap::extensions::idle::IdleResponse;
use async_imap::imap_proto::SectionPath;
use async_imap::types::{Fetch, Flag, Mailbox, NameAttribute};
use futures::{Stream, StreamExt};

use crate::compose;
use crate::error::{imap_error, imap_text, MailError};
use crate::folders::{assign_roles, display_path, role_rank, RawFolder, SpecialUse};
use crate::imap::{self, quote, uid_set, Conn};
use crate::parse::{
    attachment_bytes, detail_from_raw, preview_from_part, summary_from_headers,
    summary_from_headers_and_text,
};
use crate::providers::provider_saves_sent;
use crate::smtp;
use crate::structure::{shape_of, TextPart};
use crate::types::{
    Folder, FolderRole, MailSettings, MessageDetail, MessageSummary, OutgoingMail, SentMail,
};

/// Time allowed for an ordinary call (listing, flags, moving).
const OP_TIMEOUT: Duration = Duration::from_secs(120);
/// Time allowed for calls that move a whole mail over the wire.
const BIG_TIMEOUT: Duration = Duration::from_secs(600);
/// The longest we stay in IDLE before returning. RFC 2177 says to come back
/// at least every 29 minutes; home routers often forget quiet connections sooner.
const MAX_WAIT: Duration = Duration::from_secs(25 * 60);
/// How often the folder is checked when the server has no IDLE.
const POLL_EVERY: Duration = Duration::from_secs(60);

const POOL_MAX_IDLE: usize = 3;
/// At most this many calls talk to the server at the same time; the rest
/// wait their turn. Servers cap connections per account (Gmail: 15), and
/// with the pool this keeps us at 8 or fewer.
const MAX_BUSY: usize = 5;
const POOL_MAX_AGE: Duration = Duration::from_secs(240);
const POOL_CHECK_AFTER: Duration = Duration::from_secs(15);

const MAX_LIMIT: u32 = 500;
const PREVIEW_PLAIN_BYTES: usize = 2048;
const PREVIEW_HTML_BYTES: usize = 16 * 1024;

const CACHE_ENTRIES: usize = 4;
const CACHE_MAX_BYTES: usize = 48 * 1024 * 1024;

const HEADER_FIELDS: &str = "DATE FROM TO CC SUBJECT MESSAGE-ID IN-REPLY-TO REFERENCES";

type FetchStream<'a> = Pin<Box<dyn Stream<Item = async_imap::error::Result<Fetch>> + Send + 'a>>;

/// Switches for tests. Not part of the supported API.
#[doc(hidden)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TestOptions {
    /// Accept any TLS certificate. For a local test server with a
    /// self-signed certificate only: it removes the protection TLS gives.
    pub danger_accept_invalid_certs: bool,
    /// Behave as if the server had no IDLE.
    pub disable_idle: bool,
    /// Behave as if the server had no MOVE.
    pub disable_move: bool,
    /// Behave as if the server's BODYSTRUCTURE could not be read.
    pub disable_bodystructure: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct FolderState {
    total: u32,
    uid_next: Option<u32>,
    unseen: Option<u32>,
}

struct CachedMail {
    folder: String,
    uid: u32,
    raw: Arc<Vec<u8>>,
}

struct Shared {
    /// Signed-in connections nobody is using right now.
    idle: Mutex<Vec<Conn>>,
    /// Working slots: a call takes one before it takes a connection.
    busy: Arc<tokio::sync::Semaphore>,
    /// The last few opened mails, so their attachments need no second download.
    mails: Mutex<VecDeque<CachedMail>>,
    /// What each watched folder looked like when we last looked.
    watched: Mutex<HashMap<String, FolderState>>,
}

impl Default for Shared {
    fn default() -> Self {
        Shared {
            idle: Mutex::default(),
            busy: Arc::new(tokio::sync::Semaphore::new(MAX_BUSY)),
            mails: Mutex::default(),
            watched: Mutex::default(),
        }
    }
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    // Nothing is left half-done under these locks, so a poisoned lock is fine to use.
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// A mail account you can read from and send with.
///
/// Cheap to clone; clones share their connections. All methods can be called
/// at the same time from different tasks: each call uses its own connection
/// (taken from a small pool, or opened on the spot) and selects the folder it
/// needs itself, so calls never step on each other.
///
/// `folder` arguments are the [`Folder::id`] values from [`MailClient::folders`].
/// Message `uid`s belong to the folder they were listed in.
#[derive(Clone)]
pub struct MailClient {
    settings: Arc<MailSettings>,
    opts: TestOptions,
    shared: Arc<Shared>,
}

impl std::fmt::Debug for MailClient {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // MailSettings hides its secret in Debug.
        f.debug_struct("MailClient")
            .field("settings", &self.settings)
            .finish()
    }
}

struct Row {
    summary: MessageSummary,
    text: Option<TextPart>,
}

struct RawMail {
    raw: Vec<u8>,
    seen: bool,
    flagged: bool,
    answered: bool,
    size: u32,
    internal_date: i64,
}

async fn timed<T>(
    limit: Duration,
    fut: impl Future<Output = Result<T, MailError>>,
) -> Result<T, MailError> {
    match tokio::time::timeout(limit, fut).await {
        Ok(out) => out,
        Err(_) => Err(MailError::Timeout),
    }
}

fn is_unreadable_reply(err: &MailError) -> bool {
    matches!(err, MailError::Other(text) if text.starts_with("unreadable server reply"))
}

fn apply_flags<'a>(summary: &mut MessageSummary, flags: impl Iterator<Item = Flag<'a>>) {
    for flag in flags {
        match flag {
            Flag::Seen => summary.seen = true,
            Flag::Flagged => summary.flagged = true,
            Flag::Answered => summary.answered = true,
            _ => {}
        }
    }
}

fn row_from_fetch(fetch: &Fetch, with_structure: bool) -> Option<Row> {
    // The server may slip in FETCH lines for other mails whose flags just
    // changed. Those carry no headers; skip them.
    let uid = fetch.uid?;
    let headers = fetch.header()?;

    let mut text = None;
    let mut summary = if with_structure {
        let mut s = summary_from_headers(headers);
        if let Some(structure) = fetch.bodystructure() {
            let shape = shape_of(structure);
            s.has_attachments = shape.has_attachments;
            text = shape.text;
        }
        s
    } else {
        summary_from_headers_and_text(headers, fetch.text().unwrap_or(b""))
    };

    summary.uid = uid;
    summary.size = fetch.size.unwrap_or(0);
    apply_flags(&mut summary, fetch.flags());
    if summary.date == 0 {
        if let Some(date) = fetch.internal_date() {
            summary.date = date.timestamp();
        }
    }
    Some(Row { summary, text })
}

async fn open(
    conn: &mut Conn,
    host: &str,
    folder: &str,
    read_only: bool,
) -> Result<Mailbox, MailError> {
    if folder.trim().is_empty() {
        return Err(MailError::Invalid("no folder was given".to_string()));
    }
    let result = if read_only {
        conn.session.examine(folder).await
    } else {
        conn.session.select(folder).await
    };
    result.map_err(|e| match e {
        ImapError::No(_) => MailError::NotFound(format!("the folder \"{folder}\"")),
        other => imap_error(host, other),
    })
}

async fn list_raw(conn: &mut Conn, host: &str) -> Result<Vec<RawFolder>, MailError> {
    let mut out = Vec::new();
    let stream = conn
        .session
        .list(Some(""), Some("*"))
        .await
        .map_err(|e| imap_error(host, e))?;
    futures::pin_mut!(stream);
    while let Some(item) = stream.next().await {
        let name = item.map_err(|e| imap_error(host, e))?;
        let mut marks = Vec::new();
        let mut no_select = false;
        for attr in name.attributes() {
            match attr {
                NameAttribute::NoSelect => no_select = true,
                NameAttribute::All => marks.push(SpecialUse::All),
                NameAttribute::Archive => marks.push(SpecialUse::Archive),
                NameAttribute::Drafts => marks.push(SpecialUse::Drafts),
                NameAttribute::Junk => marks.push(SpecialUse::Junk),
                NameAttribute::Sent => marks.push(SpecialUse::Sent),
                NameAttribute::Trash => marks.push(SpecialUse::Trash),
                NameAttribute::Extension(other) if other.eq_ignore_ascii_case("\\NonExistent") => {
                    no_select = true
                }
                _ => {}
            }
        }
        out.push(RawFolder {
            id: name.name().to_string(),
            delimiter: name.delimiter().map(str::to_string),
            marks,
            no_select,
        });
    }
    Ok(out)
}

async fn op_folders(conn: &mut Conn, host: &str) -> Result<Vec<Folder>, MailError> {
    let raw = list_raw(conn, host).await?;
    let roles = assign_roles(&raw);

    let mut out = Vec::with_capacity(raw.len());
    for (folder, role) in raw.iter().zip(roles) {
        if folder.no_select {
            continue;
        }
        let (total, unread) = match conn.session.status(&folder.id, "(MESSAGES UNSEEN)").await {
            Ok(status) => (status.exists, status.unseen.unwrap_or(0)),
            // A folder we may not look into (shared, broken): still list it.
            Err(ImapError::No(_)) | Err(ImapError::Bad(_)) => (0, 0),
            Err(e) => return Err(imap_error(host, e)),
        };
        let path = display_path(&folder.id, folder.delimiter.as_deref());
        out.push(Folder {
            id: folder.id.clone(),
            name: path.last().cloned().unwrap_or_else(|| folder.id.clone()),
            path,
            role,
            unread,
            total,
        });
    }
    out.sort_by(|a, b| {
        role_rank(a.role).cmp(&role_rank(b.role)).then_with(|| {
            let lower = |f: &Folder| f.path.iter().map(|p| p.to_lowercase()).collect::<Vec<_>>();
            lower(a).cmp(&lower(b))
        })
    });
    Ok(out)
}

/// The name for a folder we are about to create. Servers that keep
/// everything under the inbox ("INBOX.Sent") need the same prefix.
fn new_folder_name(existing: &[RawFolder], leaf: &str) -> String {
    let inbox_delim = existing
        .iter()
        .find(|f| f.id.eq_ignore_ascii_case("INBOX"))
        .and_then(|f| f.delimiter.clone());
    let others: Vec<&RawFolder> = existing
        .iter()
        .filter(|f| !f.id.eq_ignore_ascii_case("INBOX"))
        .collect();
    if let Some(delim) = inbox_delim.filter(|d| !d.is_empty()) {
        let prefix = format!("INBOX{delim}");
        let all_under_inbox = !others.is_empty()
            && others.iter().all(|f| {
                f.id.len() > prefix.len() && f.id[..prefix.len()].eq_ignore_ascii_case(&prefix)
            });
        if all_under_inbox {
            return format!("{prefix}{leaf}");
        }
    }
    leaf.to_string()
}

/// Finds the folder with this role, or makes one called `leaf`.
async fn folder_for_role(
    conn: &mut Conn,
    host: &str,
    role: FolderRole,
    leaf: &str,
) -> Result<String, MailError> {
    let raw = list_raw(conn, host).await?;
    let roles = assign_roles(&raw);
    if let Some(i) = roles.iter().position(|r| *r == role) {
        return Ok(raw[i].id.clone());
    }
    let name = new_folder_name(&raw, leaf);
    conn.session
        .create(&name)
        .await
        .map_err(|e| imap_error(host, e))?;
    // Other mail apps often only show subscribed folders. Not vital.
    let _ = conn.session.subscribe(&name).await;
    Ok(name)
}

async fn fetch_rows(
    conn: &mut Conn,
    host: &str,
    set: &str,
    by_uid: bool,
    with_structure: bool,
) -> Result<Vec<Row>, MailError> {
    // BODY.PEEK never sets \Seen, so listing does not mark anything as read.
    let items = if with_structure {
        format!("(UID FLAGS RFC822.SIZE INTERNALDATE BODYSTRUCTURE BODY.PEEK[HEADER.FIELDS ({HEADER_FIELDS})])")
    } else {
        format!(
            "(UID FLAGS RFC822.SIZE INTERNALDATE BODY.PEEK[HEADER.FIELDS ({HEADER_FIELDS} MIME-VERSION CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.{PREVIEW_PLAIN_BYTES}>)"
        )
    };

    let mut rows = Vec::new();
    {
        let mut stream: FetchStream<'_> = if by_uid {
            Box::pin(
                conn.session
                    .uid_fetch(set, &items)
                    .await
                    .map_err(|e| imap_error(host, e))?,
            )
        } else {
            Box::pin(
                conn.session
                    .fetch(set, &items)
                    .await
                    .map_err(|e| imap_error(host, e))?,
            )
        };
        while let Some(item) = stream.next().await {
            let fetch = item.map_err(|e| imap_error(host, e))?;
            if let Some(row) = row_from_fetch(&fetch, with_structure) {
                rows.push(row);
            }
        }
    }

    if with_structure {
        fill_previews(conn, host, &mut rows).await?;
    }
    Ok(rows)
}

/// Fetches the first bytes of each mail's text part and turns them into
/// previews. Mails are grouped by where their text part sits, so a page of
/// mails usually needs one to three extra round trips.
async fn fill_previews(conn: &mut Conn, host: &str, rows: &mut [Row]) -> Result<(), MailError> {
    let mut groups: HashMap<(Vec<u32>, bool), Vec<usize>> = HashMap::new();
    for (i, row) in rows.iter().enumerate() {
        if let Some(text) = row.text.as_ref().filter(|t| t.octets > 0) {
            groups
                .entry((text.path.clone(), text.html))
                .or_default()
                .push(i);
        }
    }

    for ((path, html), indexes) in groups {
        let want = if html {
            PREVIEW_HTML_BYTES
        } else {
            PREVIEW_PLAIN_BYTES
        };
        let section = rows[indexes[0]]
            .text
            .as_ref()
            .map(TextPart::section)
            .unwrap_or_default();
        let uids: Vec<u32> = indexes.iter().map(|&i| rows[i].summary.uid).collect();
        let index_of: HashMap<u32, usize> =
            indexes.iter().map(|&i| (rows[i].summary.uid, i)).collect();
        let wanted = SectionPath::Part(path, None);

        let query = format!("(UID BODY.PEEK[{section}]<0.{want}>)");
        let mut stream = match conn.session.uid_fetch(uid_set(&uids), &query).await {
            Ok(s) => s,
            // The server refused the partial fetch but the session is fine:
            // a list without previews is better than no list.
            Err(ImapError::No(_)) | Err(ImapError::Bad(_)) => continue,
            Err(e) => return Err(imap_error(host, e)),
        };
        while let Some(item) = stream.next().await {
            let fetch = match item {
                Ok(f) => f,
                Err(ImapError::No(_)) | Err(ImapError::Bad(_)) => break,
                Err(e) => return Err(imap_error(host, e)),
            };
            let Some(&i) = fetch.uid.and_then(|uid| index_of.get(&uid)) else {
                continue;
            };
            let Some(data) = fetch.section(&wanted) else {
                continue;
            };
            let Some(text) = rows[i].text.as_ref() else {
                continue;
            };
            let truncated = text.octets as usize > data.len();
            let preview = preview_from_part(
                text.html,
                text.charset.as_deref(),
                &text.encoding,
                data,
                truncated,
            );
            rows[i].summary.preview = preview;
        }
    }
    Ok(())
}

fn newest_first(rows: Vec<Row>, limit: u32) -> Vec<MessageSummary> {
    let mut out: Vec<MessageSummary> = rows.into_iter().map(|r| r.summary).collect();
    out.sort_by_key(|m| std::cmp::Reverse(m.uid));
    out.dedup_by_key(|m| m.uid);
    out.truncate(limit as usize);
    out
}

async fn op_list(
    conn: &mut Conn,
    host: &str,
    folder: &str,
    limit: u32,
    before_uid: Option<u32>,
    with_structure: bool,
) -> Result<Vec<MessageSummary>, MailError> {
    let mailbox = open(conn, host, folder, true).await?;
    let limit = limit.min(MAX_LIMIT);
    if limit == 0 || mailbox.exists == 0 {
        return Ok(Vec::new());
    }

    // Mails are numbered in the order of their UIDs, so "the newest N" is
    // simply the last N numbers. We only use numbers to pick the page;
    // everything is identified by UID from here on.
    let last = match before_uid {
        None => mailbox.exists,
        Some(before) if before <= 1 => return Ok(Vec::new()),
        Some(before) => {
            let at = match imap::search_numbers(&mut conn.session, &format!("SEARCH UID {before}")).await {
                Ok(numbers) => numbers,
                // A server that cannot do this one gets the plain way below.
                Err(ImapError::No(_) | ImapError::Bad(_)) => Vec::new(),
                Err(e) => return Err(imap_error(host, e)),
            };
            match at.into_iter().next() {
                Some(number) if number <= 1 => return Ok(Vec::new()),
                Some(number) => number - 1,
                None => {
                    // The mail the page was anchored on is gone. Ask for the
                    // UIDs below it instead.
                    let below = imap::search_numbers(
                        &mut conn.session,
                        &format!("UID SEARCH UID 1:{}", before - 1),
                    )
                    .await
                    .map_err(|e| imap_error(host, e))?;
                    let mut uids: Vec<u32> = below.into_iter().filter(|u| *u < before).collect();
                    uids.sort_unstable_by(|a, b| b.cmp(a));
                    uids.truncate(limit as usize);
                    if uids.is_empty() {
                        return Ok(Vec::new());
                    }
                    let rows = fetch_rows(conn, host, &uid_set(&uids), true, with_structure).await?;
                    return Ok(newest_first(rows, limit));
                }
            }
        }
    };
    let first = last.saturating_sub(limit - 1).max(1);
    let mut rows = fetch_rows(conn, host, &format!("{first}:{last}"), false, with_structure).await?;
    if let Some(before) = before_uid {
        rows.retain(|r| r.summary.uid < before);
    }
    Ok(newest_first(rows, limit))
}

async fn op_search(
    conn: &mut Conn,
    host: &str,
    folder: &str,
    query: &str,
    limit: u32,
    with_structure: bool,
) -> Result<Vec<MessageSummary>, MailError> {
    let query = query.trim();
    let limit = limit.min(MAX_LIMIT);
    if query.is_empty() || limit == 0 {
        return Ok(Vec::new());
    }
    open(conn, host, folder, true).await?;

    let q = quote(query);
    let charset = if query.is_ascii() { "" } else { "CHARSET UTF-8 " };
    let full = format!("UID SEARCH {charset}OR OR OR SUBJECT {q} FROM {q} TO {q} BODY {q}");
    let found = match imap::search_numbers(&mut conn.session, &full).await {
        Ok(found) => found,
        // Some servers cannot do every part of that search. TEXT ("anywhere
        // in the mail") is the plain one to fall back on.
        Err(ImapError::No(_) | ImapError::Bad(_)) => {
            let simple = format!("UID SEARCH {charset}TEXT {q}");
            imap::search_numbers(&mut conn.session, &simple)
                .await
                .map_err(|e| imap_error(host, e))?
        }
        Err(e) => return Err(imap_error(host, e)),
    };

    let mut uids: Vec<u32> = found.into_iter().collect();
    uids.sort_unstable_by(|a, b| b.cmp(a));
    uids.truncate(limit as usize);
    if uids.is_empty() {
        return Ok(Vec::new());
    }
    let rows = fetch_rows(conn, host, &uid_set(&uids), true, with_structure).await?;
    Ok(newest_first(rows, limit))
}

async fn op_fetch_raw(
    conn: &mut Conn,
    host: &str,
    folder: &str,
    uid: u32,
) -> Result<RawMail, MailError> {
    open(conn, host, folder, true).await?;
    let mut found = None;
    {
        let mut stream = conn
            .session
            .uid_fetch(uid.to_string(), "(UID FLAGS RFC822.SIZE INTERNALDATE BODY.PEEK[])")
            .await
            .map_err(|e| imap_error(host, e))?;
        while let Some(item) = stream.next().await {
            let fetch = item.map_err(|e| imap_error(host, e))?;
            if fetch.uid != Some(uid) {
                continue;
            }
            let Some(body) = fetch.body() else {
                continue;
            };
            let mut flags = MessageSummary::default();
            apply_flags(&mut flags, fetch.flags());
            found = Some(RawMail {
                raw: body.to_vec(),
                seen: flags.seen,
                flagged: flags.flagged,
                answered: flags.answered,
                size: fetch.size.unwrap_or(body.len() as u32),
                internal_date: fetch.internal_date().map(|d| d.timestamp()).unwrap_or(0),
            });
        }
    }
    found.ok_or_else(|| MailError::NotFound("this message".to_string()))
}

async fn drain<T>(
    host: &str,
    stream: impl Stream<Item = async_imap::error::Result<T>>,
) -> Result<(), MailError> {
    futures::pin_mut!(stream);
    while let Some(item) = stream.next().await {
        item.map_err(|e| imap_error(host, e))?;
    }
    Ok(())
}

async fn store(conn: &mut Conn, host: &str, set: &str, change: &str) -> Result<(), MailError> {
    // Not async-imap's `uid_store`: that one reads a refused command as done.
    conn.session
        .run_command_and_check_ok(format!("UID STORE {set} {change}"))
        .await
        .map_err(|e| imap_error(host, e))
}

async fn op_set_flag(
    conn: &mut Conn,
    host: &str,
    folder: &str,
    uids: &[u32],
    flag: &str,
    on: bool,
) -> Result<(), MailError> {
    open(conn, host, folder, false).await?;
    let sign = if on { '+' } else { '-' };
    store(conn, host, &uid_set(uids), &format!("{sign}FLAGS.SILENT ({flag})")).await
}

/// Marks the mails deleted and removes them for good. The folder must
/// already be selected.
async fn delete_selected(conn: &mut Conn, host: &str, set: &str) -> Result<(), MailError> {
    store(conn, host, set, "+FLAGS.SILENT (\\Deleted)").await?;
    if conn.caps.uidplus {
        // Removes only our mails.
        let stream = conn
            .session
            .uid_expunge(set)
            .await
            .map_err(|e| imap_error(host, e))?;
        drain(host, stream).await
    } else {
        // Old servers: this also removes whatever else in the folder was
        // already marked deleted by another mail app.
        let stream = conn
            .session
            .expunge()
            .await
            .map_err(|e| imap_error(host, e))?;
        drain(host, stream).await
    }
}

async fn op_move(
    conn: &mut Conn,
    host: &str,
    folder: &str,
    uids: &[u32],
    target: &str,
    allow_move_command: bool,
) -> Result<(), MailError> {
    if target.trim().is_empty() {
        return Err(MailError::Invalid("no target folder was given".to_string()));
    }
    open(conn, host, folder, false).await?;
    if folder == target {
        return Ok(());
    }
    let set = uid_set(uids);
    let no_target = |e: ImapError| match e {
        // NO on COPY/MOVE nearly always means the target is not there
        // (servers add [TRYCREATE]).
        ImapError::No(text) => {
            let lower = text.to_ascii_lowercase();
            if lower.contains("trycreate")
                || lower.contains("nonexistent")
                || lower.contains("not exist")
                || lower.contains("no such")
                || lower.contains("unknown")
                || lower.contains("not found")
            {
                MailError::NotFound(format!("the folder \"{target}\""))
            } else {
                MailError::Rejected(imap_text(&text))
            }
        }
        other => imap_error(host, other),
    };

    if conn.caps.mv && allow_move_command {
        conn.session.uid_mv(&set, target).await.map_err(no_target)
    } else {
        conn.session
            .uid_copy(&set, target)
            .await
            .map_err(no_target)?;
        delete_selected(conn, host, &set).await
    }
}

async fn op_archive(
    conn: &mut Conn,
    host: &str,
    folder: &str,
    uids: &[u32],
    allow_move_command: bool,
) -> Result<(), MailError> {
    let target = folder_for_role(conn, host, FolderRole::Archive, "Archive").await?;
    op_move(conn, host, folder, uids, &target, allow_move_command).await
}

async fn op_trash(
    conn: &mut Conn,
    host: &str,
    folder: &str,
    uids: &[u32],
    allow_move_command: bool,
) -> Result<(), MailError> {
    let trash = folder_for_role(conn, host, FolderRole::Trash, "Trash").await?;
    if folder == trash {
        open(conn, host, folder, false).await?;
        return delete_selected(conn, host, &uid_set(uids)).await;
    }
    op_move(conn, host, folder, uids, &trash, allow_move_command).await
}

async fn op_keep(
    conn: &mut Conn,
    host: &str,
    role: FolderRole,
    leaf: &str,
    flags: &str,
    mail: &[u8],
) -> Result<(), MailError> {
    let folder = folder_for_role(conn, host, role, leaf).await?;
    conn.session
        .append(&folder, Some(flags), None, mail)
        .await
        .map_err(|e| imap_error(host, e))
}

async fn op_status(conn: &mut Conn, host: &str, folder: &str) -> Result<FolderState, MailError> {
    if folder.trim().is_empty() {
        return Err(MailError::Invalid("no folder was given".to_string()));
    }
    let status = conn
        .session
        .status(folder, "(MESSAGES UIDNEXT UNSEEN)")
        .await
        .map_err(|e| match e {
            ImapError::No(_) => MailError::NotFound(format!("the folder \"{folder}\"")),
            other => imap_error(host, other),
        })?;
    Ok(FolderState {
        total: status.exists,
        uid_next: status.uid_next,
        unseen: status.unseen,
    })
}

impl Shared {
    /// Stores the folder's current state. True if we had an older state and
    /// it was different.
    fn note(&self, folder: &str, now: FolderState) -> bool {
        match lock(&self.watched).insert(folder.to_string(), now) {
            Some(before) => before != now,
            None => false,
        }
    }
}

/// Waits with IMAP IDLE. Takes the connection by value because IDLE needs
/// to own the session while it waits.
async fn op_wait_idle(
    mut conn: Conn,
    host: &str,
    folder: &str,
    wait: Duration,
    shared: &Shared,
) -> Result<(Conn, bool), MailError> {
    let mailbox = open(&mut conn, host, folder, false).await?;
    let now = FolderState {
        total: mailbox.exists,
        uid_next: mailbox.uid_next,
        unseen: None,
    };
    // Mail that came in between two waits must not be missed.
    if shared.note(folder, now) {
        return Ok((conn, true));
    }

    let Conn { session, caps, slot, .. } = conn;
    let mut handle = session.idle();
    handle.init().await.map_err(|e| imap_error(host, e))?;
    let outcome = {
        // Dropping `_stop` early would end the wait at once.
        let (waiting, _stop) = handle.wait_with_timeout(wait);
        waiting.await
    };
    let outcome = outcome.map_err(|e| imap_error(host, e))?;

    let session = match tokio::time::timeout(Duration::from_secs(20), handle.done()).await {
        Ok(Ok(session)) => session,
        Ok(Err(e)) => return Err(imap_error(host, e)),
        // The line went dead while we were waiting.
        Err(_) => {
            return Err(MailError::CannotReach {
                host: host.to_string(),
            })
        }
    };
    let mut conn = Conn {
        session,
        caps,
        last_used: Instant::now(),
        slot,
    };

    let changed = matches!(outcome, IdleResponse::NewData(_));
    if changed {
        let mailbox = open(&mut conn, host, folder, true).await?;
        shared.note(
            folder,
            FolderState {
                total: mailbox.exists,
                uid_next: mailbox.uid_next,
                unseen: None,
            },
        );
    }
    Ok((conn, changed))
}

impl MailClient {
    /// Makes a client for one account. Nothing is connected yet.
    pub fn new(settings: MailSettings) -> Self {
        MailClient {
            settings: Arc::new(settings),
            opts: TestOptions::default(),
            shared: Arc::new(Shared::default()),
        }
    }

    /// The settings this client was made with.
    pub fn settings(&self) -> &MailSettings {
        &self.settings
    }

    /// For tests only. Returns a client with its own, empty connection pool.
    #[doc(hidden)]
    pub fn with_test_options(mut self, opts: TestOptions) -> Self {
        self.opts = opts;
        self.shared = Arc::new(Shared::default());
        self
    }

    fn host(&self) -> &str {
        &self.settings.incoming.host
    }

    /// Takes a signed-in connection from the pool or opens a new one.
    async fn checkout(&self) -> Result<Conn, MailError> {
        let slot = self
            .shared
            .busy
            .clone()
            .acquire_owned()
            .await
            .map_err(|_| MailError::Other("the mail client is closing".to_string()))?;
        let mut conn = self.checkout_conn().await?;
        conn.slot = Some(slot);
        Ok(conn)
    }

    async fn checkout_conn(&self) -> Result<Conn, MailError> {
        loop {
            let candidate = lock(&self.shared.idle).pop();
            let Some(mut conn) = candidate else {
                break;
            };
            let unused_for = conn.last_used.elapsed();
            if unused_for > POOL_MAX_AGE {
                continue;
            }
            if unused_for > POOL_CHECK_AFTER {
                // Servers hang up on quiet connections. Ask before trusting it.
                let alive = tokio::time::timeout(Duration::from_secs(8), conn.session.noop()).await;
                if !matches!(alive, Ok(Ok(()))) {
                    continue;
                }
            }
            return Ok(conn);
        }
        imap::connect(&self.settings, self.opts.danger_accept_invalid_certs).await
    }

    fn checkin(&self, mut conn: Conn) {
        conn.last_used = Instant::now();
        conn.slot = None; // Free the slot for the next call.
        let mut pool = lock(&self.shared.idle);
        pool.retain(|c| c.last_used.elapsed() <= POOL_MAX_AGE);
        if pool.len() >= POOL_MAX_IDLE {
            pool.remove(0);
        }
        pool.push(conn);
    }

    /// Puts the connection back only after a clean result. After an error
    /// (or a timeout) we cannot be sure where the conversation with the
    /// server stands, so the connection is closed instead.
    fn settle<T>(&self, conn: Conn, out: Result<T, MailError>) -> Result<T, MailError> {
        if out.is_ok() {
            self.checkin(conn);
        }
        out
    }

    fn remember_mail(&self, folder: &str, uid: u32, raw: Arc<Vec<u8>>) {
        if raw.len() > CACHE_MAX_BYTES {
            return;
        }
        let mut mails = lock(&self.shared.mails);
        mails.retain(|m| !(m.folder == folder && m.uid == uid));
        mails.push_back(CachedMail {
            folder: folder.to_string(),
            uid,
            raw,
        });
        while mails.len() > CACHE_ENTRIES
            || mails.iter().map(|m| m.raw.len()).sum::<usize>() > CACHE_MAX_BYTES
        {
            mails.pop_front();
        }
    }

    fn recall_mail(&self, folder: &str, uid: u32) -> Option<Arc<Vec<u8>>> {
        lock(&self.shared.mails)
            .iter()
            .find(|m| m.folder == folder && m.uid == uid)
            .map(|m| m.raw.clone())
    }

    async fn fetch_raw(&self, folder: &str, uid: u32) -> Result<RawMail, MailError> {
        let mut conn = self.checkout().await?;
        let out = timed(BIG_TIMEOUT, op_fetch_raw(&mut conn, self.host(), folder, uid)).await;
        self.settle(conn, out)
    }

    /// Signs in to the incoming (IMAP) and the outgoing (SMTP) server and
    /// reports the first problem. Nothing is changed on the servers.
    ///
    /// Typical errors: [`MailError::WrongPassword`],
    /// [`MailError::AppPasswordNeeded`], [`MailError::CannotReach`] (with the
    /// host that failed), [`MailError::Tls`].
    pub async fn check(&self) -> Result<(), MailError> {
        let accept = self.opts.danger_accept_invalid_certs;
        let incoming = async {
            // Always a fresh sign-in: a pooled connection would only prove
            // that the password was right some minutes ago.
            let conn = imap::connect(&self.settings, accept).await?;
            self.checkin(conn);
            Ok::<(), MailError>(())
        };
        let outgoing = smtp::check(&self.settings, accept);
        let (incoming, outgoing) = tokio::join!(incoming, outgoing);
        incoming?;
        outgoing
    }

    /// All folders with their role and counts. Inbox first, then Drafts,
    /// Sent, Archive, Junk, Trash, then the rest by name.
    ///
    /// Roles come from the server's special-use marks when it has them, and
    /// from well-known names ("Sent Items", "[Gmail]/Trash", ...) otherwise.
    pub async fn folders(&self) -> Result<Vec<Folder>, MailError> {
        let mut conn = self.checkout().await?;
        let out = timed(OP_TIMEOUT, op_folders(&mut conn, self.host())).await;
        self.settle(conn, out)
    }

    async fn list_once(
        &self,
        folder: &str,
        limit: u32,
        before_uid: Option<u32>,
        with_structure: bool,
    ) -> Result<Vec<MessageSummary>, MailError> {
        let mut conn = self.checkout().await?;
        let out = timed(
            OP_TIMEOUT,
            op_list(&mut conn, self.host(), folder, limit, before_uid, with_structure),
        )
        .await;
        self.settle(conn, out)
    }

    /// The newest mails of a folder, newest first, at most `limit` (capped at
    /// 500). For the next page pass the smallest `uid` of the page before as
    /// `before_uid`.
    ///
    /// Only headers, flags and the mail's structure are fetched, plus the
    /// first bytes of the text for the preview. Nothing is marked as read.
    pub async fn list(
        &self,
        folder: &str,
        limit: u32,
        before_uid: Option<u32>,
    ) -> Result<Vec<MessageSummary>, MailError> {
        let with_structure = !self.opts.disable_bodystructure;
        match self.list_once(folder, limit, before_uid, with_structure).await {
            // Some server sent a structure our IMAP parser cannot read. Ask
            // again in a simpler way rather than show an empty folder.
            Err(e) if with_structure && is_unreadable_reply(&e) => {
                self.list_once(folder, limit, before_uid, false).await
            }
            other => other,
        }
    }

    async fn search_once(
        &self,
        folder: &str,
        query: &str,
        limit: u32,
        with_structure: bool,
    ) -> Result<Vec<MessageSummary>, MailError> {
        let mut conn = self.checkout().await?;
        let out = timed(
            OP_TIMEOUT,
            op_search(&mut conn, self.host(), folder, query, limit, with_structure),
        )
        .await;
        self.settle(conn, out)
    }

    /// Mails in `folder` where the subject, sender, recipient or body
    /// contains `query` (server-side IMAP SEARCH, not case sensitive on
    /// normal servers). Newest first, at most `limit`. An empty query gives
    /// an empty list.
    ///
    /// If the server refuses that search, the simpler "anywhere in the mail"
    /// search (IMAP `TEXT`, which also looks at the other headers) is used.
    pub async fn search(
        &self,
        folder: &str,
        query: &str,
        limit: u32,
    ) -> Result<Vec<MessageSummary>, MailError> {
        let with_structure = !self.opts.disable_bodystructure;
        match self.search_once(folder, query, limit, with_structure).await {
            Err(e) if with_structure && is_unreadable_reply(&e) => {
                self.search_once(folder, query, limit, false).await
            }
            other => other,
        }
    }

    /// One whole mail: text, HTML and the list of attachments. Does not mark
    /// it as read; call [`MailClient::set_seen`] for that.
    pub async fn message(&self, folder: &str, uid: u32) -> Result<MessageDetail, MailError> {
        let mail = self.fetch_raw(folder, uid).await?;
        let mut detail = detail_from_raw(&mail.raw)
            .ok_or_else(|| MailError::Other("this mail cannot be read".to_string()))?;
        detail.summary.uid = uid;
        detail.summary.seen = mail.seen;
        detail.summary.flagged = mail.flagged;
        detail.summary.answered = mail.answered;
        detail.summary.size = mail.size;
        if detail.summary.date == 0 {
            detail.summary.date = mail.internal_date;
        }
        self.remember_mail(folder, uid, Arc::new(mail.raw));
        Ok(detail)
    }

    /// The decoded bytes of one attachment. `attachment_id` is
    /// [`crate::AttachmentInfo::id`] from [`MailClient::message`].
    ///
    /// The last few opened mails are kept in memory, so this normally needs
    /// no second download.
    pub async fn attachment(
        &self,
        folder: &str,
        uid: u32,
        attachment_id: &str,
    ) -> Result<Vec<u8>, MailError> {
        let raw = match self.recall_mail(folder, uid) {
            Some(raw) => raw,
            None => {
                let raw = Arc::new(self.fetch_raw(folder, uid).await?.raw);
                self.remember_mail(folder, uid, raw.clone());
                raw
            }
        };
        attachment_bytes(&raw, attachment_id)
            .ok_or_else(|| MailError::NotFound("this attachment".to_string()))
    }

    async fn set_flag(
        &self,
        folder: &str,
        uids: &[u32],
        flag: &str,
        on: bool,
    ) -> Result<(), MailError> {
        if uids.is_empty() {
            return Ok(());
        }
        let mut conn = self.checkout().await?;
        let out = timed(
            OP_TIMEOUT,
            op_set_flag(&mut conn, self.host(), folder, uids, flag, on),
        )
        .await;
        self.settle(conn, out)
    }

    /// Marks mails as read (`true`) or unread (`false`).
    pub async fn set_seen(&self, folder: &str, uids: &[u32], seen: bool) -> Result<(), MailError> {
        self.set_flag(folder, uids, "\\Seen", seen).await
    }

    /// Adds or removes the star / flag.
    pub async fn set_flagged(
        &self,
        folder: &str,
        uids: &[u32],
        flagged: bool,
    ) -> Result<(), MailError> {
        self.set_flag(folder, uids, "\\Flagged", flagged).await
    }

    /// Adds or removes the "answered" mark. Call it on the original mail
    /// after a reply was sent.
    pub async fn set_answered(
        &self,
        folder: &str,
        uids: &[u32],
        answered: bool,
    ) -> Result<(), MailError> {
        self.set_flag(folder, uids, "\\Answered", answered).await
    }

    /// Moves mails to another folder. Uses the MOVE command when the server
    /// has it, else copy + delete. The mails get new UIDs in the target.
    ///
    /// [`MailError::NotFound`] if either folder does not exist.
    pub async fn move_to(&self, folder: &str, uids: &[u32], target: &str) -> Result<(), MailError> {
        if uids.is_empty() {
            return Ok(());
        }
        let mut conn = self.checkout().await?;
        let out = timed(
            OP_TIMEOUT,
            op_move(
                &mut conn,
                self.host(),
                folder,
                uids,
                target,
                !self.opts.disable_move,
            ),
        )
        .await;
        self.settle(conn, out)
    }

    /// Moves mails to the Archive folder. If the account has none, a folder
    /// called "Archive" is made. On Gmail this is "All Mail".
    pub async fn archive(&self, folder: &str, uids: &[u32]) -> Result<(), MailError> {
        if uids.is_empty() {
            return Ok(());
        }
        let mut conn = self.checkout().await?;
        let out = timed(
            OP_TIMEOUT,
            op_archive(&mut conn, self.host(), folder, uids, !self.opts.disable_move),
        )
        .await;
        self.settle(conn, out)
    }

    /// Moves mails to Trash (made if missing). Mails that are already in
    /// Trash are deleted for good.
    pub async fn trash(&self, folder: &str, uids: &[u32]) -> Result<(), MailError> {
        if uids.is_empty() {
            return Ok(());
        }
        let mut conn = self.checkout().await?;
        let out = timed(
            OP_TIMEOUT,
            op_trash(&mut conn, self.host(), folder, uids, !self.opts.disable_move),
        )
        .await;
        self.settle(conn, out)
    }

    async fn keep(
        &self,
        role: FolderRole,
        leaf: &str,
        flags: &str,
        mail: &[u8],
    ) -> Result<(), MailError> {
        let mut conn = self.checkout().await?;
        let out = timed(
            BIG_TIMEOUT,
            op_keep(&mut conn, self.host(), role, leaf, flags, mail),
        )
        .await;
        self.settle(conn, out)
    }

    /// Sends a mail over SMTP, then puts a copy into the Sent folder (made if
    /// missing). Gmail and Outlook/Office 365 file sent mail themselves, so no
    /// copy is added there.
    ///
    /// An `Err` means the mail was **not** sent. If it was sent but the copy
    /// could not be saved, the result is `Ok` with `saved_to_sent: false`.
    ///
    /// Ids in `in_reply_to` / `references` may be given with or without `<>`.
    /// A reply should carry the original's `message_id` as `in_reply_to` and
    /// the original's `references` plus its `message_id` as `references`.
    pub async fn send(&self, mail: OutgoingMail) -> Result<SentMail, MailError> {
        let built = compose::build(&self.settings, &mail, true)?;
        smtp::send(
            &self.settings,
            self.opts.danger_accept_invalid_certs,
            &built.envelope,
            &built.for_sending,
        )
        .await?;

        let mut saved_to_sent = provider_saves_sent(&self.settings.outgoing.host);
        if !saved_to_sent {
            // Two tries: the first may hit a pooled connection that just died.
            for _ in 0..2 {
                if self
                    .keep(FolderRole::Sent, "Sent", "(\\Seen)", &built.for_keeping)
                    .await
                    .is_ok()
                {
                    saved_to_sent = true;
                    break;
                }
            }
        }
        Ok(SentMail {
            message_id: built.message_id,
            saved_to_sent,
        })
    }

    /// Saves a mail to the Drafts folder (made if missing), marked as a
    /// draft. Recipients may be empty. Each call adds a new draft; delete the
    /// old one with [`MailClient::trash`] when replacing it.
    pub async fn save_draft(&self, mail: OutgoingMail) -> Result<(), MailError> {
        let built = compose::build(&self.settings, &mail, false)?;
        self.keep(
            FolderRole::Drafts,
            "Drafts",
            "(\\Draft \\Seen)",
            &built.for_keeping,
        )
        .await
    }

    async fn poll(&self, folder: &str) -> Result<FolderState, MailError> {
        let mut conn = self.checkout().await?;
        let out = timed(OP_TIMEOUT, op_status(&mut conn, self.host(), folder)).await;
        self.settle(conn, out)
    }

    async fn wait_by_polling(&self, folder: &str, wait: Duration) -> Result<bool, MailError> {
        let first = self.poll(folder).await?;
        if self.shared.note(folder, first) {
            return Ok(true);
        }
        let deadline = Instant::now() + wait;
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Ok(false);
            }
            tokio::time::sleep(left.min(POLL_EVERY)).await;
            let now = self.poll(folder).await?;
            if self.shared.note(folder, now) {
                return Ok(true);
            }
        }
    }

    /// Waits until something changes in `folder` (new mail, a mail removed,
    /// and with IDLE also flag changes), or until `timeout` is over. Returns
    /// `true` when something changed: list the folder again.
    ///
    /// Uses IMAP IDLE when the server has it, so new mail shows up at once.
    /// Without IDLE the folder's counters are checked once a minute (and once
    /// more at the end of `timeout`). Waits are capped at 25 minutes; just
    /// call it again in a loop.
    ///
    /// Changes that happen between two calls are not lost: the next call
    /// notices that the folder looks different and returns `true` right away.
    /// For that reason the first call for a folder only records what it looks
    /// like; start waiting before (or right after) the first `list`.
    ///
    /// Holds one connection for as long as it waits. Dropping the future
    /// stops the wait and closes that connection.
    pub async fn wait_for_change(&self, folder: &str, timeout: Duration) -> Result<bool, MailError> {
        let wait = timeout.min(MAX_WAIT);
        let conn = self.checkout().await?;
        if conn.caps.idle && !self.opts.disable_idle {
            let guard = wait + Duration::from_secs(90);
            let waiting = op_wait_idle(conn, self.host(), folder, wait, &self.shared);
            match tokio::time::timeout(guard, waiting).await {
                Ok(Ok((conn, changed))) => {
                    self.checkin(conn);
                    Ok(changed)
                }
                Ok(Err(e)) => Err(e),
                Err(_) => Err(MailError::Timeout),
            }
        } else {
            self.checkin(conn);
            self.wait_by_polling(folder, wait).await
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{MailAuth, Security, ServerSettings};

    fn client() -> MailClient {
        let server = ServerSettings {
            host: "mail.example.test".into(),
            port: 993,
            security: Security::Tls,
        };
        MailClient::new(MailSettings {
            email: "aina@example.test".into(),
            display_name: "Aina".into(),
            username: "aina".into(),
            auth: MailAuth::Password("top-secret-pw".into()),
            incoming: server.clone(),
            outgoing: server,
        })
    }

    fn assert_send<T: Send>(_: &T) {}
    fn assert_send_sync<T: Send + Sync>() {}

    #[test]
    fn client_and_its_futures_are_send() {
        assert_send_sync::<MailClient>();
        assert_send_sync::<MailError>();
        let c = client();
        let mail = OutgoingMail::default();
        assert_send(&c.check());
        assert_send(&c.folders());
        assert_send(&c.list("INBOX", 10, None));
        assert_send(&c.search("INBOX", "x", 10));
        assert_send(&c.message("INBOX", 1));
        assert_send(&c.attachment("INBOX", 1, "1"));
        assert_send(&c.set_seen("INBOX", &[1], true));
        assert_send(&c.set_flagged("INBOX", &[1], true));
        assert_send(&c.set_answered("INBOX", &[1], true));
        assert_send(&c.move_to("INBOX", &[1], "Archive"));
        assert_send(&c.archive("INBOX", &[1]));
        assert_send(&c.trash("INBOX", &[1]));
        assert_send(&c.send(mail.clone()));
        assert_send(&c.save_draft(mail));
        assert_send(&c.wait_for_change("INBOX", Duration::from_secs(1)));
    }

    #[test]
    fn debug_of_client_hides_the_password() {
        let shown = format!("{:?}", client());
        assert!(!shown.contains("top-secret-pw"), "{shown}");
        assert!(shown.contains("***"));
    }

    #[test]
    fn mail_cache_keeps_only_a_few() {
        let c = client();
        for uid in 1..=10u32 {
            c.remember_mail("INBOX", uid, Arc::new(vec![uid as u8; 10]));
        }
        assert!(c.recall_mail("INBOX", 1).is_none());
        assert_eq!(c.recall_mail("INBOX", 10).unwrap().len(), 10);
        assert!(c.recall_mail("Other", 10).is_none());
        assert_eq!(lock(&c.shared.mails).len(), CACHE_ENTRIES);
        // Too big to keep at all.
        c.remember_mail("INBOX", 99, Arc::new(vec![0; CACHE_MAX_BYTES + 1]));
        assert!(c.recall_mail("INBOX", 99).is_none());
    }

    #[test]
    fn folder_state_change_is_noticed_once() {
        let shared = Shared::default();
        let a = FolderState {
            total: 3,
            uid_next: Some(4),
            unseen: None,
        };
        let b = FolderState {
            total: 4,
            uid_next: Some(5),
            unseen: None,
        };
        assert!(!shared.note("INBOX", a), "first look only records");
        assert!(!shared.note("INBOX", a));
        assert!(shared.note("INBOX", b));
        assert!(!shared.note("INBOX", b));
        assert!(!shared.note("Other", a));
    }

    #[test]
    fn new_folders_follow_the_server_layout() {
        let f = |id: &str, delim: &str| RawFolder {
            id: id.to_string(),
            delimiter: Some(delim.to_string()),
            marks: vec![],
            no_select: false,
        };
        // Flat layout.
        assert_eq!(new_folder_name(&[f("INBOX", "/"), f("Sent", "/")], "Archive"), "Archive");
        // Only an inbox: nothing to copy the layout from, so keep it simple.
        assert_eq!(new_folder_name(&[f("INBOX", ".")], "Archive"), "Archive");
        // Everything lives under the inbox.
        assert_eq!(
            new_folder_name(&[f("INBOX", "."), f("INBOX.Sent", "."), f("INBOX.Drafts", ".")], "Archive"),
            "INBOX.Archive"
        );
    }

    #[tokio::test]
    async fn empty_uid_lists_do_nothing_and_need_no_network() {
        let c = client();
        c.set_seen("INBOX", &[], true).await.unwrap();
        c.set_flagged("INBOX", &[], true).await.unwrap();
        c.move_to("INBOX", &[], "Archive").await.unwrap();
        c.archive("INBOX", &[]).await.unwrap();
        c.trash("INBOX", &[]).await.unwrap();
    }
}
