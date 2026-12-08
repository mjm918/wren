//! Turning raw mail bytes into our types. All decoding (encoded words in
//! headers, charsets, quoted-printable, base64) is done by `mail-parser`.

use html2text::render::TextDecorator;
use mail_parser::{HeaderValue, Message, MessageParser, MimeHeaders, PartType};

use crate::thread::thread_key_for;
use crate::types::{Address, AttachmentInfo, MessageDetail, MessageSummary};

/// How long a preview is, in characters.
pub(crate) const PREVIEW_CHARS: usize = 140;

/// Strips `<`, `>` and spaces from a message id.
pub(crate) fn clean_id(id: &str) -> String {
    id.trim()
        .trim_start_matches('<')
        .trim_end_matches('>')
        .trim()
        .to_string()
}

fn id_list(value: &HeaderValue<'_>) -> Vec<String> {
    let mut out: Vec<String> = match value {
        HeaderValue::Text(t) => vec![clean_id(t)],
        HeaderValue::TextList(list) => list.iter().map(|t| clean_id(t)).collect(),
        _ => Vec::new(),
    };
    out.retain(|s| !s.is_empty());
    out
}

fn addresses(value: Option<&mail_parser::Address<'_>>) -> Vec<Address> {
    let Some(value) = value else {
        return Vec::new();
    };
    value
        .iter()
        .filter_map(|a| {
            let name = a.name().unwrap_or("").trim().to_string();
            let email = a.address().unwrap_or("").trim().to_string();
            if name.is_empty() && email.is_empty() {
                None
            } else {
                Some(Address { name, email })
            }
        })
        .collect()
}

/// One line of text for a list row: spaces tidied, cut to ~140 characters.
pub(crate) fn make_preview(text: &str) -> String {
    let mut out = String::with_capacity(PREVIEW_CHARS + 8);
    let mut count = 0;
    for word in text.split_whitespace() {
        // Skip what broken or half-fetched text leaves behind.
        let word = word.trim_matches('\u{fffd}');
        if word.is_empty() {
            continue;
        }
        if count > 0 {
            out.push(' ');
            count += 1;
        }
        for c in word.chars() {
            if count >= PREVIEW_CHARS {
                out.push('…');
                return out;
            }
            out.push(c);
            count += 1;
        }
    }
    out
}

/// How HTML turns into text: just the words. No "**bold**" marks, no "# "
/// before headings, and links keep their words but not their addresses.
#[derive(Clone, Debug)]
struct PlainWords;

impl TextDecorator for PlainWords {
    type Annotation = ();

    fn decorate_link_start(&mut self, _url: &str) -> (String, Self::Annotation) {
        (String::new(), ())
    }
    fn decorate_link_end(&mut self) -> String {
        String::new()
    }
    fn decorate_em_start(&self) -> (String, Self::Annotation) {
        (String::new(), ())
    }
    fn decorate_em_end(&self) -> String {
        String::new()
    }
    fn decorate_strong_start(&self) -> (String, Self::Annotation) {
        (String::new(), ())
    }
    fn decorate_strong_end(&self) -> String {
        String::new()
    }
    fn decorate_strikeout_start(&self) -> (String, Self::Annotation) {
        (String::new(), ())
    }
    fn decorate_strikeout_end(&self) -> String {
        String::new()
    }
    fn decorate_code_start(&self) -> (String, Self::Annotation) {
        (String::new(), ())
    }
    fn decorate_code_end(&self) -> String {
        String::new()
    }
    fn decorate_preformat_first(&self) -> Self::Annotation {}
    fn decorate_preformat_cont(&self) -> Self::Annotation {}
    fn decorate_image(&mut self, _src: &str, title: &str) -> (String, Self::Annotation) {
        // Pictures become their description, or nothing.
        (title.to_string(), ())
    }
    fn header_prefix(&self, _level: usize) -> String {
        String::new()
    }
    fn quote_prefix(&self) -> String {
        "> ".to_string()
    }
    fn unordered_item_prefix(&self) -> String {
        "- ".to_string()
    }
    fn ordered_item_prefix(&self, i: i64) -> String {
        format!("{i}. ")
    }
    fn make_subblock_decorator(&self) -> Self {
        PlainWords
    }
}

