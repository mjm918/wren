//! Turning Matrix SDK timeline items into the plain types of this crate.

use matrix_sdk::ruma::{
    events::{
        room::{
            message::{FormattedBody, MessageFormat, MessageType},
            MediaSource,
        },
        StateEventContentChange,
    },
    MilliSecondsSinceUnixEpoch, UInt, UserId,
};
use matrix_sdk_ui::timeline::{
    AnyOtherStateEventContentChange, EventSendState, EventTimelineItem, MembershipChange,
    MsgLikeContent, MsgLikeKind, Profile, TimelineDetails, TimelineItem, TimelineItemContent,
    TimelineItemKind, VirtualTimelineItem,
};

use crate::{types::*, NS};

/// Previews are cut to this many characters.
const PREVIEW_MAX_CHARS: usize = 200;

pub(crate) fn millis(timestamp: MilliSecondsSinceUnixEpoch) -> i64 {
    i64::from(timestamp.0)
}

/// True for event types that belong to the app (`app.wren` and below).
pub(crate) fn is_app_event_type(event_type: &str) -> bool {
    event_type == NS
        || event_type
            .strip_prefix(NS)
            .is_some_and(|rest| rest.starts_with('.'))
}

/// The name to show for a person: display name, else the short user name.
pub(crate) fn display_name_of(profile: &TimelineDetails<Profile>, user_id: &UserId) -> String {
    if let TimelineDetails::Ready(profile) = profile {
        if let Some(name) = profile
            .display_name
            .as_deref()
            .filter(|n| !n.trim().is_empty())
        {
            return name.to_owned();
        }
    }
    user_id.localpart().to_owned()
}

fn shorten(text: &str) -> String {
    let text = text.trim();
    let mut out: String = text.chars().take(PREVIEW_MAX_CHARS).collect();
    if text.chars().count() > PREVIEW_MAX_CHARS {
        out.push('…');
    }
    out
}

/// The opaque string the app hands back to `download_media`.
pub(crate) fn media_source_json(source: &MediaSource) -> String {
    serde_json::to_string(source).unwrap_or_default()
}

fn html_of(formatted: &Option<FormattedBody>) -> Option<String> {
    formatted
        .as_ref()
        .filter(|f| f.format == MessageFormat::Html)
        .map(|f| f.body.clone())
}

fn to_u32(value: Option<UInt>) -> Option<u32> {
    value.and_then(|v| u32::try_from(u64::from(v)).ok())
}

fn to_u64(value: Option<UInt>) -> Option<u64> {
    value.map(u64::from)
}

fn caption_of(caption: Option<&str>) -> Option<String> {
    caption
        .map(str::trim)
        .filter(|c| !c.is_empty())
        .map(ToOwned::to_owned)
}

/// Map the body of an `m.room.message`.
pub(crate) fn message_type_content(msgtype: &MessageType) -> MessageContent {
    match msgtype {
        MessageType::Text(c) => MessageContent::Text {
            body: c.body.clone(),
            html: html_of(&c.formatted),
        },
        MessageType::Notice(c) => MessageContent::Text {
            body: c.body.clone(),
            html: html_of(&c.formatted),
        },
        MessageType::ServerNotice(c) => MessageContent::Text {
            body: c.body.clone(),
            html: None,
        },
        MessageType::Emote(c) => MessageContent::Emote {
            body: c.body.clone(),
        },
        MessageType::Image(c) => {
            let info = c.info.as_deref();
            MessageContent::Image {
                name: c.filename().to_owned(),
                caption: caption_of(c.caption()),
                mxc_or_source_json: media_source_json(&c.source),
                width: to_u32(info.and_then(|i| i.width)),
                height: to_u32(info.and_then(|i| i.height)),
                size: to_u64(info.and_then(|i| i.size)),
            }
        }
        MessageType::File(c) => {
            let info = c.info.as_deref();
            MessageContent::File {
                name: c.filename().to_owned(),
                caption: caption_of(c.caption()),
                mime: info.and_then(|i| i.mimetype.clone()),
                size: to_u64(info.and_then(|i| i.size)),
                source_json: media_source_json(&c.source),
            }
        }
        MessageType::Audio(c) => {
            let info = c.info.as_deref();
            let details = c.audio.as_ref();
            let duration = details
                .map(|d| d.duration)
                .or_else(|| info.and_then(|i| i.duration))
                .unwrap_or_default();
            MessageContent::Voice {
                duration_ms: u64::try_from(duration.as_millis()).unwrap_or(u64::MAX),
                waveform: details
                    .map(|d| {
                        d.waveform
                            .iter()
                            .map(|a| u16::try_from(u64::from(a.get())).unwrap_or(u16::MAX))
                            .collect()
                    })
                    .unwrap_or_default(),
                is_voice_message: c.voice.is_some(),
                name: c.filename().to_owned(),
                source_json: media_source_json(&c.source),
                mime: info.and_then(|i| i.mimetype.clone()),
            }
        }
        MessageType::Video(c) => {
            let info = c.info.as_deref();
            MessageContent::Video {
                name: c.filename().to_owned(),
                caption: caption_of(c.caption()),
                duration_ms: info
                    .and_then(|i| i.duration)
                    .map(|d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX)),
                width: to_u32(info.and_then(|i| i.width)),
                height: to_u32(info.and_then(|i| i.height)),
                size: to_u64(info.and_then(|i| i.size)),
                mime: info.and_then(|i| i.mimetype.clone()),
                source_json: media_source_json(&c.source),
            }
        }
        other => MessageContent::Unsupported {
            kind: other.msgtype().to_owned(),
        },
    }
}

