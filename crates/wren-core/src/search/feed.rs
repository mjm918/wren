//! Reading chat events for the search index: what one event means for the
//! index, and how a page of events becomes things to store and to remove.
//!
//! Nothing here talks to the server or to the index, so all of it can be
//! tested with made-up events.

use std::collections::{HashMap, HashSet};

use matrix_sdk::{
    deserialized_responses::TimelineEvent,
    ruma::events::{
        room::{
            encrypted::EncryptedEventScheme,
            message::{
                sanitize::remove_plain_reply_fallback, MessageType, Relation,
                RoomMessageEventContent,
            },
            redaction::SyncRoomRedactionEvent,
        },
        AnySyncMessageLikeEvent, AnySyncTimelineEvent, SyncMessageLikeEvent,
    },
};
use wren_index::{message_context, MessageVersion, Piece, PieceKind};

use crate::{
    convert::{is_app_event_type, message_type_content, millis},
    types::MessageContent,
};

/// A short message takes the message before it as context only when that
/// one was written this short a time ago.
const PREVIOUS_WITHIN_MS: i64 = 5 * 60 * 1000;

/// What one event of a chat means for the index.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Seen {
    /// A message as it was first written.
    First {
        id: String,
        sender: String,
        time_ms: i64,
        text: String,
        /// The message it answers, if it is a reply.
        reply_to: Option<String>,
    },
    /// An edit of the message `target`.
    Edit {
        id: String,
        target: String,
        sender: String,
        time_ms: i64,
        text: String,
    },
    /// The message or edit `id` was removed: this is the removal, or the
    /// empty shell the server keeps of a removed event.
    Removed { id: String },
    /// A message this device has no key for.
    Unreadable {
        /// The key that is missing (the id of the Megolm session). Empty
        /// when the event does not say.
        session: String,
        time_ms: i64,
    },
    /// Nothing for the index: who joined, reactions, app data and so on.
    Other,
}

/// The text of a message that people can search for. Empty when there is
/// none (a voice message, a sticker).
pub(crate) fn search_text(content: &MessageContent) -> String {
    fn with_caption(name: &str, caption: &Option<String>) -> String {
        match caption.as_deref().map(str::trim).filter(|c| !c.is_empty()) {
            Some(caption) if caption != name => format!("{caption}\n{name}"),
            _ => name.to_owned(),
        }
    }
    match content {
        MessageContent::Text { body, .. } | MessageContent::Emote { body } => {
            body.trim().to_owned()
        }
        MessageContent::Image { name, caption, .. }
        | MessageContent::File { name, caption, .. }
        | MessageContent::Video { name, caption, .. } => with_caption(name.trim(), caption),
        // A recorded voice message has a made-up file name. An audio file
        // that was sent has a real one.
        MessageContent::Voice {
            is_voice_message: false,
            name,
            ..
        } => name.trim().to_owned(),
        MessageContent::Voice { .. }
        | MessageContent::Redacted
        | MessageContent::UnableToDecrypt
        | MessageContent::Unsupported { .. } => String::new(),
    }
}

/// The text of one message body. A reply may start with a quote of the
/// message it answers (older apps add it): that part is not the sender's
/// own text, so it goes.
fn body_text(msgtype: &MessageType, is_reply: bool) -> String {
    let content = message_type_content(msgtype);
    let text = search_text(&content);
    match content {
        MessageContent::Text { .. } | MessageContent::Emote { .. } if is_reply => {
            remove_plain_reply_fallback(&text).trim().to_owned()
        }
        _ => text,
    }
}

fn read_message(
    id: String,
    sender: String,
    time_ms: i64,
    content: &RoomMessageEventContent,
) -> Seen {
    match &content.relates_to {
        Some(Relation::Replacement(edit)) => Seen::Edit {
            id,
            target: edit.event_id.to_string(),
            sender,
            time_ms,
            text: body_text(&edit.new_content.msgtype, false),
        },
        relation => {
            let reply_to = match relation {
                Some(Relation::Reply(reply)) => Some(reply.in_reply_to.event_id.to_string()),
                Some(Relation::Thread(thread)) if !thread.is_falling_back => thread
                    .in_reply_to
                    .as_ref()
                    .map(|reply| reply.event_id.to_string()),
                _ => None,
            };
            Seen::First {
                id,
                sender,
                time_ms,
                text: body_text(&content.msgtype, reply_to.is_some()),
                reply_to,
            }
        }
    }
}