/// Readable plain text from an HTML body.
pub(crate) fn html_to_text(html: &str) -> String {
    // A very wide page: a paragraph should stay one line that the UI wraps
    // itself, not be cut at 80 columns.
    const WIDTH: usize = 100_000;
    let rendered = html2text::config::with_decorator(PlainWords)
        // Mail HTML is full of tables used for layout. Raw mode reads their
        // cells top to bottom instead of drawing columns.
        .raw_mode(true)
        .no_link_wrapping()
        .string_from_read(html.as_bytes(), WIDTH);
    let text = match rendered {
        Ok(t) => t,
        // html2text gives up on some very broken pages; mail-parser's simple
        // tag stripper never does.
        Err(_) => mail_parser::decoders::html::html_to_text(html),
    };
    tidy_text(&text)
}

/// Drops trailing spaces and squeezes runs of blank lines down to one.
fn tidy_text(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut blank_run = 0;
    for line in text.lines() {
        let line = line.trim_end();
        if line.trim().is_empty() {
            blank_run += 1;
            continue;
        }
        if !out.is_empty() {
            out.push('\n');
            if blank_run > 0 {
                out.push('\n');
            }
        }
        blank_run = 0;
        out.push_str(line);
    }
    out
}

/// The header fields of a summary. Flags, uid, size and preview are not known
/// from headers and are left at their defaults.
pub(crate) fn summary_from_message(msg: &Message<'_>) -> MessageSummary {
    let message_id = msg.message_id().map(clean_id).unwrap_or_default();
    let references = id_list(msg.references());
    let in_reply_to = id_list(msg.in_reply_to()).into_iter().next();
    let subject = msg
        .subject()
        .map(|s| s.split_whitespace().collect::<Vec<_>>().join(" "))
        .unwrap_or_default();
    let thread_key = thread_key_for(&message_id, in_reply_to.as_deref(), &references, &subject);

    MessageSummary {
        message_id,
        in_reply_to,
        references,
        thread_key,
        from: addresses(msg.from()).into_iter().next().unwrap_or_default(),
        to: addresses(msg.to()),
        cc: addresses(msg.cc()),
        subject,
        date: msg.date().map(|d| d.to_timestamp()).unwrap_or(0),
        ..Default::default()
    }
}

/// Parses a header block (as fetched with `BODY.PEEK[HEADER...]`).
pub(crate) fn summary_from_headers(headers: &[u8]) -> MessageSummary {
    match MessageParser::default().parse(headers) {
        Some(msg) => summary_from_message(&msg),
        None => MessageSummary::default(),
    }
}

/// Used when the server's BODYSTRUCTURE cannot be read: works from the
/// headers plus the first bytes of the body.
///
/// A mail that is one single text part gets a real preview. A multipart mail
/// gets none (half a MIME tree cannot be decoded safely), and "has
/// attachments" is a guess from the content type.
pub(crate) fn summary_from_headers_and_text(headers: &[u8], text_start: &[u8]) -> MessageSummary {
    let Some(head) = MessageParser::default().parse(headers) else {
        return MessageSummary::default();
    };
    let mut summary = summary_from_message(&head);

    let content_type = head.content_type();
    let is_multipart = content_type.is_some_and(|ct| ct.ctype().eq_ignore_ascii_case("multipart"));
    if is_multipart {
        summary.has_attachments = content_type
            .and_then(|ct| ct.subtype())
            .is_some_and(|s| s.eq_ignore_ascii_case("mixed"));
        return summary;
    }

    let mut raw = Vec::with_capacity(headers.len() + text_start.len() + 2);
    raw.extend_from_slice(headers);
    if !headers.ends_with(b"\r\n\r\n") && !headers.ends_with(b"\n\n") {
        raw.extend_from_slice(b"\r\n");
    }
    raw.extend_from_slice(text_start);
    if let Some(msg) = MessageParser::default().parse(&raw) {
        summary.preview = make_preview(&body_text(&msg));
    }
    summary
}

/// All text bodies joined. HTML-only mails are turned into text.
fn body_text(msg: &Message<'_>) -> String {
    let mut pieces: Vec<String> = Vec::new();
    for &id in &msg.text_body {
        match msg.parts.get(id as usize).map(|p| &p.body) {
            Some(PartType::Text(t)) => pieces.push(t.trim_end().replace("\r\n", "\n")),
            Some(PartType::Html(h)) => pieces.push(html_to_text(h)),
            _ => {}
        }
    }
    pieces.retain(|p| !p.trim().is_empty());
    pieces.join("\n\n")
}