/// Map a message-like timeline item. `None` means "do not show at all".
fn msg_like_content(msg: &MsgLikeContent) -> Option<MessageContent> {
    Some(match &msg.kind {
        MsgLikeKind::Message(message) => message_type_content(message.msgtype()),
        MsgLikeKind::Redacted => MessageContent::Redacted,
        MsgLikeKind::UnableToDecrypt(_) => MessageContent::UnableToDecrypt,
        MsgLikeKind::Sticker(_) => MessageContent::Unsupported {
            kind: "m.sticker".to_owned(),
        },
        MsgLikeKind::Poll(_) => MessageContent::Unsupported {
            kind: "m.poll.start".to_owned(),
        },
        MsgLikeKind::LiveLocation(_) => MessageContent::Unsupported {
            kind: "m.beacon_info".to_owned(),
        },
        MsgLikeKind::Other(other) => {
            let kind = other.event_type().to_string();
            if is_app_event_type(&kind) {
                return None;
            }
            MessageContent::Unsupported { kind }
        }
    })
}

/// One short line that stands for a message.
fn message_content_preview(content: &MessageContent) -> String {
    match content {
        MessageContent::Text { body, .. } => shorten(body),
        MessageContent::Emote { body } => shorten(&format!("* {body}")),
        MessageContent::Image { .. } => "Photo".to_owned(),
        MessageContent::Video { .. } => "Video".to_owned(),
        MessageContent::Voice {
            is_voice_message: true,
            ..
        } => "Voice message".to_owned(),
        MessageContent::Voice { name, .. } => format!("Audio: {name}"),
        MessageContent::File { name, .. } => format!("File: {name}"),
        MessageContent::Redacted => "Message deleted".to_owned(),
        MessageContent::UnableToDecrypt => "Encrypted message".to_owned(),
        MessageContent::Unsupported { kind } => match kind.as_str() {
            "m.sticker" => "Sticker".to_owned(),
            "m.poll.start" => "Poll".to_owned(),
            "m.location" | "m.beacon_info" => "Location".to_owned(),
            _ => "Message".to_owned(),
        },
    }
}

/// Short plain text for the room list and for reply previews. `None` for
/// things that should not be previewed (app data).
pub(crate) fn preview_text(content: &TimelineItemContent) -> Option<String> {
    match content {
        TimelineItemContent::MsgLike(msg) => {
            msg_like_content(msg).map(|content| message_content_preview(&content))
        }
        other => notice_text(other, None),
    }
}

