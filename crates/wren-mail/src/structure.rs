//! Reading a mail's shape from IMAP BODYSTRUCTURE, so a list can show
//! "has attachments" and a preview without downloading whole mails.

use async_imap::imap_proto::{
    BodyContentCommon, BodyContentSinglePart, BodyStructure, ContentEncoding,
};

use crate::parse::is_signature_mime;

/// The text part a preview is read from.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub(crate) struct TextPart {
    /// IMAP section number, e.g. `[1, 2]` for `BODY[1.2]`.
    pub path: Vec<u32>,
    pub html: bool,
    pub charset: Option<String>,
    /// The `Content-Transfer-Encoding` value, e.g. `base64`.
    pub encoding: String,
    /// Encoded size of the part in bytes.
    pub octets: u32,
}

impl TextPart {
    /// `1.2` for use in `BODY.PEEK[1.2]`.
    pub fn section(&self) -> String {
        self.path
            .iter()
            .map(u32::to_string)
            .collect::<Vec<_>>()
            .join(".")
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Shape {
    pub has_attachments: bool,
    /// The plain text body if there is one, else the HTML body.
    pub text: Option<TextPart>,
}

#[derive(Default)]
struct Walk {
    has_attachments: bool,
    plain: Option<TextPart>,
    html: Option<TextPart>,
}

fn param<'a>(common: &'a BodyContentCommon<'_>, name: &str) -> Option<&'a str> {
    common
        .ty
        .params
        .as_ref()?
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case(name))
        .map(|(_, v)| v.as_ref())
}

fn disposition(common: &BodyContentCommon<'_>) -> Option<String> {
    common
        .disposition
        .as_ref()
        .map(|d| d.ty.to_ascii_lowercase())
}

fn has_file_name(common: &BodyContentCommon<'_>) -> bool {
    let in_disposition = common
        .disposition
        .as_ref()
        .and_then(|d| d.params.as_ref())
        .is_some_and(|ps| ps.iter().any(|(k, _)| k.to_ascii_lowercase().starts_with("filename")));
    in_disposition || param(common, "name").is_some()
}

fn encoding_name(enc: &ContentEncoding<'_>) -> String {
    match enc {
        ContentEncoding::SevenBit => "7bit".to_string(),
        ContentEncoding::EightBit => "8bit".to_string(),
        ContentEncoding::Binary => "binary".to_string(),
        ContentEncoding::Base64 => "base64".to_string(),
        ContentEncoding::QuotedPrintable => "quoted-printable".to_string(),
        ContentEncoding::Other(s) => s.to_ascii_lowercase(),
    }
}

fn text_part(
    path: &[u32],
    html: bool,
    common: &BodyContentCommon<'_>,
    other: &BodyContentSinglePart<'_>,
) -> TextPart {
    TextPart {
        // A mail that is one single part has that part as number 1.
        path: if path.is_empty() { vec![1] } else { path.to_vec() },
        html,
        charset: param(common, "charset").map(str::to_string),
        encoding: encoding_name(&other.transfer_encoding),
        octets: other.octets,
    }
}

fn walk(node: &BodyStructure<'_>, path: &mut Vec<u32>, out: &mut Walk) {
    match node {
        BodyStructure::Multipart { bodies, .. } => {
            for (i, child) in bodies.iter().enumerate() {
                path.push(i as u32 + 1);
                walk(child, path, out);
                path.pop();
            }
        }
        BodyStructure::Text { common, other, .. } => {
            let subtype = common.ty.subtype.to_ascii_lowercase();
            if disposition(common).as_deref() == Some("attachment") {
                out.has_attachments = true;
            } else if subtype == "plain" && out.plain.is_none() {
                out.plain = Some(text_part(path, false, common, other));
            } else if subtype == "html" && out.html.is_none() {
                out.html = Some(text_part(path, true, common, other));
            } else if has_file_name(common) {
                // A named text file (csv, vcf, ics) that is not the body.
                out.has_attachments = true;
            }
        }
        BodyStructure::Basic { common, other, .. } => {
            let mime = format!("{}/{}", common.ty.ty, common.ty.subtype).to_ascii_lowercase();
            if is_signature_mime(&mime) {
                return;
            }
            let disp = disposition(common);
            let shown_in_body = other.id.is_some()
                && match disp.as_deref() {
                    Some("attachment") => false,
                    Some("inline") => true,
                    _ => mime.starts_with("image/"),
                };
            if !shown_in_body {
                out.has_attachments = true;
            }
        }
        // A forwarded mail attached as a file.
        BodyStructure::Message { .. } => out.has_attachments = true,
    }
}

/// Works out what a list row needs to know from a BODYSTRUCTURE.
pub(crate) fn shape_of(root: &BodyStructure<'_>) -> Shape {
    let mut out = Walk::default();
    let mut path = Vec::new();
    walk(root, &mut path, &mut out);
    Shape {
        has_attachments: out.has_attachments,
        text: out.plain.or(out.html),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_imap::imap_proto::{AttributeValue, Response};

    /// Parses a real FETCH line and hands its BODYSTRUCTURE to `f`.
    fn with_structure<T>(body_structure: &str, f: impl FnOnce(&BodyStructure<'_>) -> T) -> T {
        let line = format!("* 1 FETCH (BODYSTRUCTURE {body_structure})\r\n");
        let (_, resp) = Response::parse(line.as_bytes()).expect("test BODYSTRUCTURE must parse");
        let Response::Fetch(_, attrs) = resp else {
            panic!("not a FETCH")
        };
        for a in &attrs {
            if let AttributeValue::BodyStructure(bs) = a {
                return f(bs);
            }
        }
        panic!("no BODYSTRUCTURE")
    }

    #[test]
    fn single_text_part() {
        let shape = with_structure(
            r#"("TEXT" "PLAIN" ("CHARSET" "ISO-8859-1") NIL NIL "QUOTED-PRINTABLE" 120 4 NIL NIL NIL NIL)"#,
            shape_of,
        );
        assert!(!shape.has_attachments);
        let t = shape.text.unwrap();
        assert_eq!(t.section(), "1");
        assert!(!t.html);
        assert_eq!(t.charset.as_deref(), Some("ISO-8859-1"));
        assert_eq!(t.encoding, "quoted-printable");
        assert_eq!(t.octets, 120);
    }

    #[test]
    fn alternative_prefers_plain_text() {
        let shape = with_structure(
            r#"(("TEXT" "HTML" ("CHARSET" "utf-8") NIL NIL "BASE64" 900 12 NIL NIL NIL NIL)("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 80 3 NIL NIL NIL NIL) "ALTERNATIVE" ("BOUNDARY" "b1") NIL NIL NIL)"#,
            shape_of,
        );
        assert!(!shape.has_attachments);
        let t = shape.text.unwrap();
        assert_eq!(t.section(), "2");
        assert!(!t.html);
        assert_eq!(t.encoding, "7bit");
    }

    #[test]
    fn html_only_uses_the_html_part() {
        let shape = with_structure(
            r#"("TEXT" "HTML" ("CHARSET" "utf-8") NIL NIL "BASE64" 900 12 NIL NIL NIL NIL)"#,
            shape_of,
        );
        let t = shape.text.unwrap();
        assert!(t.html);
        assert_eq!(t.section(), "1");
        assert_eq!(t.encoding, "base64");
    }

    #[test]
    fn mixed_with_attachment_and_nested_alternative() {
        let shape = with_structure(
            r#"((("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 20 1 NIL NIL NIL NIL)("TEXT" "HTML" ("CHARSET" "utf-8") NIL NIL "7BIT" 60 1 NIL NIL NIL NIL) "ALTERNATIVE" ("BOUNDARY" "alt") NIL NIL NIL)("APPLICATION" "PDF" ("NAME" "a.pdf") NIL NIL "BASE64" 5000 NIL ("ATTACHMENT" ("FILENAME" "a.pdf")) NIL NIL) "MIXED" ("BOUNDARY" "mix") NIL NIL NIL)"#,
            shape_of,
        );
        assert!(shape.has_attachments);
        assert_eq!(shape.text.unwrap().section(), "1.1");
    }

    #[test]
    fn inline_image_is_not_an_attachment() {
        let shape = with_structure(
            r#"(("TEXT" "HTML" ("CHARSET" "utf-8") NIL NIL "7BIT" 60 1 NIL NIL NIL NIL)("IMAGE" "PNG" ("NAME" "logo.png") "<logo@example.test>" NIL "BASE64" 300 NIL ("INLINE" ("FILENAME" "logo.png")) NIL NIL) "RELATED" ("BOUNDARY" "rel") NIL NIL NIL)"#,
            shape_of,
        );
        assert!(!shape.has_attachments);
        assert!(shape.text.unwrap().html);
    }

    #[test]
    fn image_with_content_id_but_attachment_disposition_counts() {
        let shape = with_structure(
            r#"(("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 20 1 NIL NIL NIL NIL)("IMAGE" "JPEG" ("NAME" "p.jpg") "<p@example.test>" NIL "BASE64" 300 NIL ("ATTACHMENT" ("FILENAME" "p.jpg")) NIL NIL) "MIXED" ("BOUNDARY" "m") NIL NIL NIL)"#,
            shape_of,
        );
        assert!(shape.has_attachments);
    }

    #[test]
    fn text_attachment_is_not_taken_for_the_body() {
        let shape = with_structure(
            r#"(("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 20 1 NIL NIL NIL NIL)("TEXT" "PLAIN" ("NAME" "notes.txt") NIL NIL "BASE64" 300 4 NIL ("ATTACHMENT" ("FILENAME" "notes.txt")) NIL NIL) "MIXED" ("BOUNDARY" "m") NIL NIL NIL)"#,
            shape_of,
        );
        assert!(shape.has_attachments);
        assert_eq!(shape.text.unwrap().section(), "1");
    }

    #[test]
    fn signed_mail_does_not_show_a_paperclip() {
        let shape = with_structure(
            r#"(("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 20 1 NIL NIL NIL NIL)("APPLICATION" "PKCS7-SIGNATURE" ("NAME" "smime.p7s") NIL NIL "BASE64" 3000 NIL ("ATTACHMENT" ("FILENAME" "smime.p7s")) NIL NIL) "SIGNED" ("BOUNDARY" "s" "PROTOCOL" "application/pkcs7-signature" "MICALG" "sha-256") NIL NIL NIL)"#,
            shape_of,
        );
        assert!(!shape.has_attachments);
    }
}