fn body_html(msg: &Message<'_>) -> Option<String> {
    let mut pieces: Vec<&str> = Vec::new();
    for &id in &msg.html_body {
        if let Some(PartType::Html(h)) = msg.parts.get(id as usize).map(|p| &p.body) {
            pieces.push(h.as_ref());
        }
    }
    if pieces.is_empty() {
        None
    } else {
        Some(pieces.join("\n"))
    }
}

fn extension_for(mime: &str) -> &'static str {
    match mime {
        "image/png" => ".png",
        "image/jpeg" => ".jpg",
        "image/gif" => ".gif",
        "image/webp" => ".webp",
        "image/svg+xml" => ".svg",
        "application/pdf" => ".pdf",
        "application/zip" => ".zip",
        "text/plain" => ".txt",
        "text/html" => ".html",
        "text/calendar" => ".ics",
        "text/csv" => ".csv",
        "message/rfc822" => ".eml",
        _ => "",
    }
}

/// Signature blobs of signed mail. Real files to a parser, noise to a reader.
pub(crate) fn is_signature_mime(mime: &str) -> bool {
    matches!(
        mime,
        "application/pkcs7-signature" | "application/x-pkcs7-signature" | "application/pgp-signature"
    )
}

fn attachments_of(msg: &Message<'_>, html: Option<&str>) -> Vec<AttachmentInfo> {
    let mut out = Vec::new();
    for &id in &msg.attachments {
        let Some(part) = msg.parts.get(id as usize) else {
            continue;
        };
        let mime = match part.content_type() {
            Some(ct) => match ct.subtype() {
                Some(sub) => format!("{}/{}", ct.ctype(), sub).to_ascii_lowercase(),
                None => ct.ctype().to_ascii_lowercase(),
            },
            None => match &part.body {
                PartType::Message(_) => "message/rfc822".to_string(),
                PartType::Text(_) => "text/plain".to_string(),
                PartType::Html(_) => "text/html".to_string(),
                _ => "application/octet-stream".to_string(),
            },
        };
        let content_id = part.content_id().map(clean_id).filter(|c| !c.is_empty());
        let fallback = || format!("attachment-{id}{}", extension_for(&mime));
        let name = match part.attachment_name().map(str::trim).filter(|n| !n.is_empty()) {
            Some(n) => safe_file_name(n).unwrap_or_else(fallback),
            None => match &part.body {
                PartType::Message(inner) => {
                    let subject = inner.subject().unwrap_or("").trim();
                    safe_file_name(&format!("{subject}.eml"))
                        .filter(|n| n != ".eml")
                        .unwrap_or_else(|| "message.eml".to_string())
                }
                _ => fallback(),
            },
        };
        // "Inline" here means: the HTML shows it in place through a cid: link.
        let inline = match (&content_id, html) {
            (Some(cid), Some(html)) => html.contains(&format!("cid:{cid}")),
            _ => false,
        };
        out.push(AttachmentInfo {
            id: id.to_string(),
            name,
            mime,
            size: part.contents().len() as u32,
            inline,
            content_id,
        });
    }
    out
}

/// A file name from a mail, made safe to save: the sender picks it, so it
/// may try to point somewhere else (`../../x`, `C:\\x`, `/etc/x`) or to look
/// like something else (`photo<RLO>gpj.exe` shows as `photoexe.jpg`). Keeps
/// only the last part, drops control and invisible characters, and refuses
/// `.`, `..` and names Windows keeps for devices (`CON`, `NUL`, `COM1`...).
pub(crate) fn safe_file_name(raw: &str) -> Option<String> {
    let last = raw.rsplit(['/', '\\']).next().unwrap_or("");
    let clean: String = last
        .chars()
        .filter(|&c| !c.is_control() && !is_invisible(c) && !matches!(c, ':' | '*' | '?' | '"' | '<' | '>' | '|'))
        .collect();
    let clean = clean.trim().trim_end_matches('.').trim();
    if clean.is_empty() || clean.chars().all(|c| c == '.') {
        return None;
    }
    let stem = clean.split('.').next().unwrap_or("").trim().to_ascii_uppercase();
    let device = matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || (stem.len() == 4
            && (stem.starts_with("COM") || stem.starts_with("LPT"))
            && stem.as_bytes()[3].is_ascii_digit());
    if device {
        return None;
    }
    Some(clean.chars().take(200).collect())
}

