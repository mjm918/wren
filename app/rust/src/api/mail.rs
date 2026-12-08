//! Email for the Flutter app: a thin layer over `wren-mail` (IMAP and SMTP).
//!
//! Mail is the one part of Wren that is not end-to-end encrypted: it goes
//! through the person's own mail provider like in any mail app. Passwords are
//! handed in by the app for each open account and are never logged.

use std::collections::HashMap;
use std::sync::RwLock;
use std::time::Duration;

use flutter_rust_bridge::frb;
use wren_mail::{
    Address, Folder, FolderRole, MailAuth, MailClient, MailError, MailSettings, MessageSummary, OutgoingAttachment,
    OutgoingMail, Security, ServerSettings,
};

use super::core::Failure;

type Res<T> = Result<T, Failure>;

impl From<MailError> for Failure {
    fn from(e: MailError) -> Self {
        let debug = format!("{e:?}");
        let kind = debug.split(|c: char| !c.is_alphanumeric()).next().unwrap_or("Other").to_owned();
        Failure { kind, message: e.user_message() }
    }
}

/// The open mail accounts, by the id the app gave them.
static MAIL: RwLock<Option<HashMap<String, MailClient>>> = RwLock::new(None);

fn client(account_id: &str) -> Res<MailClient> {
    MAIL.read()
        .ok()
        .and_then(|m| m.as_ref().and_then(|m| m.get(account_id).cloned()))
        .ok_or(Failure { kind: "NotOpen".into(), message: "This mail account is not connected. Add it again.".into() })
}

/// One mail server: where it is and whether the line to it is encrypted.
pub struct MailServer {
    pub host: String,
    pub port: u16,
    /// False only for test servers on this computer.
    pub secure: bool,
}

pub struct MailServers {
    pub incoming: MailServer,
    pub outgoing: MailServer,
}

pub struct MailLogin {
    pub email: String,
    pub name: String,
    /// The sign-in name when it is not the email address.
    pub username: Option<String>,
    pub password: String,
    pub incoming: MailServer,
    pub outgoing: MailServer,
}

pub struct MailBox {
    pub id: String,
    pub name: String,
    /// inbox, sent, drafts, archive, junk, trash or other.
    pub role: String,
    pub unread: u32,
    pub total: u32,
}

pub struct MailPerson {
    pub name: String,
    pub email: String,
}

/// One mail in a list.
pub struct MailRow {
    pub uid: u32,
    pub message_id: String,
    /// The same for every mail of one conversation.
    pub thread_key: String,
    pub from: MailPerson,
    pub to: Vec<MailPerson>,
    pub cc: Vec<MailPerson>,
    pub subject: String,
    pub preview: String,
    pub date_ms: i64,
    pub seen: bool,
    pub flagged: bool,
    pub has_attachments: bool,
}

pub struct MailFile {
    pub id: String,
    pub name: String,
    pub mime: String,
    pub size: u32,
}

/// One mail, whole.
pub struct MailBody {
    pub row: MailRow,
    pub text: String,
    pub files: Vec<MailFile>,
}

pub struct MailDraft {
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    pub subject: String,
    pub text: String,
    /// Files on this computer to attach.
    pub attachment_paths: Vec<String>,
    pub in_reply_to: Option<String>,
    pub references: Vec<String>,
}

fn security(port: u16, secure: bool) -> Security {
    if !secure {
        Security::None
    } else if matches!(port, 25 | 143 | 587 | 2525) {
        Security::StartTls
    } else {
        Security::Tls
    }
}

fn server(s: MailServer) -> ServerSettings {
    let security = security(s.port, s.secure);
    ServerSettings { host: s.host, port: s.port, security }
}

fn server_out(s: ServerSettings) -> MailServer {
    MailServer { host: s.host, port: s.port, secure: !matches!(s.security, Security::None) }
}

fn servers_out(pair: (ServerSettings, ServerSettings)) -> MailServers {
    MailServers { incoming: server_out(pair.0), outgoing: server_out(pair.1) }
}

fn person(a: Address) -> MailPerson {
    MailPerson { name: a.name, email: a.email }
}

fn row(m: MessageSummary) -> MailRow {
    MailRow {
        uid: m.uid,
        message_id: m.message_id,
        thread_key: m.thread_key,
        from: person(m.from),
        to: m.to.into_iter().map(person).collect(),
        cc: m.cc.into_iter().map(person).collect(),
        subject: m.subject,
        preview: m.preview,
        date_ms: m.date.saturating_mul(1000),
        seen: m.seen,
        flagged: m.flagged,
        has_attachments: m.has_attachments,
    }
}

fn role(r: FolderRole) -> &'static str {
    match r {
        FolderRole::Inbox => "inbox",
        FolderRole::Sent => "sent",
        FolderRole::Drafts => "drafts",
        FolderRole::Archive => "archive",
        FolderRole::Junk => "junk",
        FolderRole::Trash => "trash",
        FolderRole::Other => "other",
    }
}

fn mailbox(f: Folder) -> MailBox {
    MailBox { id: f.id, name: f.name, role: role(f.role).to_owned(), unread: f.unread, total: f.total }
}

/// "Mei Tanaka <mei@example.org>" or just "mei@example.org".
fn address(text: &str) -> Address {
    let text = text.trim();
    match (text.rfind('<'), text.rfind('>')) {
        (Some(open), Some(close)) if open < close => {
            Address::new(text[..open].trim().trim_matches('"'), text[open + 1..close].trim())
        }
        _ => Address::new("", text),
    }
}

