//! Plain owned data types. Nothing here borrows, so they are easy to bridge.

use std::fmt;

use serde::{Deserialize, Serialize};

/// How the connection to a mail server is protected.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Security {
    /// TLS from the first byte (IMAP 993, SMTP 465).
    Tls,
    /// Plain connect, then upgrade with STARTTLS (IMAP 143, SMTP 587).
    StartTls,
    /// No encryption at all. Only for local tests.
    None,
}

/// How to sign in.
///
/// This holds a secret. `Debug` hides it, but `Serialize` does not: keep the
/// serialized form in the OS keychain, not in a plain file.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum MailAuth {
    /// A normal password or an app password.
    Password(String),
    /// An OAuth2 access token. Signs in with SASL XOAUTH2 on IMAP and SMTP.
    /// Getting and refreshing the token is the caller's job.
    OAuthToken(String),
}

impl fmt::Debug for MailAuth {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            MailAuth::Password(_) => f.write_str("Password(***)"),
            MailAuth::OAuthToken(_) => f.write_str("OAuthToken(***)"),
        }
    }
}

/// One server: where it is and how to talk to it.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct ServerSettings {
    pub host: String,
    pub port: u16,
    pub security: Security,
}

/// Everything needed to use one mail account.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MailSettings {
    /// The address mail is sent from.
    pub email: String,
    /// The name shown next to the address in sent mail. May be empty.
    pub display_name: String,
    /// The sign-in name. For most providers this is the full address.
    pub username: String,
    pub auth: MailAuth,
    /// IMAP server.
    pub incoming: ServerSettings,
    /// SMTP server.
    pub outgoing: ServerSettings,
}

impl fmt::Debug for MailSettings {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let auth = match self.auth {
            MailAuth::Password(_) => "Password(***)",
            MailAuth::OAuthToken(_) => "OAuthToken(***)",
        };
        f.debug_struct("MailSettings")
            .field("email", &self.email)
            .field("display_name", &self.display_name)
            .field("username", &self.username)
            .field("auth", &format_args!("{auth}"))
            .field("incoming", &self.incoming)
            .field("outgoing", &self.outgoing)
            .finish()
    }
}

/// What a folder is used for.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum FolderRole {
    Inbox,
    Sent,
    Drafts,
    Archive,
    Junk,
    Trash,
    Other,
}

/// One mailbox on the server.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Folder {
    /// The raw mailbox name. Pass this back as `folder` in other calls.
    pub id: String,
    /// The last part of the name, decoded, ready to show ("Sent Mail").
    pub name: String,
    /// The full name split at the server's separator, decoded
    /// (`["[Gmail]", "Sent Mail"]`). Use it to draw nested folders.
    pub path: Vec<String>,
    pub role: FolderRole,
    pub unread: u32,
    pub total: u32,
}

/// A person in a From/To/Cc line.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Address {
    /// Display name. Empty when the mail gave none.
    pub name: String,
    pub email: String,
}

impl Address {
    pub fn new(name: impl Into<String>, email: impl Into<String>) -> Self {
        Address {
            name: name.into(),
            email: email.into(),
        }
    }
}

/// What a message list shows for one mail.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MessageSummary {
    /// IMAP UID. Only means something together with the folder it came from.
    pub uid: u32,
    /// `Message-ID` without the angle brackets. Empty if the mail has none.
    pub message_id: String,
    /// `In-Reply-To` id without angle brackets, if any.
    pub in_reply_to: Option<String>,
    /// `References` ids without angle brackets, oldest first.
    pub references: Vec<String>,
    /// Same for all mails of one conversation. See [`crate::thread_messages`].
    pub thread_key: String,
    pub from: Address,
    pub to: Vec<Address>,
    pub cc: Vec<Address>,
    pub subject: String,
    /// The first ~140 characters of the readable text.
    pub preview: String,
    /// Unix time in seconds (from the `Date` header, else the server's date).
    pub date: i64,
    pub seen: bool,
    pub flagged: bool,
    pub answered: bool,
    pub has_attachments: bool,
    /// Size of the whole mail in bytes.
    pub size: u32,
}