/// Characters that change how text shows without showing themselves:
/// direction marks and overrides, zero-width ones, the byte-order mark.
fn is_invisible(c: char) -> bool {
    matches!(c,
        '\u{00AD}' | '\u{061C}' | '\u{180E}'
        | '\u{200B}'..='\u{200F}'
        | '\u{202A}'..='\u{202E}'
        | '\u{2060}'..='\u{2064}'
        | '\u{2066}'..='\u{206F}'
        | '\u{FEFF}'
        | '\u{FFF9}'..='\u{FFFB}')
}

/// Parses a whole mail. `uid`, flags and `size` are filled in by the caller.
pub(crate) fn detail_from_raw(raw: &[u8]) -> Option<MessageDetail> {
    let msg = MessageParser::default().parse(raw)?;
    let mut summary = summary_from_message(&msg);
    let text = body_text(&msg);
    let html = body_html(&msg);
    let attachments = attachments_of(&msg, html.as_deref());

    summary.preview = make_preview(&text);
    summary.has_attachments = attachments
        .iter()
        .any(|a| !a.inline && !is_signature_mime(&a.mime));
    summary.size = raw.len() as u32;

    Some(MessageDetail {
        summary,
        text,
        html,
        attachments,
    })
}

/// The decoded bytes of one attachment, by the id from [`AttachmentInfo`].
pub(crate) fn attachment_bytes(raw: &[u8], attachment_id: &str) -> Option<Vec<u8>> {
    let id: u32 = attachment_id.trim().parse().ok()?;
    let msg = MessageParser::default().parse(raw)?;
    if !msg.attachments.contains(&id) {
        return None;
    }
    let part = msg.parts.get(id as usize)?;
    Some(part.contents().to_vec())
}

/// Decodes the first bytes of one text part, fetched on its own, into a
/// preview. `truncated` says the part was longer than what we fetched.
pub(crate) fn preview_from_part(
    is_html: bool,
    charset: Option<&str>,
    transfer_encoding: &str,
    data: &[u8],
    truncated: bool,
) -> String {
    let safe = |s: &str| -> String {
        s.chars()
            .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.' | ':' | '+'))
            .collect()
    };
    let encoding = safe(transfer_encoding).to_ascii_lowercase();
    let mut data = data;
    if truncated && encoding == "base64" {
        // Cut back to whole base64 lines (or whole groups of four) so the
        // decoder is not handed half a group.
        if let Some(pos) = data.iter().rposition(|b| *b == b'\n') {
            data = &data[..pos];
        } else {
            data = &data[..data.len() - data.len() % 4];
        }
    }

    // Wrap the piece in a tiny mail so mail-parser does the decoding.
    let mut raw = Vec::with_capacity(data.len() + 128);
    raw.extend_from_slice(b"Content-Type: text/");
    raw.extend_from_slice(if is_html { b"html" } else { b"plain" });
    if let Some(cs) = charset.map(safe).filter(|c| !c.is_empty()) {
        raw.extend_from_slice(format!("; charset=\"{cs}\"").as_bytes());
    }
    raw.extend_from_slice(b"\r\n");
    if !encoding.is_empty() {
        raw.extend_from_slice(format!("Content-Transfer-Encoding: {encoding}\r\n").as_bytes());
    }
    raw.extend_from_slice(b"\r\n");
    raw.extend_from_slice(data);

    let Some(msg) = MessageParser::default().parse(&raw) else {
        return String::new();
    };
    let text = match msg.parts.first().map(|p| &p.body) {
        Some(PartType::Text(t)) => t.to_string(),
        Some(PartType::Html(h)) => html_to_text(h),
        _ => String::new(),
    };
    make_preview(&text)
}

#[cfg(test)]
mod tests {
    #[test]
    fn file_names_from_mail_cannot_point_elsewhere() {
        use super::safe_file_name as f;
        assert_eq!(f("report.pdf").as_deref(), Some("report.pdf"));
        assert_eq!(f("../../Library/LaunchAgents/x.plist").as_deref(), Some("x.plist"));
        assert_eq!(f("..\\..\\Windows\\evil.exe").as_deref(), Some("evil.exe"));
        assert_eq!(f("C:\\x\\a.txt").as_deref(), Some("a.txt"));
        assert_eq!(f("/etc/passwd").as_deref(), Some("passwd"));
        assert_eq!(f("a\u{0}b\nc.txt").as_deref(), Some("abc.txt"));
        assert_eq!(f(".."), None);
        assert_eq!(f("../"), None);
        assert_eq!(f("   "), None);
        assert_eq!(f("Bericht Übersicht.pdf").as_deref(), Some("Bericht Übersicht.pdf"));
        assert_eq!(f("photo\u{202E}gpj.exe").as_deref(), Some("photogpj.exe"));
        assert_eq!(f("a\u{200B}\u{2066}b\u{FEFF}.txt").as_deref(), Some("ab.txt"));
        assert_eq!(f("CON"), None);
        assert_eq!(f("nul.txt"), None);
        assert_eq!(f("com1.log"), None);
        assert_eq!(f("console.txt").as_deref(), Some("console.txt"));
        assert_eq!(f("COM.txt").as_deref(), Some("COM.txt"));
    }