/// Says what one event means for the index.
pub(crate) fn read(event: &TimelineEvent) -> Seen {
    if event.kind.is_utd() {
        return Seen::Unreadable {
            session: event.kind.session_id().unwrap_or_default().to_owned(),
            time_ms: event.timestamp().map(millis).unwrap_or_default(),
        };
    }
    let Ok(parsed) = event.raw().deserialize() else {
        return Seen::Other;
    };
    let AnySyncTimelineEvent::MessageLike(message) = parsed else {
        return Seen::Other;
    };
    if is_app_event_type(&message.event_type().to_string()) {
        return Seen::Other;
    }
    match message {
        AnySyncMessageLikeEvent::RoomMessage(SyncMessageLikeEvent::Original(m)) => read_message(
            m.event_id.to_string(),
            m.sender.to_string(),
            millis(m.origin_server_ts),
            &m.content,
        ),
        AnySyncMessageLikeEvent::RoomMessage(SyncMessageLikeEvent::Redacted(m)) => Seen::Removed {
            id: m.event_id.to_string(),
        },
        // In an encrypted room a removed message is an encrypted event
        // with nothing in it.
        AnySyncMessageLikeEvent::RoomEncrypted(SyncMessageLikeEvent::Redacted(m)) => {
            Seen::Removed {
                id: m.event_id.to_string(),
            }
        }
        AnySyncMessageLikeEvent::RoomEncrypted(SyncMessageLikeEvent::Original(m)) => {
            // Encrypted and nobody tried the key: count it as not readable.
            let session = match &m.content.scheme {
                EncryptedEventScheme::MegolmV1AesSha2(megolm) => megolm.session_id.clone(),
                _ => String::new(),
            };
            Seen::Unreadable {
                session,
                time_ms: millis(m.origin_server_ts),
            }
        }
        AnySyncMessageLikeEvent::RoomRedaction(SyncRoomRedactionEvent::Original(r)) => {
            // Old rooms name the removed event next to the content, new
            // rooms inside it.
            match r.redacts.or(r.content.redacts) {
                Some(target) => Seen::Removed {
                    id: target.to_string(),
                },
                None => Seen::Other,
            }
        }
        _ => Seen::Other,
    }
}

/// What a run of events asks of the index.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub(crate) struct Batch {
    /// Messages and edits to store.
    pub(crate) versions: Vec<MessageVersion>,
    /// Ids of messages and edits to remove for good.
    pub(crate) removed: Vec<String>,
    /// Messages that could not be read: the missing key and the time.
    pub(crate) unreadable: Vec<(String, i64)>,
}

/// Where the events come from, and what is known about the people.
pub(crate) struct RoomInfo<'a> {
    pub(crate) room_id: &'a str,
    pub(crate) title: &'a str,
    /// Display names by user id. A person not in here keeps the name the
    /// index already has.
    pub(crate) names: &'a HashMap<String, String>,
}

/// The newest message before a run of events: when, its id and what. A
/// very short message right after it takes it as context.
pub(crate) type Previous = Option<(i64, String, String)>;