/// A ready-made sentence for joins, leaves, renames and friends. `sender` is
/// the person who did it, when known.
pub(crate) fn notice_text(content: &TimelineItemContent, sender: Option<&str>) -> Option<String> {
    let actor = sender.unwrap_or("Someone");
    match content {
        TimelineItemContent::MsgLike(_) => None,
        TimelineItemContent::MembershipChange(change) => {
            let target = change
                .display_name()
                .filter(|n| !n.trim().is_empty())
                .unwrap_or_else(|| change.user_id().localpart().to_owned());
            Some(match change.change()? {
                MembershipChange::Joined | MembershipChange::InvitationAccepted => {
                    format!("{target} joined.")
                }
                MembershipChange::Left => format!("{target} left."),
                MembershipChange::Invited => format!("{actor} invited {target}."),
                MembershipChange::InvitationRejected => format!("{target} declined the invite."),
                MembershipChange::InvitationRevoked => {
                    format!("{actor} took back the invite for {target}.")
                }
                MembershipChange::Banned => format!("{actor} banned {target}."),
                MembershipChange::Unbanned => format!("{actor} unbanned {target}."),
                MembershipChange::Kicked => format!("{actor} removed {target}."),
                MembershipChange::KickedAndBanned => {
                    format!("{actor} removed and banned {target}.")
                }
                MembershipChange::Knocked => format!("{target} asked to join."),
                MembershipChange::KnockAccepted => format!("{actor} let {target} in."),
                MembershipChange::KnockRetracted => format!("{target} no longer asks to join."),
                MembershipChange::KnockDenied => format!("{actor} said no to {target}."),
                MembershipChange::None
                | MembershipChange::Error
                | MembershipChange::NotImplemented => return None,
            })
        }
        TimelineItemContent::ProfileChange(change) => {
            if let Some(name) = change.displayname_change() {
                let who = name
                    .old
                    .clone()
                    .filter(|n| !n.trim().is_empty())
                    .unwrap_or_else(|| change.user_id().localpart().to_owned());
                return Some(match name.new.as_deref().filter(|n| !n.trim().is_empty()) {
                    Some(new) => format!("{who} changed their name to {new}."),
                    None => format!("{who} removed their name."),
                });
            }
            change
                .avatar_url_change()
                .map(|_| format!("{actor} changed their picture."))
        }
        TimelineItemContent::OtherState(state) => match state.content() {
            AnyOtherStateEventContentChange::RoomName(StateEventContentChange::Original {
                content,
                ..
            }) => Some(format!(
                "{actor} changed the room name to \"{}\".",
                content.name
            )),
            AnyOtherStateEventContentChange::RoomTopic(StateEventContentChange::Original {
                content,
                ..
            }) => Some(format!(
                "{actor} changed the topic to \"{}\".",
                content.topic
            )),
            AnyOtherStateEventContentChange::RoomAvatar(_) => {
                Some(format!("{actor} changed the room picture."))
            }
            AnyOtherStateEventContentChange::RoomCreate(_) => {
                Some(format!("{actor} created the room."))
            }
            AnyOtherStateEventContentChange::RoomEncryption(_) => {
                Some("Messages here are end-to-end encrypted.".to_owned())
            }
            _ => None,
        },
        TimelineItemContent::CallInvite | TimelineItemContent::RtcNotification { .. } => {
            Some(format!("{actor} started a call."))
        }
        TimelineItemContent::FailedToParseMessageLike { .. }
        | TimelineItemContent::FailedToParseState { .. } => None,
    }
}

fn send_state_of(event: &EventTimelineItem) -> SendState {
    match event.send_state() {
        None | Some(EventSendState::Sent { .. }) => SendState::Sent,
        Some(EventSendState::NotSentYet { .. }) => SendState::Sending,
        Some(EventSendState::SendingFailed { error, .. }) => SendState::Failed {
            reason: crate::error::WrenError::from_sdk_ref(error).to_string(),
        },
    }
}

fn reply_preview(msg: &MsgLikeContent) -> Option<ReplyPreview> {
    let details = msg.in_reply_to.as_ref()?;
    let (sender_name, text) = match &details.event {
        TimelineDetails::Ready(embedded) => (
            display_name_of(&embedded.sender_profile, &embedded.sender),
            preview_text(&embedded.content).unwrap_or_default(),
        ),
        _ => (String::new(), String::new()),
    };
    Some(ReplyPreview {
        event_id: details.event_id.to_string(),
        sender_name,
        text,
    })
}

/// True when a reply's quoted message still has to be loaded.
pub(crate) fn reply_needs_details(item: &TimelineItem) -> bool {
    item.as_event()
        .and_then(|event| event.content().as_msglike())
        .and_then(|msg| msg.in_reply_to.as_ref())
        .is_some_and(|details| matches!(details.event, TimelineDetails::Unavailable))
}

/// Map one timeline item. `None` means the item is not shown.
pub(crate) fn timeline_entry(item: &TimelineItem, me: &UserId) -> Option<TimelineEntry> {
    let event = match item.kind() {
        TimelineItemKind::Virtual(VirtualTimelineItem::DateDivider(timestamp)) => {
            return Some(TimelineEntry::DayDivider {
                timestamp_ms: millis(*timestamp),
            });
        }
        TimelineItemKind::Virtual(VirtualTimelineItem::ReadMarker) => {
            return Some(TimelineEntry::ReadMarker);
        }
        TimelineItemKind::Virtual(VirtualTimelineItem::TimelineStart) => return None,
        TimelineItemKind::Event(event) => event,
    };

    let id = item.unique_id().0.clone();
    let timestamp_ms = millis(event.timestamp());
    let sender_name = display_name_of(event.sender_profile(), event.sender());

    let TimelineItemContent::MsgLike(msg) = event.content() else {
        let text = notice_text(event.content(), Some(&sender_name))?;
        return Some(TimelineEntry::Notice {
            id,
            text,
            timestamp_ms,
        });
    };

    let content = msg_like_content(msg)?;
    let is_edited = matches!(&msg.kind, MsgLikeKind::Message(m) if m.is_edited());
    let reactions = event
        .reactions()
        .iter()
        .map(|(key, senders)| Reaction {
            key: key.clone(),
            count: u32::try_from(senders.len()).unwrap_or(u32::MAX),
            by_me: senders.contains_key(me),
        })
        .collect();
    let read_by = event
        .read_receipts()
        .keys()
        .filter(|user| *user != me)
        .map(|user| user.to_string())
        .collect();

    Some(TimelineEntry::Message(MessageItem {
        id,
        event_id: event.event_id().map(|id| id.to_string()),
        sender_id: event.sender().to_string(),
        sender_name,
        timestamp_ms,
        is_own: event.is_own(),
        content,
        reactions,
        send_state: send_state_of(event),
        is_edited,
        read_by,
        reply_to: reply_preview(msg),
    }))
}