    use super::*;

    const ENCODED_SUBJECT: &[u8] = b"From: =?UTF-8?B?QWluYSBTw7hyZW5zZW4=?= <aina@example.test>\r\n\
To: \"Ben, the Builder\" <ben@example.test>, =?ISO-8859-1?Q?Cl=E9o?= <cleo@example.test>\r\n\
Cc: team: dan@example.test, eve@example.test;\r\n\
Subject: =?UTF-8?Q?Gr=C3=BC=C3=9Fe_aus_K=C3=B6ln?=\r\n =?UTF-8?B?IOKAkyDml6XmnKzoqp4g8J+OiQ==?=\r\n\
Date: Tue, 01 Dec 2026 10:15:30 +0100\r\n\
Message-ID: <root-1@example.test>\r\n\
In-Reply-To: <parent-9@example.test>\r\n\
References: <first-1@example.test>\r\n <parent-9@example.test>\r\n\
MIME-Version: 1.0\r\n\
Content-Type: text/plain; charset=ISO-8859-1\r\n\
Content-Transfer-Encoding: quoted-printable\r\n\
\r\n\
Caf=E9 um 10 Uhr?   Bis\r\ngleich,=20\r\nAina\r\n";

    #[test]
    fn decodes_encoded_headers_and_charsets() {
        let d = detail_from_raw(ENCODED_SUBJECT).unwrap();
        let s = &d.summary;
        assert_eq!(s.subject, "Grüße aus Köln – 日本語 🎉");
        assert_eq!(s.from, Address::new("Aina Sørensen", "aina@example.test"));
        assert_eq!(
            s.to,
            vec![
                Address::new("Ben, the Builder", "ben@example.test"),
                Address::new("Cléo", "cleo@example.test"),
            ]
        );
        // Group syntax ("team: a, b;") is flattened.
        assert_eq!(
            s.cc,
            vec![
                Address::new("", "dan@example.test"),
                Address::new("", "eve@example.test"),
            ]
        );
        assert_eq!(s.message_id, "root-1@example.test");
        assert_eq!(s.in_reply_to.as_deref(), Some("parent-9@example.test"));
        assert_eq!(
            s.references,
            vec!["first-1@example.test", "parent-9@example.test"]
        );
        assert_eq!(s.thread_key, "id:first-1@example.test");
        // 2026-12-01 09:15:30 UTC
        assert_eq!(s.date, 1_796_116_530);
        assert_eq!(d.text, "Café um 10 Uhr?   Bis\ngleich, \nAina");
        assert_eq!(s.preview, "Café um 10 Uhr? Bis gleich, Aina");
        assert_eq!(d.html, None);
        assert!(d.attachments.is_empty());
        assert!(!s.has_attachments);
    }

    #[test]
    fn header_block_alone_is_enough_for_a_summary() {
        let end = ENCODED_SUBJECT
            .windows(4)
            .position(|w| w == b"\r\n\r\n")
            .unwrap()
            + 4;
        let s = summary_from_headers(&ENCODED_SUBJECT[..end]);
        assert_eq!(s.subject, "Grüße aus Köln – 日本語 🎉");
        assert_eq!(s.from.email, "aina@example.test");
        assert_eq!(s.references.len(), 2);
        assert_eq!(summary_from_headers(b""), MessageSummary::default());
    }

