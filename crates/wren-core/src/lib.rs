//! `wren-core`: the Matrix core of Wren.
//!
//! One type, [`WrenCore`], does everything the app needs from Matrix:
//! sign-in, the room list, timelines, app data stored as custom events,
//! encryption recovery and device checks.
//!
//! The public types are plain data (strings, numbers, lists) so they cross
//! an FFI bridge without help. Nothing from the Matrix SDK leaks out.
//!
//! ```no_run
//! # async fn demo() -> wren_core::Result<()> {
//! use futures::StreamExt;
//! use wren_core::{CoreConfig, WrenCore};
//!
//! let core = WrenCore::new(CoreConfig {
//!     data_dir: "/tmp/wren-demo".into(),
//!     device_name: "Wren on my Mac".into(),
//! })?;
//! if core.restore().await?.is_none() {
//!     core.login_password("http://127.0.0.1:8008", "ana", "secret").await?;
//! }
//! let mut rooms = core.watch_rooms();
//! while let Some(list) = rooms.next().await {
//!     println!("{} rooms", list.len());
//! }
//! # Ok(()) }
//! ```

// The Matrix SDK's futures are deeply nested; the default limit is too low.
#![recursion_limit = "256"]

use std::pin::Pin;

use futures::Stream;

mod app_events;
mod calls;
mod convert;
mod core;
mod error;
mod media;
mod rooms;
mod search;
mod secret_store;
mod signals;
mod timeline;
mod types;
mod verification;

/// The one namespace for everything Wren adds on top of Matrix: custom event
/// types (`app.wren.task.item`), custom room types, markers. Every such name
/// in this crate is built from this constant, so a rename is one edit here.
pub const NS: &str = "app.wren";

/// Build a name inside the Wren namespace: `app_type("task.item")` gives
/// `"app.wren.task.item"`. A dot at the end is kept, so `app_type("task.")`
/// gives the prefix `"app.wren.task."`.
pub fn app_type(suffix: &str) -> String {
    let suffix = suffix.trim_start_matches('.');
    if suffix.is_empty() {
        NS.to_owned()
    } else {
        format!("{NS}.{suffix}")
    }
}

/// Put a future in a box. Every public async function does this with its
/// body, for two reasons: the Matrix SDK's futures are huge nested types that
/// would otherwise force callers to raise their own `recursion_limit`, and it
/// makes the compiler check that every public future is `Send`.
pub(crate) fn boxed<'a, T>(
    future: impl std::future::Future<Output = T> + Send + 'a,
) -> Pin<Box<dyn std::future::Future<Output = T> + Send + 'a>> {
    Box::pin(future)
}

/// Every stream of this crate has this type: boxed, `Send`, `'static`.
pub type WrenStream<T> = Pin<Box<dyn Stream<Item = T> + Send + 'static>>;

pub use crate::{
    core::WrenCore,
    error::{Result, WrenError},
    search::{
        DocFeed, DocStamp, SearchHit, SearchQuery, SearchResults, SearchSetup, SearchSnippetPart,
        SearchSource, SearchStatus, SmartStatus, SmartStep,
    },
    secret_store::{FileSecretStore, SecretStore, StoredSession},
    timeline::{LOAD_UNTIL_EVENTS, LOAD_UNTIL_TIME},
    types::*,
};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_come_from_the_namespace() {
        assert_eq!(app_type("task.item"), format!("{NS}.task.item"));
        assert_eq!(app_type(".task."), format!("{NS}.task."));
        assert_eq!(app_type(""), NS);
    }

    #[test]
    fn core_is_shareable() {
        fn assert_send_sync_clone<T: Send + Sync + Clone + 'static>() {}
        assert_send_sync_clone::<WrenCore>();
        fn assert_send<T: Send + 'static>() {}
        assert_send::<WrenStream<Vec<RoomSummary>>>();
    }
}