/// A file inside a mail.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AttachmentInfo {
    /// Pass this to [`crate::MailClient::attachment`]. It is the part index.
    pub id: String,
    pub name: String,
    /// For example `application/pdf`.
    pub mime: String,
    /// Decoded size in bytes.
    pub size: u32,
    /// True for pictures the HTML body shows in place (`cid:` images).
    pub inline: bool,
    /// The `Content-ID` without angle brackets, for matching `cid:` links.
    pub content_id: Option<String>,
}

/// One whole mail, ready to show.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MessageDetail {
    pub summary: MessageSummary,
    /// Plain text with `\n` line ends. Made from the HTML when the mail has
    /// no text part; links then keep their words but lose their addresses.
    pub text: String,
    /// The HTML body as sent, if there is one. Not cleaned: show it in a
    /// sandboxed view and block remote content.
    pub html: Option<String>,
    pub attachments: Vec<AttachmentInfo>,
}

/// A file to send along.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OutgoingAttachment {
    pub name: String,
    /// For example `image/png`. Falls back to `application/octet-stream`.
    pub mime: String,
    pub data: Vec<u8>,
}

impl fmt::Debug for OutgoingAttachment {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OutgoingAttachment")
            .field("name", &self.name)
            .field("mime", &self.mime)
            .field("data", &format_args!("{} bytes", self.data.len()))
            .finish()
    }
}

/// A mail to send or to keep as a draft.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct OutgoingMail {
    pub to: Vec<Address>,
    pub cc: Vec<Address>,
    pub bcc: Vec<Address>,
    pub subject: String,
    pub text: String,
    pub html: Option<String>,
    /// `Message-ID` of the mail this answers (with or without `<>`).
    pub in_reply_to: Option<String>,
    /// The `References` chain, oldest first (with or without `<>`).
    pub references: Vec<String>,
    pub attachments: Vec<OutgoingAttachment>,
}

/// What [`crate::MailClient::send`] gives back.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SentMail {
    /// The new mail's `Message-ID`, without angle brackets.
    pub message_id: String,
    /// False only when the mail went out but the copy could not be put in
    /// the Sent folder. The mail is sent either way: do not send it again.
    pub saved_to_sent: bool,
}

/// One conversation, made by [`crate::thread_messages`].
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Thread {
    pub key: String,
    /// Subject of the first mail, without "Re:" / "Fwd:".
    pub subject: String,
    /// UIDs of the mails, oldest first.
    pub uids: Vec<u32>,
    /// Date of the newest mail (unix seconds).
    pub last_date: i64,
    pub unread_count: u32,
    /// Everyone who wrote in the conversation, in order of first mail.
    pub participants: Vec<Address>,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn settings(auth: MailAuth) -> MailSettings {
        MailSettings {
            email: "aina@example.test".into(),
            display_name: "Aina".into(),
            username: "aina".into(),
            auth,
            incoming: ServerSettings {
                host: "imap.example.test".into(),
                port: 993,
                security: Security::Tls,
            },
            outgoing: ServerSettings {
                host: "smtp.example.test".into(),
                port: 465,
                security: Security::Tls,
            },
        }
    }

    #[test]
    fn debug_hides_secrets() {
        let pw = settings(MailAuth::Password("hunter2-secret".into()));
        let shown = format!("{pw:?} {:?} {:#?}", pw.auth, pw);
        assert!(!shown.contains("hunter2"), "{shown}");
        assert!(shown.contains("Password(***)"));
        assert!(shown.contains("aina@example.test"));

        let tok = settings(MailAuth::OAuthToken("ya29.token-secret".into()));
        let shown = format!("{tok:?} {:?}", tok.auth);
        assert!(!shown.contains("ya29"), "{shown}");
        assert!(shown.contains("OAuthToken(***)"));
    }

    #[test]
    fn settings_round_trip_through_json() {
        let s = settings(MailAuth::Password("pw".into()));
        let json = serde_json::to_string(&s).unwrap();
        let back: MailSettings = serde_json::from_str(&json).unwrap();
        assert_eq!(s, back);
    }

    #[test]
    fn attachment_debug_does_not_dump_bytes() {
        let a = OutgoingAttachment {
            name: "a.bin".into(),
            mime: "application/octet-stream".into(),
            data: vec![7; 5000],
        };
        let shown = format!("{a:?}");
        assert!(shown.contains("5000 bytes"));
        assert!(shown.len() < 200);
    }
}