    const HTML_ONLY: &[u8] = b"From: News <news@example.test>\r\n\
To: aina@example.test\r\n\
Subject: Weekly update\r\n\
Message-ID: <html-1@example.test>\r\n\
Date: Mon, 30 Nov 2026 08:00:00 +0000\r\n\
MIME-Version: 1.0\r\n\
Content-Type: text/html; charset=utf-8\r\n\
Content-Transfer-Encoding: base64\r\n\
\r\n\
PGh0bWw+PGhlYWQ+PHN0eWxlPnAge2NvbG9yOiByZWR9PC9zdHlsZT48dGl0bGU+aWdub3JlZDwv\r\n\
dGl0bGU+PC9oZWFkPjxib2R5PjxoMT5IZWxsbyBBaW5hPC9oMT48cD5Zb3VyIDxiPndlZWtseTwv\r\n\
Yj4gdXBkYXRlIGlzIGhlcmUuPC9wPjxwPlNlZSA8YSBocmVmPSJodHRwczovL2V4YW1wbGUudGVz\r\n\
dC9yZXBvcnQiPnRoZSByZXBvcnQ8L2E+LjwvcD48dWw+PGxpPk9uZTwvbGk+PGxpPlR3bzwvbGk+\r\n\
PC91bD48c2NyaXB0PmFsZXJ0KDEpPC9zY3JpcHQ+PC9ib2R5PjwvaHRtbD4=\r\n";

    #[test]
    fn html_only_mail_gets_readable_text() {
        let d = detail_from_raw(HTML_ONLY).unwrap();
        let html = d.html.as_deref().unwrap();
        assert!(html.contains("<h1>Hello Aina</h1>"));
        assert!(d.text.contains("Hello Aina"), "{:?}", d.text);
        assert!(d.text.contains("Your weekly update is here."), "{:?}", d.text);
        assert!(d.text.contains("the report"), "{:?}", d.text);
        assert!(d.text.contains("One") && d.text.contains("Two"));
        // No tags, no CSS, no script, no page title in the text.
        for bad in ["<", "color", "alert", "ignored"] {
            assert!(!d.text.contains(bad), "{bad:?} leaked into {:?}", d.text);
        }
        assert!(d.summary.preview.starts_with("Hello Aina"));
        assert!(d.attachments.is_empty());
    }

    const WITH_FILES: &[u8] = b"From: Aina <aina@example.test>\r\n\
To: ben@example.test\r\n\
Subject: Files\r\n\
Message-ID: <files-1@example.test>\r\n\
Date: Mon, 30 Nov 2026 08:00:00 +0000\r\n\
MIME-Version: 1.0\r\n\
Content-Type: multipart/mixed; boundary=\"MIX\"\r\n\
\r\n\
--MIX\r\n\
Content-Type: multipart/related; boundary=\"REL\"\r\n\
\r\n\
--REL\r\n\
Content-Type: multipart/alternative; boundary=\"ALT\"\r\n\
\r\n\
--ALT\r\n\
Content-Type: text/plain; charset=utf-8\r\n\
\r\n\
Plain body here.\r\n\
--ALT\r\n\
Content-Type: text/html; charset=utf-8\r\n\
\r\n\
<p>HTML body <img src=\"cid:logo-1@example.test\"> here.</p>\r\n\
--ALT--\r\n\
--REL\r\n\
Content-Type: image/png; name=\"logo.png\"\r\n\
Content-Transfer-Encoding: base64\r\n\
Content-ID: <logo-1@example.test>\r\n\
Content-Disposition: inline; filename=\"logo.png\"\r\n\
\r\n\
iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6\r\n\
kgAAAABJRU5ErkJggg==\r\n\
--REL--\r\n\
--MIX\r\n\
Content-Type: application/pdf\r\n\
Content-Transfer-Encoding: base64\r\n\
Content-Disposition: attachment;\r\n filename*=UTF-8''Bericht%20%C3%9Cbersicht.pdf\r\n\
\r\n\
JVBERi0xLjQKJcOkw7zDtsOfCg==\r\n\
--MIX\r\n\
Content-Type: text/csv; charset=utf-8; name=\"data.csv\"\r\n\
Content-Disposition: attachment; filename=\"data.csv\"\r\n\
\r\n\
a,b\r\n1,2\r\n\
--MIX\r\n\
Content-Type: image/jpeg\r\n\
Content-Transfer-Encoding: base64\r\n\
Content-ID: <unused-9@example.test>\r\n\
\r\n\
/9j/4AAQSkZJRg==\r\n\
--MIX--\r\n";