async fn outgoing(draft: MailDraft) -> Res<OutgoingMail> {
    let mut attachments = Vec::new();
    for path in draft.attachment_paths {
        let data = tokio::fs::read(&path).await.map_err(|_| Failure {
            kind: "File".into(),
            message: "A file you attached could not be read.".into(),
        })?;
        let name = std::path::Path::new(&path)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "file".into());
        attachments.push(OutgoingAttachment { name, mime: String::new(), data });
    }
    Ok(OutgoingMail {
        to: draft.to.iter().map(|a| address(a)).collect(),
        cc: draft.cc.iter().map(|a| address(a)).collect(),
        bcc: draft.bcc.iter().map(|a| address(a)).collect(),
        subject: draft.subject,
        text: draft.text,
        html: None,
        in_reply_to: draft.in_reply_to,
        references: draft.references,
        attachments,
    })
}

/// The servers of well-known mail providers, without asking the network.
#[frb(sync)]
pub fn mail_guess(email: String) -> Option<MailServers> {
    wren_mail::guess_settings(&email).map(servers_out)
}

/// Like `mail_guess`, but also asks the provider's own setup page.
pub async fn mail_discover(email: String) -> Res<Option<MailServers>> {
    if let Some(known) = wren_mail::guess_settings(&email) {
        return Ok(Some(servers_out(known)));
    }
    Ok(wren_mail::discover_settings(&email).await?.map(servers_out))
}

/// Signs in to a mail account and keeps it open under `account_id`.
pub async fn mail_open(account_id: String, login: MailLogin) -> Res<()> {
    let username = login.username.filter(|u| !u.trim().is_empty()).unwrap_or_else(|| login.email.clone());
    let client = MailClient::new(MailSettings {
        email: login.email,
        display_name: login.name,
        username,
        auth: MailAuth::Password(login.password),
        incoming: server(login.incoming),
        outgoing: server(login.outgoing),
    });
    client.check().await?;
    if let Ok(mut guard) = MAIL.write() {
        guard.get_or_insert_with(HashMap::new).insert(account_id, client);
    }
    Ok(())
}

pub async fn mail_close(account_id: String) {
    if let Ok(mut guard) = MAIL.write() {
        if let Some(map) = guard.as_mut() {
            map.remove(&account_id);
        }
    }
}

pub async fn mail_folders(account_id: String) -> Res<Vec<MailBox>> {
    Ok(client(&account_id)?.folders().await?.into_iter().map(mailbox).collect())
}

/// The newest mails of a folder, newest first. `before_uid` gets the page before.
pub async fn mail_list(account_id: String, folder: String, limit: u32, before_uid: Option<u32>) -> Res<Vec<MailRow>> {
    Ok(client(&account_id)?.list(&folder, limit, before_uid).await?.into_iter().map(row).collect())
}

pub async fn mail_search(account_id: String, folder: String, query: String, limit: u32) -> Res<Vec<MailRow>> {
    Ok(client(&account_id)?.search(&folder, &query, limit).await?.into_iter().map(row).collect())
}

pub async fn mail_read(account_id: String, folder: String, uid: u32) -> Res<MailBody> {
    let detail = client(&account_id)?.message(&folder, uid).await?;
    Ok(MailBody {
        row: row(detail.summary),
        text: detail.text,
        files: detail
            .attachments
            .into_iter()
            .filter(|a| !a.inline)
            .map(|a| MailFile { id: a.id, name: a.name, mime: a.mime, size: a.size })
            .collect(),
    })
}

/// Downloads one attached file to `to_path` and returns that path.
pub async fn mail_save_file(account_id: String, folder: String, uid: u32, file_id: String, to_path: String) -> Res<String> {
    let bytes = client(&account_id)?.attachment(&folder, uid, &file_id).await?;
    tokio::fs::write(&to_path, bytes).await.map_err(|_| Failure {
        kind: "File".into(),
        message: "The file could not be saved there.".into(),
    })?;
    Ok(to_path)
}

/// Marks mails read/unread and flagged/not. `None` leaves that mark alone.
pub async fn mail_mark(account_id: String, folder: String, uids: Vec<u32>, seen: Option<bool>, flagged: Option<bool>) -> Res<()> {
    let client = client(&account_id)?;
    if let Some(seen) = seen {
        client.set_seen(&folder, &uids, seen).await?;
    }
    if let Some(flagged) = flagged {
        client.set_flagged(&folder, &uids, flagged).await?;
    }
    Ok(())
}

pub async fn mail_archive(account_id: String, folder: String, uids: Vec<u32>) -> Res<()> {
    Ok(client(&account_id)?.archive(&folder, &uids).await?)
}

pub async fn mail_trash(account_id: String, folder: String, uids: Vec<u32>) -> Res<()> {
    Ok(client(&account_id)?.trash(&folder, &uids).await?)
}

/// Sends a mail. Returns its message id.
pub async fn mail_send(account_id: String, draft: MailDraft) -> Res<String> {
    let client = client(&account_id)?;
    let mail = outgoing(draft).await?;
    Ok(client.send(mail).await?.message_id)
}

pub async fn mail_save_draft(account_id: String, draft: MailDraft) -> Res<()> {
    let client = client(&account_id)?;
    let mail = outgoing(draft).await?;
    Ok(client.save_draft(mail).await?)
}

/// Waits until something changes in a folder, or `seconds` pass. True when
/// something changed.
pub async fn mail_wait(account_id: String, folder: String, seconds: u32) -> Res<bool> {
    Ok(client(&account_id)?.wait_for_change(&folder, Duration::from_secs(u64::from(seconds))).await?)
}
