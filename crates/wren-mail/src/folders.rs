//! Folder names and roles: which mailbox is Sent, Trash and so on.

use crate::types::FolderRole;

/// A special-use mark from the server's LIST answer (RFC 6154).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SpecialUse {
    All,
    Archive,
    Drafts,
    Junk,
    Sent,
    Trash,
}

/// One LIST line, turned into owned data.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RawFolder {
    /// The mailbox name exactly as the server gave it.
    pub id: String,
    pub delimiter: Option<String>,
    pub marks: Vec<SpecialUse>,
    /// `\Noselect`: a name that only holds other folders.
    pub no_select: bool,
}

/// Decodes IMAP "modified UTF-7" (RFC 3501 §5.1.3), the encoding servers use
/// for folder names that are not plain ASCII. Bad input is kept as it is.
pub(crate) fn decode_utf7(input: &str) -> String {
    if !input.contains('&') {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let after = &rest[amp + 1..];
        let Some(end) = after.find('-') else {
            // No closing '-': not valid, keep the text.
            out.push_str(&rest[amp..]);
            return out;
        };
        let chunk = &after[..end];
        if chunk.is_empty() {
            out.push('&');
        } else {
            match decode_utf7_chunk(chunk) {
                Some(text) => out.push_str(&text),
                None => out.push_str(&rest[amp..amp + 1 + end + 1]),
            }
        }
        rest = &after[end + 1..];
    }
    out.push_str(rest);
    out
}

fn decode_utf7_chunk(chunk: &str) -> Option<String> {
    let mut bits: u32 = 0;
    let mut nbits: u32 = 0;
    let mut bytes: Vec<u8> = Vec::with_capacity(chunk.len());
    for c in chunk.bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            b',' => 63,
            _ => return None,
        } as u32;
        bits = (bits << 6) | v;
        nbits += 6;
        if nbits >= 8 {
            nbits -= 8;
            bytes.push(((bits >> nbits) & 0xff) as u8);
        }
    }
    if !bytes.len().is_multiple_of(2) {
        return None;
    }
    let units: Vec<u16> = bytes
        .chunks_exact(2)
        .map(|p| u16::from_be_bytes([p[0], p[1]]))
        .collect();
    String::from_utf16(&units).ok()
}

/// The folder name split at the server's separator, decoded for display.
pub(crate) fn display_path(id: &str, delimiter: Option<&str>) -> Vec<String> {
    let parts: Vec<&str> = match delimiter {
        Some(d) if !d.is_empty() => id.split(d).collect(),
        _ => vec![id],
    };
    parts
        .into_iter()
        .filter(|p| !p.is_empty())
        .enumerate()
        .map(|(i, p)| {
            if i == 0 && p.eq_ignore_ascii_case("INBOX") {
                "Inbox".to_string()
            } else {
                decode_utf7(p)
            }
        })
        .collect()
}

const SENT_NAMES: &[&str] = &[
    "sent",
    "sent items",
    "sent mail",
    "sent messages",
    "sent-mail",
    "sentmail",
    "gesendet",
    "gesendete elemente",
    "gesendete objekte",
    "envoyés",
    "éléments envoyés",
    "enviados",
    "elementos enviados",
    "inviata",
    "posta inviata",
    "verzonden",
    "verzonden items",
    "отправленные",
    "已发送",
    "送信済み",
    "送信済みメール",
];
const DRAFT_NAMES: &[&str] = &[
    "drafts",
    "draft",
    "entwürfe",
    "brouillons",
    "borradores",
    "bozze",
    "concepten",
    "черновики",
    "草稿",
    "下書き",
];
const ARCHIVE_NAMES: &[&str] = &[
    "archive", "archives", "archiv", "all mail", "archivo", "archivio", "archief", "архив",
];
const JUNK_NAMES: &[&str] = &[
    "junk",
    "spam",
    "junk e-mail",
    "junk email",
    "junk mail",
    "bulk mail",
    "bulk",
    "courrier indésirable",
    "indésirables",
    "correo no deseado",
    "posta indesiderata",
    "ongewenste e-mail",
    "спам",
    "垃圾邮件",
    "迷惑メール",
];
const TRASH_NAMES: &[&str] = &[
    "trash",
    "deleted items",
    "deleted messages",
    "deleted",
    "bin",
    "papierkorb",
    "gelöschte elemente",
    "gelöschte objekte",
    "corbeille",
    "éléments supprimés",
    "papelera",
    "elementos eliminados",
    "cestino",
    "posta eliminata",
    "prullenbak",
    "verwijderde items",
    "корзина",
    "удаленные",
    "已删除邮件",
    "已删除",
    "ゴミ箱",
];

