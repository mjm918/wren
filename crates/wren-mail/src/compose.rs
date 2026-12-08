//! Building an outgoing mail (headers, MIME parts, encodings) with `lettre`.

use std::time::SystemTime;

use lettre::address::Envelope;
use lettre::message::header::ContentType;
use lettre::message::{Attachment, Mailbox, MessageBuilder, MultiPart, SinglePart};
use lettre::Message;

use crate::error::{short, MailError};
use crate::parse::clean_id;
use crate::types::{Address, MailSettings, OutgoingMail};

/// A mail ready to go out.
pub(crate) struct Built {
    /// `Message-ID` without angle brackets.
    pub message_id: String,
    /// Who it is from and who gets it (including Bcc).
    pub envelope: Envelope,
    /// The bytes for SMTP. The `Bcc` header is left out.
    pub for_sending: Vec<u8>,
    /// The bytes to keep (Sent or Drafts). The `Bcc` header is kept, so the
    /// sender can still see who was on Bcc.
    pub for_keeping: Vec<u8>,
}

/// Header values must stay on one line.
fn one_line(text: &str) -> String {
    text.chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect::<String>()
        .trim()
        .to_string()
}

fn mailbox(addr: &Address) -> Result<Mailbox, MailError> {
    let email = addr.email.trim();
    let parsed: lettre::Address = email
        .parse()
        .map_err(|_| MailError::Invalid(format!("\"{}\" is not a valid email address", short(email))))?;
    let name = one_line(&addr.name);
    Ok(Mailbox::new(if name.is_empty() { None } else { Some(name) }, parsed))
}

fn bracketed(id: &str) -> Option<String> {
    let id: String = clean_id(id)
        .chars()
        .filter(|c| !c.is_whitespace() && !c.is_control() && *c != '<' && *c != '>')
        .collect();
    if id.is_empty() {
        None
    } else {
        Some(format!("<{id}>"))
    }
}

fn new_message_id(from_email: &str) -> String {
    let domain = from_email
        .rsplit_once('@')
        .map(|(_, d)| d.trim())
        .filter(|d| !d.is_empty())
        .unwrap_or("localhost");
    format!("{}@{}", uuid::Uuid::new_v4().simple(), domain)
}

fn body_part(mail: &OutgoingMail) -> Result<BodyPart, MailError> {
    let content = match &mail.html {
        Some(html) => BodyPart::Multi(MultiPart::alternative_plain_html(
            mail.text.clone(),
            html.clone(),
        )),
        None => BodyPart::Single(SinglePart::plain(mail.text.clone())),
    };
    if mail.attachments.is_empty() {
        return Ok(content);
    }

    let mut mixed = match content {
        BodyPart::Multi(m) => MultiPart::mixed().multipart(m),
        BodyPart::Single(s) => MultiPart::mixed().singlepart(s),
    };
    for (i, file) in mail.attachments.iter().enumerate() {
        let mime = file.mime.trim();
        let content_type = ContentType::parse(mime)
            .or_else(|_| ContentType::parse("application/octet-stream"))
            .map_err(|_| MailError::Invalid(format!("bad attachment type \"{}\"", short(mime))))?;
        let mut name = one_line(&file.name);
        if name.is_empty() {
            name = format!("attachment-{}", i + 1);
        }
        mixed = mixed.singlepart(Attachment::new(name).body(file.data.clone(), content_type));
    }
    Ok(BodyPart::Multi(mixed))
}

#[derive(Clone)]
enum BodyPart {
    Single(SinglePart),
    Multi(MultiPart),
}

fn finish(builder: MessageBuilder, body: BodyPart) -> Result<Message, MailError> {
    let built = match body {
        BodyPart::Single(s) => builder.singlepart(s),
        BodyPart::Multi(m) => builder.multipart(m),
    };
    built.map_err(|e| MailError::Invalid(short(e.to_string())))
}

