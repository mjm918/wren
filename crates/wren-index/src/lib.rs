//! The private search index of the Wren team app.
//!
//! Every message and doc the user can read goes into one file on their
//! own computer. They can then search it with plain words or a whole
//! question, in any language, offline and with no AI key. "Ask AI" uses
//! the same index as its knowledge base. Nothing is sent to a server.
//!
//! ```no_run
//! use std::sync::{atomic::AtomicBool, Arc};
//! use wren_index::{FakeEmbedder, Index, Piece, PieceKind, Query};
//!
//! # fn main() -> wren_index::Result<()> {
//! // The key: 32 random bytes, made once and kept in the app's vault.
//! let key = [7u8; 32];
//! let index = Index::open_or_rebuild("/path/to/account/search", &key)?;
//!
//! index.upsert(&[Piece {
//!     id: "$event1".into(),
//!     kind: PieceKind::Message,
//!     source_id: "!room:wren.example".into(),
//!     source_title: "#launch".into(),
//!     anchor: "$event1".into(),
//!     author_id: "@aina:wren.example".into(),
//!     author_name: "Aina".into(),
//!     time_ms: 1_772_590_500_000,
//!     text: "We launch version 2.0 on Friday.".into(),
//!     context: String::new(),
//! }])?;
//!
//! // Words can be found at once.
//! let found = index.search(&Query::new("launch"))?;
//! assert_eq!(found.hits[0].piece.id, "$event1");
//! assert!(!found.used_meaning); // no model yet
//!
//! // With a model, search also finds by meaning. In the app this is a
//! // `LocalModel`; the fake one is for tests.
//! index.set_embedder(Some(Arc::new(FakeEmbedder::default())))?;
//! index.embed_waiting(&AtomicBool::new(false), &mut |_progress| {})?;
//! let found = index.search(&Query::new("when is the release?"))?;
//! assert!(found.used_meaning);
//! # Ok(())
//! # }
//! ```
//!
//! # How it works
//!
//! * **One encrypted file.** SQLite with SQLCipher (AES-256, a check sum
//!   on every page). The file and its `-wal` side file hold no readable
//!   text. The key is 32 random bytes that the app keeps in its vault. A
//!   wrong key opens nothing. The index is only a copy of what the chat
//!   store and the docs hold, so it can be deleted and built again at any
//!   time.
//! * **Words** are found with SQLite's FTS5: exact words, ranked by how
//!   rare and how frequent they are (BM25). Chinese works by character,
//!   so a two-character word is found inside a longer run.
//! * **Meaning** is found with a small language model that runs on this
//!   computer and turns each text into 384 numbers (see [`MINILM`]). A
//!   question finds texts whose numbers point the same way, also across
//!   English, Malay and Chinese. The numbers are stored one byte each and
//!   compared exactly with `sqlite-vec`.
//! * **Both are merged** into one ranked list. See [`Index::search`].
//! * **The model is optional.** Until it is downloaded, and for pieces
//!   whose numbers are not made yet, search works by words and says so
//!   ([`Results::used_meaning`], [`Results::waiting`]).
//! * **Deleting is at once and for real.** [`Index::delete`] and
//!   [`Index::delete_source`] remove text, words and numbers in one step,
//!   and SQLite is told to overwrite the freed bytes.
//!
//! # Notes for the app side
//!
//! **Where the files go.** One index for every signed-in account, in a
//! folder of that account, next to the chat store:
//! `Index::open_or_rebuild(<account dir>/search, &key)`. The key: make 32
//! random bytes once, put them in the vault under a name of their own,
//! and pass them at every start. The model is the same for all accounts:
//! put it in one shared folder, like `<app support>/models/minilm`.
//!
//! **Threads.** Keep one `Arc<Index>` for each account. Every call
//! blocks, so call from background threads (in flutter_rust_bridge:
//! normal functions, not `sync`). Calls can come from many threads at
//! once. A search does not wait for a write.
//!
//! **Feeding messages.**
//! - New message in a room the user is in: [`Index::upsert_messages`]
//!   one [`MessageVersion::first`] of a [`Piece`] with `id` = `anchor` =
//!   the event id and `source_id` = the room id. Use [`message_context`]
//!   for `context`, and say whose words it holds with
//!   [`MessageVersion::with_context_of`]: the index then takes them from
//!   what that message reads as now, so words an edit took out do not
//!   come back. Feed only text the user could read (after decryption).
//!   Skip messages with no text.
//! - Edit: `upsert_messages` a [`MessageVersion::edit`] with the id of
//!   the message, the new text, and the id and time of the edit.
//! - Delete (redaction): [`Index::delete_for_good`] with the id.
//! - Old messages: page backwards through each room in the background and
//!   `upsert_messages` page by page. Keep the paging token with
//!   [`Index::set_mark`]; start from [`Index::get_mark`] after a restart.
//!   Feeding the same message twice costs almost nothing, and the order
//!   does not matter: an old edit never wins over a new one, and a
//!   removed message never comes back.
//! - A message that could not be decrypted yet: feed it when it can.
//! - Room renamed: nothing to do, the next piece carries the new title.
//! - User leaves a room, or is removed: [`Index::delete_source`].
//!
//! **Feeding docs.** When a doc was changed (wait a few seconds after the
//! last edit): `blocks_from_editor_json(doc.document())`, then
//! [`doc_pieces`], then [`Index::replace_source`] with the doc id. Parts
//! that did not change are not worked on again. Doc deleted or access
//! lost: [`Index::delete_source`].
//!
//! **The model.** At start, when [`model_is_downloaded`] says yes:
//! `index.set_embedder(Some(Arc::new(LocalModel::new(MINILM, dir, options))))`.
//! If not, offer the download in Settings ("Smart search, 479 MB") and
//! run [`download_model`] on a thread; it reports progress, can be
//! stopped, and goes on where it stopped. Then set the embedder.
//!
//! **Background work.** After feeding, and after setting the embedder,
//! run [`Index::embed_waiting`] on ONE background thread. Give it an
//! `AtomicBool` to pause it (on battery, when the user types, at quit).
//! Show [`Progress`] or [`Index::stats`] in Settings. When it returns and
//! nobody has searched for a few minutes, call `LocalModel::unload` and
//! [`Index::trim_memory`] to give the memory back.
//!
//! **Ask AI.** [`Index::context_for`] gives the best pieces for a
//! question as numbered blocks, cut to a size budget. Each block maps
//! straight to a `ContextDoc { title, kind, text }` of `wren-ai`; keep
//! `piece_id`, `source_id` and `anchor` to open the message or doc part
//! when the user clicks a source.
//!
//! **Keeping the file small.** After the first big pass of meaning
//! numbers, and after the user left a big room, call [`Index::compact`]
//! once on the background thread.
//!
//! **Backups.** Leave the index and the model out of backups. Both can be
//! made again: the index from the chat store and the docs, the model by
//! downloading it.
//!
//! **Sign-out.** Drop the index, then [`Index::delete_files`] and delete
//! the key from the vault.
//!
//! **A fresh index** ([`Index::started_empty`], also after an update that
//! changed [`SCHEMA_VERSION`]) has no marks, so the feeding above starts
//! from the beginning by itself.
//!
//! All errors are one enum, [`IndexError`], with a plain line for the
//! user in [`IndexError::user_message`].

mod chunk;
mod db;
mod embed;
mod error;
mod index;
mod messages;
#[cfg(feature = "model")]
mod model;
mod search;
mod text;
mod types;

pub use chunk::{
    blocks_from_editor_json, doc_pieces, message_context, DocBlock, DocInfo, DOC_PIECE_WORDS,
    SHORT_MESSAGE_WORDS,
};
pub use db::{KEY_LEN, SCHEMA_VERSION};
pub use embed::{EmbedFor, Embedder, FakeEmbedder};
pub use error::{IndexError, Result};
pub use index::{Index, INDEX_FILE_NAME, PART_WORDS};
pub use messages::MessageVersion;
#[cfg(feature = "model")]
pub use model::{
    download_model, download_model_from, download_model_from_within, model_is_downloaded,
    remove_model, DownloadProgress, LocalModel, ModelFile, ModelOptions, ModelSpec,
    DEFAULT_MODEL_HOST, MINILM,
};
pub use search::MIN_MEANING_SCORE;
pub use types::{
    ContextBlock, ContextOptions, Embedded, Hit, Piece, PieceKind, Progress, Query, Results,
    SnippetPart, Stats, Waiting, Why,
};