    #[test]
    fn attachments_and_inline_images() {
        let d = detail_from_raw(WITH_FILES).unwrap();
        assert_eq!(d.text, "Plain body here.");
        assert!(d.html.as_deref().unwrap().contains("cid:logo-1@example.test"));
        assert!(d.summary.has_attachments);

        let names: Vec<&str> = d.attachments.iter().map(|a| a.name.as_str()).collect();
        assert_eq!(d.attachments.len(), 4, "{names:?}");

        let logo = &d.attachments[0];
        assert_eq!(logo.name, "logo.png");
        assert_eq!(logo.mime, "image/png");
        assert!(logo.inline);
        assert_eq!(logo.content_id.as_deref(), Some("logo-1@example.test"));
        assert_eq!(logo.size, 70);

        let pdf = &d.attachments[1];
        assert_eq!(pdf.name, "Bericht Übersicht.pdf");
        assert_eq!(pdf.mime, "application/pdf");
        assert!(!pdf.inline);
        assert_eq!(pdf.content_id, None);

        let csv = &d.attachments[2];
        assert_eq!(csv.name, "data.csv");
        assert_eq!(csv.mime, "text/csv");
        assert!(!csv.inline);

        // Has a Content-ID, but the HTML never shows it: a normal attachment.
        let photo = &d.attachments[3];
        assert_eq!(photo.mime, "image/jpeg");
        assert!(!photo.inline);
        assert!(photo.name.starts_with("attachment-") && photo.name.ends_with(".jpg"));

        // Bytes come back decoded.
        let png = attachment_bytes(WITH_FILES, &logo.id).unwrap();
        assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n");
        assert_eq!(png.len(), 70);
        let pdf_bytes = attachment_bytes(WITH_FILES, &pdf.id).unwrap();
        assert!(pdf_bytes.starts_with(b"%PDF-1.4\n"));
        assert_eq!(
            attachment_bytes(WITH_FILES, &csv.id).unwrap(),
            b"a,b\r\n1,2".to_vec()
        );

        // Ids that are not attachments give nothing.
        assert_eq!(attachment_bytes(WITH_FILES, "0"), None);
        assert_eq!(attachment_bytes(WITH_FILES, "999"), None);
        assert_eq!(attachment_bytes(WITH_FILES, "abc"), None);
    }

    #[test]
    fn only_inline_images_means_no_attachments() {
        let raw = b"From: a@example.test\r\n\
Subject: Pic\r\n\
MIME-Version: 1.0\r\n\
Content-Type: multipart/related; boundary=\"R\"\r\n\
\r\n\
--R\r\n\
Content-Type: text/html\r\n\
\r\n\
<img src=\"cid:pic@example.test\">\r\n\
--R\r\n\
Content-Type: image/gif\r\n\
Content-ID: <pic@example.test>\r\n\
Content-Transfer-Encoding: base64\r\n\
\r\n\
R0lGODlhAQABAAAAACw=\r\n\
--R--\r\n";
        let d = detail_from_raw(raw).unwrap();
        assert_eq!(d.attachments.len(), 1);
        assert!(d.attachments[0].inline);
        assert!(!d.summary.has_attachments);
    }

    #[test]
    fn forwarded_mail_is_an_eml_attachment() {
        let raw = b"From: a@example.test\r\n\
Subject: Fwd: look\r\n\
MIME-Version: 1.0\r\n\
Content-Type: multipart/mixed; boundary=\"M\"\r\n\
\r\n\
--M\r\n\
Content-Type: text/plain\r\n\
\r\n\
See below.\r\n\
--M\r\n\
Content-Type: message/rfc822\r\n\
\r\n\
From: old@example.test\r\n\
Subject: The old one\r\n\
\r\n\
Old text.\r\n\
--M--\r\n";
        let d = detail_from_raw(raw).unwrap();
        assert_eq!(d.text, "See below.");
        assert_eq!(d.attachments.len(), 1);
        assert_eq!(d.attachments[0].name, "The old one.eml");
        assert_eq!(d.attachments[0].mime, "message/rfc822");
        let inner = attachment_bytes(raw, &d.attachments[0].id).unwrap();
        assert!(String::from_utf8_lossy(&inner).contains("Old text."));
    }

    #[test]
    fn other_charsets_decode() {
        // Shift_JIS body and GB2312 subject.
        let mut raw = b"From: a@example.test\r\n\
Subject: =?GB2312?B?xOO6w6Os?=\r\n\
MIME-Version: 1.0\r\n\
Content-Type: text/plain; charset=Shift_JIS\r\n\
\r\n"
            .to_vec();
        raw.extend_from_slice(&[0x82, 0xb1, 0x82, 0xf1, 0x82, 0xc9, 0x82, 0xbf, 0x82, 0xcd]);
        let d = detail_from_raw(&raw).unwrap();
        assert_eq!(d.summary.subject, "你好，");
        assert_eq!(d.text, "こんにちは");
    }