/// Guesses a role from the folder name alone. Only looks at folders at the
/// top, right under the inbox, or under Gmail's `[Gmail]` holder, so that
/// `Projects/2019/Sent` is not taken for the Sent folder.
pub(crate) fn role_from_name(id: &str, delimiter: Option<&str>) -> FolderRole {
    if id.eq_ignore_ascii_case("INBOX") {
        return FolderRole::Inbox;
    }
    let path = display_path(id, delimiter);
    let Some(leaf) = path.last() else {
        return FolderRole::Other;
    };
    let parent_ok = match path.len() {
        1 => true,
        2 => {
            let parent = path[0].to_lowercase();
            parent == "inbox" || parent == "[gmail]" || parent == "[google mail]"
        }
        _ => false,
    };
    if !parent_ok {
        return FolderRole::Other;
    }
    let leaf = leaf.trim().to_lowercase();
    let leaf = leaf.as_str();
    if SENT_NAMES.contains(&leaf) {
        FolderRole::Sent
    } else if DRAFT_NAMES.contains(&leaf) {
        FolderRole::Drafts
    } else if TRASH_NAMES.contains(&leaf) {
        FolderRole::Trash
    } else if JUNK_NAMES.contains(&leaf) {
        FolderRole::Junk
    } else if ARCHIVE_NAMES.contains(&leaf) {
        FolderRole::Archive
    } else {
        FolderRole::Other
    }
}

fn role_from_marks(marks: &[SpecialUse]) -> Option<FolderRole> {
    // A folder can carry more than one mark; take the most specific.
    for (mark, role) in [
        (SpecialUse::Sent, FolderRole::Sent),
        (SpecialUse::Drafts, FolderRole::Drafts),
        (SpecialUse::Trash, FolderRole::Trash),
        (SpecialUse::Junk, FolderRole::Junk),
        (SpecialUse::Archive, FolderRole::Archive),
    ] {
        if marks.contains(&mark) {
            return Some(role);
        }
    }
    None
}

/// Gives every folder a role. Server marks (SPECIAL-USE) win; names are only
/// used for roles no folder was marked with. Each role except `Other` goes to
/// at most one folder.
pub(crate) fn assign_roles(folders: &[RawFolder]) -> Vec<FolderRole> {
    let mut roles = vec![FolderRole::Other; folders.len()];
    let mut taken: Vec<FolderRole> = Vec::new();

    fn give(roles: &mut [FolderRole], taken: &mut Vec<FolderRole>, i: usize, role: FolderRole) {
        if role != FolderRole::Other && roles[i] == FolderRole::Other && !taken.contains(&role) {
            roles[i] = role;
            taken.push(role);
        }
    }

    for (i, f) in folders.iter().enumerate() {
        if f.id.eq_ignore_ascii_case("INBOX") {
            give(&mut roles, &mut taken, i, FolderRole::Inbox);
        }
    }
    for (i, f) in folders.iter().enumerate() {
        if let Some(role) = role_from_marks(&f.marks) {
            give(&mut roles, &mut taken, i, role);
        }
    }
    // Gmail has no \Archive folder: "All Mail" (\All) is where archived mail lives.
    for (i, f) in folders.iter().enumerate() {
        if f.marks.contains(&SpecialUse::All) {
            give(&mut roles, &mut taken, i, FolderRole::Archive);
        }
    }
    for (i, f) in folders.iter().enumerate() {
        if f.no_select {
            continue;
        }
        let role = role_from_name(&f.id, f.delimiter.as_deref());
        give(&mut roles, &mut taken, i, role);
    }
    roles
}