/// Builds the mail. With `need_recipients` off (drafts) a mail without any
/// recipient is fine.
pub(crate) fn build(
    settings: &MailSettings,
    mail: &OutgoingMail,
    need_recipients: bool,
) -> Result<Built, MailError> {
    let from = mailbox(&Address::new(
        settings.display_name.clone(),
        settings.email.clone(),
    ))
    .map_err(|_| MailError::Invalid("the account's own email address is not valid".to_string()))?;

    let nobody = mail.to.is_empty() && mail.cc.is_empty() && mail.bcc.is_empty();
    if need_recipients && nobody {
        return Err(MailError::Invalid("there is nobody to send it to".to_string()));
    }

    let message_id = new_message_id(&settings.email);
    let mut builder = Message::builder()
        .from(from.clone())
        .date(SystemTime::now())
        .message_id(Some(format!("<{message_id}>")))
        .subject(one_line(&mail.subject));
    for a in &mail.to {
        builder = builder.to(mailbox(a)?);
    }
    for a in &mail.cc {
        builder = builder.cc(mailbox(a)?);
    }
    for a in &mail.bcc {
        builder = builder.bcc(mailbox(a)?);
    }

    let parent = mail.in_reply_to.as_deref().and_then(bracketed);
    let mut chain: Vec<String> = mail.references.iter().filter_map(|r| bracketed(r)).collect();
    if let Some(parent) = &parent {
        // The mail we answer always closes the chain.
        if chain.last() != Some(parent) {
            chain.retain(|r| r != parent);
            chain.push(parent.clone());
        }
        builder = builder.in_reply_to(parent.clone());
    }
    if !chain.is_empty() {
        builder = builder.references(chain.join(" "));
    }
    if nobody {
        // lettre wants someone on the envelope. A draft is never handed to
        // SMTP, so the sender stands in.
        let envelope = Envelope::new(Some(from.email.clone()), vec![from.email.clone()])
            .map_err(|e| MailError::Invalid(short(e.to_string())))?;
        builder = builder.envelope(envelope);
    }

    let body = body_part(mail)?;
    let kept = finish(builder.clone().keep_bcc(), body.clone())?;
    let for_keeping = kept.formatted();
    let envelope = kept.envelope().clone();
    let for_sending = if mail.bcc.is_empty() {
        for_keeping.clone()
    } else {
        finish(builder, body)?.formatted()
    };

    Ok(Built {
        message_id,
        envelope,
        for_sending,
        for_keeping,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::parse::{attachment_bytes, detail_from_raw};
    use crate::types::{MailAuth, OutgoingAttachment, Security, ServerSettings};

    fn settings() -> MailSettings {
        let server = ServerSettings {
            host: "mail.example.test".into(),
            port: 993,
            security: Security::Tls,
        };
        MailSettings {
            email: "aina@example.test".into(),
            display_name: "Aina Sørensen".into(),
            username: "aina".into(),
            auth: MailAuth::Password("pw".into()),
            incoming: server.clone(),
            outgoing: server,
        }
    }

    #[test]
    fn builds_a_mail_our_parser_reads_back() {
        let mail = OutgoingMail {
            to: vec![Address::new("Ben Ōkubo", "ben@example.test")],
            cc: vec![Address::new("", "cleo@example.test")],
            bcc: vec![Address::new("Dan", "dan@example.test")],
            subject: "Grüße – 日本語 🎉".into(),
            text: "Hallo Ben,\nüber den Plan später mehr.".into(),
            html: Some("<p>Hallo <b>Ben</b>, über den Plan später mehr.</p>".into()),
            in_reply_to: Some("parent@example.test".into()),
            references: vec!["<root@example.test>".into()],
            attachments: vec![OutgoingAttachment {
                name: "Übersicht 2026.bin".into(),
                mime: "application/octet-stream".into(),
                data: (0..=255u8).cycle().take(3000).collect(),
            }],
        };
        let built = build(&settings(), &mail, true).unwrap();

        assert!(built.message_id.ends_with("@example.test"));
        assert!(!built.message_id.contains('<'));
        // Everyone, Bcc included, is on the envelope.
        let rcpt: Vec<String> = built.envelope.to().iter().map(|a| a.to_string()).collect();
        assert_eq!(
            rcpt,
            vec!["ben@example.test", "cleo@example.test", "dan@example.test"]
        );
        assert_eq!(
            built.envelope.from().map(|a| a.to_string()).as_deref(),
            Some("aina@example.test")
        );

        // What goes over SMTP has no Bcc header; the kept copy has it.
        let sent = String::from_utf8_lossy(&built.for_sending).to_string();
        let kept = String::from_utf8_lossy(&built.for_keeping).to_string();
        assert!(!sent.contains("dan@example.test"));
        assert!(kept.contains("Bcc:") && kept.contains("dan@example.test"));
        // Headers are 7-bit clean (encoded words), never raw UTF-8.
        let head = sent.split("\r\n\r\n").next().unwrap();
        assert!(head.is_ascii(), "{head}");

        let d = detail_from_raw(&built.for_sending).unwrap();
        assert_eq!(d.summary.subject, "Grüße – 日本語 🎉");
        assert_eq!(d.summary.from, Address::new("Aina Sørensen", "aina@example.test"));
        assert_eq!(d.summary.to, vec![Address::new("Ben Ōkubo", "ben@example.test")]);
        assert_eq!(d.summary.cc, vec![Address::new("", "cleo@example.test")]);
        assert_eq!(d.summary.message_id, built.message_id);
        assert_eq!(d.summary.in_reply_to.as_deref(), Some("parent@example.test"));
        assert_eq!(
            d.summary.references,
            vec!["root@example.test", "parent@example.test"]
        );
        assert_eq!(d.text, "Hallo Ben,\nüber den Plan später mehr.");
        assert!(d.html.unwrap().contains("<b>Ben</b>"));
        assert_eq!(d.attachments.len(), 1);
        assert_eq!(d.attachments[0].name, "Übersicht 2026.bin");
        assert_eq!(d.attachments[0].size, 3000);
        assert_eq!(
            attachment_bytes(&built.for_sending, &d.attachments[0].id).unwrap(),
            mail.attachments[0].data
        );
        assert!(d.summary.date > 1_700_000_000);
    }

    #[test]
    fn plain_text_only_is_a_single_part() {
        let mail = OutgoingMail {
            to: vec![Address::new("", "ben@example.test")],
            subject: "Hi".into(),
            text: "Just text.".into(),
            ..Default::default()
        };
        let built = build(&settings(), &mail, true).unwrap();
        let raw = String::from_utf8_lossy(&built.for_sending).to_string();
        assert!(!raw.to_ascii_lowercase().contains("multipart"));
        assert_eq!(built.for_sending, built.for_keeping);
        let d = detail_from_raw(&built.for_sending).unwrap();
        assert_eq!(d.text, "Just text.");
        assert_eq!(d.html, None);
        assert!(d.summary.references.is_empty());
    }

    #[test]
    fn refuses_bad_input() {
        let nobody = OutgoingMail {
            subject: "x".into(),
            ..Default::default()
        };
        assert!(matches!(
            build(&settings(), &nobody, true),
            Err(MailError::Invalid(_))
        ));
        let bad = OutgoingMail {
            to: vec![Address::new("Ben", "not an address")],
            ..Default::default()
        };
        assert!(matches!(
            build(&settings(), &bad, true),
            Err(MailError::Invalid(_))
        ));
    }

    #[test]
    fn a_draft_needs_no_recipient() {
        let draft = OutgoingMail {
            subject: "Unfinished".into(),
            text: "to be continued".into(),
            ..Default::default()
        };
        let built = build(&settings(), &draft, false).unwrap();
        let d = detail_from_raw(&built.for_keeping).unwrap();
        assert_eq!(d.summary.subject, "Unfinished");
        assert!(d.summary.to.is_empty());
        assert_eq!(d.text, "to be continued");
    }

    #[test]
    fn header_injection_is_not_possible() {
        let mail = OutgoingMail {
            to: vec![Address::new("Ben\r\nBcc: evil@example.test", "ben@example.test")],
            subject: "Hi\r\nBcc: evil@example.test".into(),
            text: "x".into(),
            in_reply_to: Some("a@example.test>\r\nBcc: <evil@example.test".into()),
            ..Default::default()
        };
        let built = build(&settings(), &mail, true).unwrap();
        let raw = String::from_utf8_lossy(&built.for_sending).to_string();
        let head = raw.split("\r\n\r\n").next().unwrap();
        assert!(
            !head.lines().any(|l| l.to_ascii_lowercase().starts_with("bcc:")),
            "{head}"
        );
        let rcpt: Vec<String> = built.envelope.to().iter().map(|a| a.to_string()).collect();
        assert_eq!(rcpt, vec!["ben@example.test"]);
    }
}