    #[test]
    fn preview_is_one_short_line() {
        assert_eq!(make_preview("  Hi\r\n\r\n there \t you  "), "Hi there you");
        let long = "word ".repeat(100);
        let p = make_preview(&long);
        assert_eq!(p.chars().count(), PREVIEW_CHARS + 1);
        assert!(p.ends_with('…'));
        assert_eq!(make_preview(""), "");
        // Cuts on characters, not bytes.
        let cjk = "日本語".repeat(100);
        assert_eq!(make_preview(&cjk).chars().count(), PREVIEW_CHARS + 1);
    }

    #[test]
    fn preview_from_a_partly_fetched_part() {
        // Quoted-printable, Latin-1.
        assert_eq!(
            preview_from_part(false, Some("iso-8859-1"), "quoted-printable", b"Caf=E9 =\r\nau lait", false),
            "Café au lait"
        );
        // Base64 cut in the middle of a line: the broken tail is dropped.
        let full = "SGVsbG8gdGhlcmUsIHRoaXMgaXMgYSBsb25nZXIgdGV4dCB0aGF0IGdvZXMgb24gYW5kIG9u\r\nIGFuZCBvbiB1bnRpbCBpdCBpcyBjdXQu";
        let cut = &full.as_bytes()[..full.len() - 7];
        let p = preview_from_part(false, Some("utf-8"), "base64", cut, true);
        assert!(p.starts_with("Hello there, this is a longer text"), "{p:?}");
        // HTML piece.
        assert_eq!(
            preview_from_part(true, None, "7bit", b"<div>Hi <b>Ben</b>,</div><div>see you", true),
            "Hi Ben, see you"
        );
        // Odd charset or encoding names cannot break out of the header.
        let p = preview_from_part(false, Some("utf-8\"\r\nX-Evil: 1"), "8bit\r\nX: y", b"plain", false);
        assert_eq!(p, "plain");
    }

    #[test]
    fn fallback_summary_from_headers_and_start_of_body() {
        // One text part: the start of the body is enough for a real preview.
        let headers = b"From: Aina <aina@example.test>\r\n\
Subject: =?UTF-8?Q?Caf=C3=A9?=\r\n\
Message-ID: <fb-1@example.test>\r\n\
Content-Type: text/plain; charset=utf-8\r\n\
Content-Transfer-Encoding: quoted-printable\r\n\
\r\n";
        let s = summary_from_headers_and_text(headers, b"Hallo Ben, das ist der Anfang =C3=BCber alles");
        assert_eq!(s.subject, "Caf\u{e9}");
        assert_eq!(s.message_id, "fb-1@example.test");
        assert_eq!(s.preview, "Hallo Ben, das ist der Anfang \u{fc}ber alles");
        assert!(!s.has_attachments);

        // HTML only.
        let headers = b"Subject: News\r\nContent-Type: text/html; charset=utf-8\r\n\r\n";
        let s = summary_from_headers_and_text(headers, b"<html><body><p>Big <b>news</b> to");
        assert_eq!(s.preview, "Big news to");

        // Multipart: no preview, attachments guessed from "mixed".
        let headers = b"Subject: Files\r\nContent-Type: multipart/mixed; boundary=\"B\"\r\n\r\n";
        let s = summary_from_headers_and_text(
            headers,
            b"--B\r\nContent-Type: text/plain\r\nContent-Transfer-Encoding: base64\r\n\r\nSGFsbG8",
        );
        assert_eq!(s.subject, "Files");
        assert_eq!(s.preview, "");
        assert!(s.has_attachments);
        let headers = b"Subject: Alt\r\nContent-Type: multipart/alternative; boundary=\"B\"\r\n\r\n";
        assert!(!summary_from_headers_and_text(headers, b"--B\r\n").has_attachments);
    }

    #[test]
    fn html_to_text_keeps_structure_simple() {
        let text = html_to_text(
            "<html><body><p>One   two</p><p>Three<br>Four</p><table><tr><td>A</td><td>B</td></tr></table></body></html>",
        );
        let lines: Vec<&str> = text.lines().filter(|l| !l.trim().is_empty()).collect();
        assert_eq!(lines[0], "One two");
        assert!(text.contains("Three\nFour"), "{text:?}");
        assert!(text.contains('A') && text.contains('B'));
        assert!(!text.contains("\n\n\n"));
    }
}