/// Where a role sorts in a folder list: Inbox first, then the usual ones.
pub(crate) fn role_rank(role: FolderRole) -> u8 {
    match role {
        FolderRole::Inbox => 0,
        FolderRole::Drafts => 1,
        FolderRole::Sent => 2,
        FolderRole::Archive => 3,
        FolderRole::Junk => 4,
        FolderRole::Trash => 5,
        FolderRole::Other => 6,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn raw(id: &str, delim: &str, marks: &[SpecialUse]) -> RawFolder {
        RawFolder {
            id: id.to_string(),
            delimiter: Some(delim.to_string()),
            marks: marks.to_vec(),
            no_select: false,
        }
    }

    #[test]
    fn utf7_names_decode() {
        assert_eq!(decode_utf7("INBOX"), "INBOX");
        assert_eq!(decode_utf7("Entw&APw-rfe"), "Entwürfe");
        assert_eq!(decode_utf7("&BB4EQgQ,BEAEMAQyBDsENQQ9BD0ESwQ1-"), "Отправленные");
        assert_eq!(decode_utf7("&XfJT0ZAB-"), "已发送");
        assert_eq!(decode_utf7("Tom &- Jerry"), "Tom & Jerry");
        assert_eq!(decode_utf7("~peter/mail/&U,BTFw-/&ZeVnLIqe-"), "~peter/mail/台北/日本語");
        // Emoji needs a surrogate pair.
        assert_eq!(decode_utf7("&2D3eAA-"), "😀");
        // Broken input stays as it is instead of being lost.
        assert_eq!(decode_utf7("R&D"), "R&D");
        assert_eq!(decode_utf7("a&!!-b"), "a&!!-b");
    }

    #[test]
    fn display_path_splits_and_decodes() {
        assert_eq!(display_path("INBOX", Some("/")), vec!["Inbox"]);
        assert_eq!(
            display_path("[Gmail]/Sent Mail", Some("/")),
            vec!["[Gmail]", "Sent Mail"]
        );
        assert_eq!(
            display_path("INBOX.Entw&APw-rfe", Some(".")),
            vec!["Inbox", "Entwürfe"]
        );
        assert_eq!(display_path("a.b", None), vec!["a.b"]);
    }

    #[test]
    fn roles_from_common_names() {
        let cases = [
            ("INBOX", "/", FolderRole::Inbox),
            ("inbox", "/", FolderRole::Inbox),
            ("Sent", "/", FolderRole::Sent),
            ("Sent Items", "/", FolderRole::Sent),
            ("Sent Messages", "/", FolderRole::Sent),
            ("[Gmail]/Sent Mail", "/", FolderRole::Sent),
            ("INBOX.Sent", ".", FolderRole::Sent),
            ("Drafts", "/", FolderRole::Drafts),
            ("[Gmail]/Drafts", "/", FolderRole::Drafts),
            ("INBOX.Drafts", ".", FolderRole::Drafts),
            ("Entw&APw-rfe", "/", FolderRole::Drafts),
            ("Archive", "/", FolderRole::Archive),
            ("[Gmail]/All Mail", "/", FolderRole::Archive),
            ("[Google Mail]/All Mail", "/", FolderRole::Archive),
            ("Junk", "/", FolderRole::Junk),
            ("Spam", "/", FolderRole::Junk),
            ("[Gmail]/Spam", "/", FolderRole::Junk),
            ("Junk E-mail", "/", FolderRole::Junk),
            ("Trash", "/", FolderRole::Trash),
            ("Deleted Items", "/", FolderRole::Trash),
            ("Deleted Messages", "/", FolderRole::Trash),
            ("[Gmail]/Trash", "/", FolderRole::Trash),
            ("[Gmail]/Bin", "/", FolderRole::Trash),
            ("Papierkorb", "/", FolderRole::Trash),
            ("Projects", "/", FolderRole::Other),
            ("Projects/2019/Sent", "/", FolderRole::Other),
            ("Work/Trash", "/", FolderRole::Other),
            ("Sentinel", "/", FolderRole::Other),
            ("[Gmail]", "/", FolderRole::Other),
        ];
        for (id, delim, want) in cases {
            assert_eq!(role_from_name(id, Some(delim)), want, "{id}");
        }
    }

    #[test]
    fn server_marks_win_over_names() {
        let folders = vec![
            raw("INBOX", "/", &[]),
            raw("Sent", "/", &[]), // an old folder that only looks like Sent
            raw("Outbox-Done", "/", &[SpecialUse::Sent]),
            raw("Bin", "/", &[SpecialUse::Trash]),
            raw("Trash", "/", &[]),
            raw("Spam", "/", &[]),
            raw("Notes", "/", &[]),
        ];
        let roles = assign_roles(&folders);
        assert_eq!(
            roles,
            vec![
                FolderRole::Inbox,
                FolderRole::Other,
                FolderRole::Sent,
                FolderRole::Trash,
                FolderRole::Other,
                FolderRole::Junk, // no mark for Junk, so the name decides
                FolderRole::Other,
            ]
        );
    }

    #[test]
    fn gmail_layout_gets_roles_from_marks() {
        let mut holder = raw("[Gmail]", "/", &[]);
        holder.no_select = true;
        let folders = vec![
            raw("INBOX", "/", &[]),
            holder,
            raw("[Gmail]/All Mail", "/", &[SpecialUse::All]),
            raw("[Gmail]/Drafts", "/", &[SpecialUse::Drafts]),
            raw("[Gmail]/Sent Mail", "/", &[SpecialUse::Sent]),
            raw("[Gmail]/Spam", "/", &[SpecialUse::Junk]),
            raw("[Gmail]/Trash", "/", &[SpecialUse::Trash]),
            raw("Receipts", "/", &[]),
        ];
        assert_eq!(
            assign_roles(&folders),
            vec![
                FolderRole::Inbox,
                FolderRole::Other,
                FolderRole::Archive,
                FolderRole::Drafts,
                FolderRole::Sent,
                FolderRole::Junk,
                FolderRole::Trash,
                FolderRole::Other,
            ]
        );
    }

    #[test]
    fn real_archive_mark_beats_all_mail() {
        let folders = vec![
            raw("Everything", "/", &[SpecialUse::All]),
            raw("Keep", "/", &[SpecialUse::Archive]),
        ];
        assert_eq!(
            assign_roles(&folders),
            vec![FolderRole::Other, FolderRole::Archive]
        );
    }

    #[test]
    fn each_role_is_given_once() {
        let folders = vec![
            raw("Trash", "/", &[]),
            raw("Deleted Items", "/", &[]),
            raw("INBOX.Trash", ".", &[]),
        ];
        let roles = assign_roles(&folders);
        assert_eq!(
            roles.iter().filter(|r| **r == FolderRole::Trash).count(),
            1
        );
        assert_eq!(roles[0], FolderRole::Trash);
    }
}