#[cfg(test)]
mod tests {
    use matrix_sdk::ruma::{
        events::room::message::{
            AudioMessageEventContent, FileMessageEventContent, ImageMessageEventContent,
            RoomMessageEventContent, UnstableAudioDetailsContentBlock, UnstableVoiceContentBlock,
        },
        owned_mxc_uri,
    };

    use super::*;

    #[test]
    fn app_event_types() {
        assert!(is_app_event_type("app.wren.task.item"));
        assert!(is_app_event_type("app.wren"));
        assert!(!is_app_event_type("app.wrench.x"));
        assert!(!is_app_event_type("m.room.message"));
    }

    #[test]
    fn text_and_html() {
        let plain = RoomMessageEventContent::text_plain("hi");
        assert_eq!(
            message_type_content(&plain.msgtype),
            MessageContent::Text {
                body: "hi".into(),
                html: None
            }
        );
        let html = RoomMessageEventContent::text_html("hi", "<b>hi</b>");
        assert_eq!(
            message_type_content(&html.msgtype),
            MessageContent::Text {
                body: "hi".into(),
                html: Some("<b>hi</b>".into())
            }
        );
    }

    #[test]
    fn media_previews() {
        let image = MessageType::Image(ImageMessageEventContent::plain(
            "cat.png".into(),
            owned_mxc_uri!("mxc://localhost/abc"),
        ));
        let content = message_type_content(&image);
        assert_eq!(message_content_preview(&content), "Photo");
        let MessageContent::Image {
            name,
            mxc_or_source_json,
            ..
        } = content
        else {
            panic!()
        };
        assert_eq!(name, "cat.png");
        assert_eq!(mxc_or_source_json, r#"{"url":"mxc://localhost/abc"}"#);

        let file = MessageType::File(FileMessageEventContent::plain(
            "plan.pdf".into(),
            owned_mxc_uri!("mxc://localhost/def"),
        ));
        assert_eq!(
            message_content_preview(&message_type_content(&file)),
            "File: plan.pdf"
        );
    }

    #[test]
    fn voice_message_keeps_duration_and_waveform() {
        let mut audio = AudioMessageEventContent::plain(
            "voice.ogg".into(),
            owned_mxc_uri!("mxc://localhost/v"),
        );
        audio.audio = Some(UnstableAudioDetailsContentBlock::new(
            std::time::Duration::from_millis(4321),
            vec![0u16.into(), 512u16.into(), 1024u16.into()],
        ));
        audio.voice = Some(UnstableVoiceContentBlock::new());
        let content = message_type_content(&MessageType::Audio(audio.clone()));
        assert_eq!(message_content_preview(&content), "Voice message");
        let MessageContent::Voice {
            duration_ms,
            waveform,
            is_voice_message,
            ..
        } = content
        else {
            panic!()
        };
        assert_eq!(duration_ms, 4321);
        assert_eq!(waveform, vec![0, 512, 1024]);
        assert!(is_voice_message);

        // Plain audio has no voice marker.
        audio.voice = None;
        let content = message_type_content(&MessageType::Audio(audio));
        assert_eq!(message_content_preview(&content), "Audio: voice.ogg");
    }

    #[test]
    fn long_previews_are_cut() {
        let long = "x".repeat(500);
        let content = MessageContent::Text {
            body: long,
            html: None,
        };
        let preview = message_content_preview(&content);
        assert_eq!(preview.chars().count(), PREVIEW_MAX_CHARS + 1);
        assert!(preview.ends_with('…'));
    }

    #[test]
    fn display_name_falls_back_to_localpart() {
        let user = matrix_sdk::ruma::user_id!("@ana:localhost");
        assert_eq!(display_name_of(&TimelineDetails::Unavailable, user), "ana");
    }
}