/// Turns events, oldest first, into things to store and to remove.
/// `previous` is the message before the first event, if it is known, and
/// is moved along to the last message of this run.
pub(crate) fn batch(room: &RoomInfo<'_>, events: &[Seen], previous: &mut Previous) -> Batch {
    let mut out = Batch::default();
    // The texts of this run, to give a short reply the message it answers.
    let texts: HashMap<&str, &str> = events
        .iter()
        .filter_map(|event| match event {
            Seen::First { id, text, .. } => Some((id.as_str(), text.as_str())),
            _ => None,
        })
        .collect();
    // What this run removes or edits. None of that text may be lent to a
    // short answer as context: it is about to leave the index.
    let going: HashSet<&str> = events
        .iter()
        .filter_map(|event| match event {
            Seen::Removed { id } => Some(id.as_str()),
            Seen::Edit { target, .. } => Some(target.as_str()),
            _ => None,
        })
        .collect();
    // One of them is from before this run: it may be the message before,
    // whose id is not known here. Then no context is better.
    if going.iter().any(|id| !texts.contains_key(id)) {
        *previous = None;
    }

    let piece = |id: &str, sender: &str, time_ms: i64, text: &str, context: String| Piece {
        id: id.to_owned(),
        kind: PieceKind::Message,
        source_id: room.room_id.to_owned(),
        source_title: room.title.to_owned(),
        anchor: id.to_owned(),
        author_id: sender.to_owned(),
        author_name: room.names.get(sender).cloned().unwrap_or_default(),
        time_ms,
        text: text.to_owned(),
        context,
    };

    for event in events {
        match event {
            Seen::First {
                id,
                sender,
                time_ms,
                text,
                reply_to,
            } => {
                if text.is_empty() {
                    continue;
                }
                // The message it answers, or the one right before it: its
                // id and its text.
                let answered = reply_to
                    .as_deref()
                    .filter(|id| !going.contains(id))
                    .and_then(|id| texts.get(id).map(|text| (id, *text)))
                    .filter(|(_, text)| !text.trim().is_empty());
                let before = previous
                    .as_ref()
                    .filter(|(at, ..)| (0..=PREVIOUS_WITHIN_MS).contains(&(time_ms - at)))
                    .map(|(_, id, text)| (id.as_str(), text.as_str()));
                let context = message_context(text, answered.map(|a| a.1), before.map(|b| b.1));
                // The index is told whose words these are. It then takes
                // them from what that message reads as there: an edit may
                // have changed it since this event was written.
                let lender = match answered.or(before) {
                    Some((id, _)) if !context.is_empty() => id,
                    _ => "",
                };
                out.versions.push(
                    MessageVersion::first(piece(id, sender, *time_ms, text, context))
                        .with_context_of(lender),
                );
                *previous = if going.contains(id.as_str()) {
                    None
                } else {
                    Some((*time_ms, id.clone(), text.clone()))
                };
            }
            Seen::Edit {
                id,
                target,
                sender,
                time_ms,
                text,
            } => {
                // An edit that leaves no text is kept too: the old text
                // must not stay findable.
                out.versions.push(MessageVersion::edit(
                    piece(target, sender, *time_ms, text, String::new()),
                    id.clone(),
                    *time_ms,
                ));
            }
            Seen::Removed { id } => out.removed.push(id.clone()),
            Seen::Unreadable { session, time_ms } => {
                out.unreadable.push((session.clone(), *time_ms));
            }
            Seen::Other => {}
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use matrix_sdk::{
        deserialized_responses::{UnableToDecryptInfo, UnableToDecryptReason},
        ruma::serde::Raw,
    };
    use serde_json::{json, Value};

    use super::*;
    use crate::NS;

    const ROOM: &str = "!chat:wren.test";
    const AINA: &str = "@aina:wren.test";
    const WEI: &str = "@wei:wren.test";

    fn raw(value: Value) -> Raw<AnySyncTimelineEvent> {
        Raw::new(&value).unwrap().cast_unchecked()
    }

    fn plain(value: Value) -> Seen {
        read(&TimelineEvent::from_plaintext(raw(value)))
    }

    fn message(id: &str, sender: &str, ts: i64, content: Value) -> Value {
        json!({
            "type": "m.room.message",
            "event_id": id,
            "sender": sender,
            "origin_server_ts": ts,
            "content": content,
        })
    }

    fn text(id: &str, sender: &str, ts: i64, body: &str) -> Value {
        message(id, sender, ts, json!({ "msgtype": "m.text", "body": body }))
    }

    #[test]
    fn a_text_message_is_read() {
        assert_eq!(
            plain(text("$1", AINA, 1_000, " We launch on Friday. ")),
            Seen::First {
                id: "$1".into(),
                sender: AINA.into(),
                time_ms: 1_000,
                text: "We launch on Friday.".into(),
                reply_to: None,
            }
        );
    }

    #[test]
    fn an_edit_names_the_message_and_carries_the_new_text() {
        let event = message(
            "$e1",
            AINA,
            2_000,
            json!({
                "msgtype": "m.text",
                "body": "* We launch on Monday.",
                "m.new_content": { "msgtype": "m.text", "body": "We launch on Monday." },
                "m.relates_to": { "rel_type": "m.replace", "event_id": "$1" },
            }),
        );
        assert_eq!(
            plain(event),
            Seen::Edit {
                id: "$e1".into(),
                target: "$1".into(),
                sender: AINA.into(),
                time_ms: 2_000,
                text: "We launch on Monday.".into(),
            }
        );
    }

    #[test]
    fn a_reply_loses_the_quote_and_names_what_it_answers() {
        let event = message(
            "$2",
            WEI,
            3_000,
            json!({
                "msgtype": "m.text",
                "body": "> <@aina:wren.test> We launch on Friday.\n\nok, Friday then",
                "m.relates_to": { "m.in_reply_to": { "event_id": "$1" } },
            }),
        );
        assert_eq!(
            plain(event),
            Seen::First {
                id: "$2".into(),
                sender: WEI.into(),
                time_ms: 3_000,
                text: "ok, Friday then".into(),
                reply_to: Some("$1".into()),
            }
        );
        // A line that starts with ">" in a normal message stays.
        let quote = plain(text("$3", WEI, 4_000, "> not a reply"));
        assert!(matches!(quote, Seen::First { text, .. } if text == "> not a reply"));
    }

    #[test]
    fn files_are_found_by_name_and_caption() {
        let file = message(
            "$f",
            AINA,
            1_000,
            json!({
                "msgtype": "m.file",
                "body": "The numbers for March",
                "filename": "budget-march.xlsx",
                "url": "mxc://wren.test/abc",
            }),
        );
        assert!(matches!(
            plain(file),
            Seen::First { text, .. } if text == "The numbers for March\nbudget-march.xlsx"
        ));
        let picture = message(
            "$p",
            AINA,
            1_000,
            json!({ "msgtype": "m.image", "body": "whiteboard.png", "url": "mxc://wren.test/p" }),
        );
        assert!(matches!(plain(picture), Seen::First { text, .. } if text == "whiteboard.png"));
        // A recorded voice message has no words.
        let voice = message(
            "$v",
            AINA,
            1_000,
            json!({
                "msgtype": "m.audio",
                "body": "Voice message.ogg",
                "url": "mxc://wren.test/v",
                "org.matrix.msc3245.voice": {},
            }),
        );
        assert!(matches!(plain(voice), Seen::First { text, .. } if text.is_empty()));
    }

    #[test]
    fn removals_are_read_in_old_and_new_rooms_and_as_empty_shells() {
        let old_room = json!({
            "type": "m.room.redaction",
            "event_id": "$r1",
            "sender": AINA,
            "origin_server_ts": 5_000,
            "redacts": "$1",
            "content": {},
        });
        assert_eq!(plain(old_room), Seen::Removed { id: "$1".into() });
        let new_room = json!({
            "type": "m.room.redaction",
            "event_id": "$r2",
            "sender": AINA,
            "origin_server_ts": 5_000,
            "content": { "redacts": "$2" },
        });
        assert_eq!(plain(new_room), Seen::Removed { id: "$2".into() });

        // What the server keeps of a removed message: no content.
        let shell = json!({
            "type": "m.room.message",
            "event_id": "$3",
            "sender": AINA,
            "origin_server_ts": 1_000,
            "content": {},
            "unsigned": { "redacted_because": {
                "type": "m.room.redaction", "event_id": "$r3", "sender": AINA,
                "origin_server_ts": 5_000, "content": { "redacts": "$3" },
            } },
        });
        assert_eq!(plain(shell), Seen::Removed { id: "$3".into() });
        let encrypted_shell = json!({
            "type": "m.room.encrypted",
            "event_id": "$4",
            "sender": AINA,
            "origin_server_ts": 1_000,
            "content": {},
            "unsigned": { "redacted_because": {
                "type": "m.room.redaction", "event_id": "$r4", "sender": AINA,
                "origin_server_ts": 5_000, "content": { "redacts": "$4" },
            } },
        });
        assert_eq!(plain(encrypted_shell), Seen::Removed { id: "$4".into() });
    }

    #[test]
    fn a_message_without_its_key_is_counted_not_read() {
        let event = json!({
            "type": "m.room.encrypted",
            "event_id": "$5",
            "sender": AINA,
            "origin_server_ts": 7_000,
            "content": {
                "algorithm": "m.megolm.v1.aes-sha2",
                "ciphertext": "AwgAEnACgAkLmt6qF84IK++J7UDH2Za1YVchHyprqTqsg",
                "device_id": "DEVICE",
                "sender_key": "IlRMeOPX2e0MurIyfWEucYBRVOEEUMrOHqn/8mLqMjA",
                "session_id": "SESSION1",
            },
        });
        let utd = TimelineEvent::from_utd(
            raw(event.clone()),
            UnableToDecryptInfo {
                session_id: Some("SESSION1".into()),
                reason: UnableToDecryptReason::MissingMegolmSession {
                    withheld_code: None,
                },
            },
        );
        let seen = Seen::Unreadable {
            session: "SESSION1".into(),
            time_ms: 7_000,
        };
        assert_eq!(read(&utd), seen);
        // The same when nobody tried to read it yet.
        assert_eq!(plain(event), seen);
    }

    #[test]
    fn app_data_reactions_and_room_changes_are_not_for_the_index() {
        let task = json!({
            "type": format!("{NS}.task.item"),
            "event_id": "$t",
            "sender": AINA,
            "origin_server_ts": 1_000,
            "content": { "title": "Secret task" },
        });
        assert_eq!(plain(task), Seen::Other);
        let reaction = json!({
            "type": "m.reaction",
            "event_id": "$x",
            "sender": AINA,
            "origin_server_ts": 1_000,
            "content": { "m.relates_to": { "rel_type": "m.annotation", "event_id": "$1", "key": "👍" } },
        });
        assert_eq!(plain(reaction), Seen::Other);
        let joined = json!({
            "type": "m.room.member",
            "event_id": "$m",
            "sender": AINA,
            "state_key": AINA,
            "origin_server_ts": 1_000,
            "content": { "membership": "join", "displayname": "Aina" },
        });
        assert_eq!(plain(joined), Seen::Other);
        assert_eq!(plain(json!({ "nonsense": true })), Seen::Other);
    }

    fn first(id: &str, sender: &str, time_ms: i64, text: &str, reply_to: Option<&str>) -> Seen {
        Seen::First {
            id: id.into(),
            sender: sender.into(),
            time_ms,
            text: text.into(),
            reply_to: reply_to.map(Into::into),
        }
    }

    #[test]
    fn a_batch_makes_pieces_with_room_names_and_people() {
        let names = HashMap::from([(AINA.to_owned(), "Aina Rahman".to_owned())]);
        let room = RoomInfo {
            room_id: ROOM,
            title: "launch",
            names: &names,
        };
        let events = [
            first(
                "$1",
                AINA,
                1_000,
                "We launch the new pricing page on Friday at noon.",
                None,
            ),
            first("$2", WEI, 2_000, "", None),
            Seen::Edit {
                id: "$e1".into(),
                target: "$0".into(),
                sender: WEI.into(),
                time_ms: 3_000,
                text: "an older message, changed".into(),
            },
            Seen::Removed { id: "$9".into() },
            Seen::Unreadable {
                session: "S".into(),
                time_ms: 4_000,
            },
            Seen::Other,
        ];
        let mut previous = None;
        let batch = batch(&room, &events, &mut previous);

        assert_eq!(batch.versions.len(), 2, "the empty message is left out");
        let one = &batch.versions[0];
        assert!(one.edit_id.is_empty());
        assert_eq!(one.piece.id, "$1");
        assert_eq!(one.piece.anchor, "$1");
        assert_eq!(one.piece.kind, PieceKind::Message);
        assert_eq!(one.piece.source_id, ROOM);
        assert_eq!(one.piece.source_title, "launch");
        assert_eq!(one.piece.author_id, AINA);
        assert_eq!(one.piece.author_name, "Aina Rahman");
        assert_eq!(one.piece.time_ms, 1_000);
        assert_eq!(one.piece.context, "");

        let edit = &batch.versions[1];
        assert_eq!(edit.piece.id, "$0", "an edit is stored under its message");
        assert_eq!((edit.edit_id.as_str(), edit.edited_ms), ("$e1", 3_000));
        assert_eq!(edit.piece.author_name, "", "an unknown name stays as it is");

        assert_eq!(batch.removed, ["$9"]);
        assert_eq!(batch.unreadable, [("S".to_owned(), 4_000)]);
        assert_eq!(
            previous,
            Some((
                1_000,
                "$1".to_owned(),
                "We launch the new pricing page on Friday at noon.".into()
            ))
        );
    }

    #[test]
    fn a_message_that_is_removed_or_edited_is_not_lent_as_context() {
        let names = HashMap::new();
        let room = RoomInfo {
            room_id: ROOM,
            title: "",
            names: &names,
        };
        let secret = "The door code is 4471 until Friday, keep it to yourself.";
        let contexts = |batch: &Batch| -> Vec<String> {
            batch
                .versions
                .iter()
                .map(|v| v.piece.context.clone())
                .collect()
        };

        // Removed in the same run: not for the reply, not for the next one.
        let events = [
            first("$1", AINA, 1_000, secret, None),
            first("$2", WEI, 2_000, "ok thanks", Some("$1")),
            first("$3", WEI, 2_500, "noted", None),
            Seen::Removed { id: "$1".into() },
        ];
        let mut previous = None;
        let batch = super::batch(&room, &events, &mut previous);
        assert_eq!(contexts(&batch), ["", "", "ok thanks"]);
        assert_eq!(batch.removed, ["$1"]);

        // Edited in the same run: the same.
        let events = [
            first("$1", AINA, 1_000, secret, None),
            first("$2", WEI, 2_000, "ok", None),
            Seen::Edit {
                id: "$e1".into(),
                target: "$1".into(),
                sender: AINA.into(),
                time_ms: 3_000,
                text: "Ask me for the door code.".into(),
            },
        ];
        let mut previous = None;
        let batch = super::batch(&room, &events, &mut previous);
        assert_eq!(contexts(&batch)[..2], ["", ""]);

        // The message before this run is removed in it: it may be the one
        // kept as "the message before", so that is dropped.
        let mut previous = Some((9_000, "$1".to_owned(), secret.to_owned()));
        let batch = super::batch(
            &room,
            &[
                Seen::Removed { id: "$1".into() },
                first("$6", WEI, 9_500, "yes", None),
            ],
            &mut previous,
        );
        assert_eq!(contexts(&batch), [""]);
        assert_eq!(batch.versions[0].context_of, "");
        assert_eq!(previous, Some((9_500, "$6".to_owned(), "yes".to_owned())));
    }

    #[test]
    fn a_short_message_gets_what_it_answers_as_context() {
        let names = HashMap::new();
        let room = RoomInfo {
            room_id: ROOM,
            title: "",
            names: &names,
        };
        let long = "Shall we move the launch of the pricing page to Friday?";
        let events = [
            first("$1", AINA, 1_000, long, None),
            first(
                "$2",
                WEI,
                2_000,
                "Lunch is here, come and eat while it is hot.",
                None,
            ),
            // A reply: the message it answers, not the one before it.
            first("$3", WEI, 3_000, "yes, do it", Some("$1")),
            // Not a reply, soon after: the message before it.
            first("$4", AINA, 4_000, "great", None),
            // Not a reply, much later: nothing.
            first(
                "$5",
                AINA,
                4_000 + PREVIOUS_WITHIN_MS + 1,
                "anyone here?",
                None,
            ),
        ];
        let mut previous = None;
        let batch = batch(&room, &events, &mut previous);
        let contexts: Vec<&str> = batch
            .versions
            .iter()
            .map(|v| v.piece.context.as_str())
            .collect();
        assert_eq!(contexts, ["", "", long, "yes, do it", ""]);
        let lenders: Vec<&str> = batch
            .versions
            .iter()
            .map(|v| v.context_of.as_str())
            .collect();
        assert_eq!(lenders, ["", "", "$1", "$3", ""]);

        // The message before a run is used for its first short message.
        let mut previous = Some((
            9_000,
            "$5".to_owned(),
            "Is the build green again?".to_owned(),
        ));
        let batch = super::batch(
            &room,
            &[first("$6", WEI, 9_500, "yes", None)],
            &mut previous,
        );
        assert_eq!(batch.versions[0].piece.context, "Is the build green again?");
        // The index is told whose words they are.
        assert_eq!(batch.versions[0].context_of, "$5");
        assert_eq!(previous, Some((9_500, "$6".to_owned(), "yes".to_owned())));
    }
}
