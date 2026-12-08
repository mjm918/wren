//! Mail engine for the Wren team app: read mail over IMAP, send over SMTP.
//!
//! ```no_run
//! use wren_mail::{guess_settings, MailAuth, MailClient, MailSettings};
//!
//! # async fn demo() -> Result<(), wren_mail::MailError> {
//! let email = "aina@example.test";
//! let (incoming, outgoing) = guess_settings(email).expect("a provider we know");
//! let client = MailClient::new(MailSettings {
//!     email: email.to_string(),
//!     display_name: "Aina".to_string(),
//!     username: email.to_string(),
//!     auth: MailAuth::Password("app password".to_string()),
//!     incoming,
//!     outgoing,
//! });
//! client.check().await?;
//! for mail in client.list("INBOX", 30, None).await? {
//!     println!("{} - {}", mail.from.email, mail.subject);
//! }
//! # Ok(())
//! # }
//! ```
//!
//! Everything public is an owned, plain type (no lifetimes, no generics, no
//! library types), every method is `async` and its future is `Send`, and
//! [`MailClient`] is `Send + Sync + Clone`. Passwords and tokens never show
//! up in `Debug` output or in errors.
//!
//! Protocol work is done by well-kept crates: `async-imap` (IMAP),
//! `tokio-rustls` (TLS, Mozilla root list, no OpenSSL), `lettre` (SMTP and
//! building mails), `mail-parser` (reading mails) and `html2text`.

mod client;
mod compose;
mod discover;
mod error;
mod folders;
mod imap;
mod parse;
mod providers;
mod smtp;
mod structure;
mod thread;
mod types;

#[doc(hidden)]
pub use client::TestOptions;

pub use client::MailClient;
pub use discover::discover_settings;
pub use error::MailError;
pub use providers::guess_settings;
pub use thread::thread_messages;
pub use types::{
    Address, AttachmentInfo, Folder, FolderRole, MailAuth, MailSettings, MessageDetail,
    MessageSummary, OutgoingAttachment, OutgoingMail, Security, SentMail, ServerSettings, Thread,
};
