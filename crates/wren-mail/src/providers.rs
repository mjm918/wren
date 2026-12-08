//! Built-in server settings for common mail providers. Works offline.
//!
//! Hosts and ports were checked against the Thunderbird ISP database
//! (autoconfig.thunderbird.net) in December 2026, except Fastmail, mailbox.org
//! and Proton Bridge, which come from the providers' own help pages.

use crate::types::{Security, ServerSettings};

fn server(host: &str, port: u16, security: Security) -> ServerSettings {
    ServerSettings {
        host: host.to_string(),
        port,
        security,
    }
}

fn tls_pair(imap: &str, smtp: &str) -> (ServerSettings, ServerSettings) {
    (
        server(imap, 993, Security::Tls),
        server(smtp, 465, Security::Tls),
    )
}

fn starttls_smtp_pair(imap: &str, smtp: &str) -> (ServerSettings, ServerSettings) {
    (
        server(imap, 993, Security::Tls),
        server(smtp, 587, Security::StartTls),
    )
}

/// The part after the last `@`, lower-cased. `None` if it is not an address.
pub(crate) fn domain_of(email: &str) -> Option<String> {
    let email = email.trim();
    let (local, domain) = email.rsplit_once('@')?;
    let domain = domain.trim_end_matches('.').to_ascii_lowercase();
    if local.is_empty()
        || domain.is_empty()
        || !domain.contains('.')
        || domain.starts_with('.')
        || domain.contains("..")
        || !domain
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-')
    {
        return None;
    }
    Some(domain)
}

/// Looks the address up in a built-in table of common providers and returns
/// `(incoming IMAP, outgoing SMTP)`. No network is used.
///
/// Returns `None` for domains it does not know (company or school domains,
/// small providers): try [`crate::discover_settings`] next, then ask the user.
///
/// Things the table cannot tell you:
/// - The sign-in name. It is the full address almost everywhere; iCloud,
///   web.de and free.fr also take (or want) only the part before the `@`.
/// - Gmail, Yahoo, AOL, iCloud and others refuse the normal password and want
///   an app password or OAuth. Outlook/Hotmail/Live only take OAuth.
/// - Proton needs the Proton Mail Bridge app running on this computer; the
///   settings point at `127.0.0.1` with the Bridge's default ports.
pub fn guess_settings(email: &str) -> Option<(ServerSettings, ServerSettings)> {
    let domain = domain_of(email)?;
    let d = domain.as_str();
    let (first, rest) = d.split_once('.').unwrap_or((d, ""));

    let found = match d {
        "gmail.com" | "googlemail.com" => tls_pair("imap.gmail.com", "smtp.gmail.com"),

        "msn.com" | "windowslive.com" | "livemail.tw" => {
            starttls_smtp_pair("outlook.office365.com", "smtp-mail.outlook.com")
        }
        "office365.com" => {
            starttls_smtp_pair("outlook.office365.com", "smtp.office365.com")
        }

        "icloud.com" | "me.com" | "mac.com" => {
            starttls_smtp_pair("imap.mail.me.com", "smtp.mail.me.com")
        }

        "ymail.com" | "myyahoo.com" | "rocketmail.com" => {
            tls_pair("imap.mail.yahoo.com", "smtp.mail.yahoo.com")
        }

        "aim.com" | "netscape.net" | "compuserve.com" => tls_pair("imap.aol.com", "smtp.aol.com"),

        "fastmail.com" | "fastmail.fm" | "fastmail.net" | "fastmail.org" | "fastmail.co.uk"
        | "fastmail.com.au" | "fastmail.de" | "fastmail.us" | "sent.com" | "messagingengine.com" => {
            tls_pair("imap.fastmail.com", "smtp.fastmail.com")
        }

        "proton.me" | "protonmail.com" | "protonmail.ch" | "pm.me" => (
            server("127.0.0.1", 1143, Security::StartTls),
            server("127.0.0.1", 1025, Security::StartTls),
        ),

        "zoho.com" | "zohomail.com" => tls_pair("imap.zoho.com", "smtp.zoho.com"),
        "zoho.eu" | "zohomail.eu" => tls_pair("imap.zoho.eu", "smtp.zoho.eu"),
        "zoho.in" | "zohomail.in" => tls_pair("imap.zoho.in", "smtp.zoho.in"),

        "gmx.net" | "gmx.de" | "gmx.at" | "gmx.ch" | "gmx.eu" | "gmx.biz" | "gmx.org"
        | "gmx.info" => tls_pair("imap.gmx.net", "mail.gmx.net"),

        "web.de" => tls_pair("imap.web.de", "smtp.web.de"),
        "mail.com" | "email.com" | "usa.com" => tls_pair("imap.mail.com", "smtp.mail.com"),
        "mailbox.org" => tls_pair("imap.mailbox.org", "smtp.mailbox.org"),
        "t-online.de" | "magenta.de" => {
            tls_pair("secureimap.t-online.de", "securesmtp.t-online.de")
        }
        "ya.ru" | "narod.ru" => tls_pair("imap.yandex.com", "smtp.yandex.com"),
        "mail.ru" | "inbox.ru" | "list.ru" | "bk.ru" => tls_pair("imap.mail.ru", "smtp.mail.ru"),
        "qq.com" => tls_pair("imap.qq.com", "smtp.qq.com"),
        "163.com" => tls_pair("imap.163.com", "smtp.163.com"),
        "126.com" => tls_pair("imap.126.com", "smtp.126.com"),
        "naver.com" => tls_pair("imap.naver.com", "smtp.naver.com"),
        "comcast.net" => tls_pair("imap.comcast.net", "smtp.comcast.net"),
        "att.net" | "sbcglobal.net" | "bellsouth.net" => {
            tls_pair("imap.mail.att.net", "smtp.mail.att.net")
        }
        "free.fr" => tls_pair("imap.free.fr", "smtp.free.fr"),
        "orange.fr" | "wanadoo.fr" => tls_pair("imap.orange.fr", "smtp.orange.fr"),
        "libero.it" => tls_pair("imapmail.libero.it", "smtp.libero.it"),
        "seznam.cz" | "email.cz" | "post.cz" => tls_pair("imap.seznam.cz", "smtp.seznam.cz"),

        "posteo.net" | "posteo.org" => tls_pair("posteo.de", "posteo.de"),
        "yandex.net" => tls_pair("imap.yandex.com", "smtp.yandex.com"),

        // Yahoo Japan is a different service with other servers: not guessed.
        "yahoo.co.jp" => return None,

        _ if d.ends_with(".onmicrosoft.com") => {
            starttls_smtp_pair("outlook.office365.com", "smtp.office365.com")
        }

        // Families with one name and many country endings (outlook.de,
        // hotmail.co.uk, yahoo.com.au ...).
        _ if is_country_ending(rest) => match first {
            "outlook" | "hotmail" | "live" => {
                starttls_smtp_pair("outlook.office365.com", "smtp-mail.outlook.com")
            }
            "yahoo" => tls_pair("imap.mail.yahoo.com", "smtp.mail.yahoo.com"),
            "aol" => tls_pair("imap.aol.com", "smtp.aol.com"),
            "gmx" => tls_pair("imap.gmx.com", "mail.gmx.com"),
            "posteo" => tls_pair("posteo.de", "posteo.de"),
            "yandex" => tls_pair("imap.yandex.com", "smtp.yandex.com"),
            _ => return None,
        },
        _ => return None,
    };
    Some(found)
}

/// True for `com`, a two-letter country (`de`), or `co.xx` / `com.xx`.
/// Keeps the family rules from matching things like `outlook.example.test`.
fn is_country_ending(rest: &str) -> bool {
    let is_cc = |s: &str| s.len() == 2 && s.chars().all(|c| c.is_ascii_lowercase());
    match rest.split_once('.') {
        None => rest == "com" || is_cc(rest),
        Some((a, b)) => (a == "co" || a == "com") && is_cc(b),
    }
}

/// True when the provider puts sent mail into the Sent folder by itself, so
/// appending our own copy would show every sent mail twice.
pub(crate) fn provider_saves_sent(smtp_host: &str) -> bool {
    let h = smtp_host.trim_end_matches('.').to_ascii_lowercase();
    matches!(
        h.as_str(),
        "smtp.gmail.com"
            | "smtp.googlemail.com"
            | "smtp-relay.gmail.com"
            | "smtp.office365.com"
            | "smtp-mail.outlook.com"
            | "outlook.office365.com"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hosts(email: &str) -> (String, u16, Security, String, u16, Security) {
        let (i, o) = guess_settings(email).unwrap_or_else(|| panic!("no guess for {email}"));
        (i.host, i.port, i.security, o.host, o.port, o.security)
    }

    #[test]
    fn knows_the_big_providers() {
        assert_eq!(
            hosts("someone@gmail.com"),
            (
                "imap.gmail.com".into(),
                993,
                Security::Tls,
                "smtp.gmail.com".into(),
                465,
                Security::Tls
            )
        );
        assert_eq!(hosts("someone@googlemail.com").0, "imap.gmail.com");

        for d in ["outlook.com", "hotmail.com", "live.com", "hotmail.co.uk", "outlook.fr", "msn.com"] {
            let h = hosts(&format!("someone@{d}"));
            assert_eq!(h.0, "outlook.office365.com", "{d}");
            assert_eq!((h.1, h.2), (993, Security::Tls));
            assert_eq!(h.3, "smtp-mail.outlook.com");
            assert_eq!((h.4, h.5), (587, Security::StartTls));
        }
        assert_eq!(hosts("someone@team.onmicrosoft.com").3, "smtp.office365.com");

        for d in ["icloud.com", "me.com", "mac.com"] {
            let h = hosts(&format!("someone@{d}"));
            assert_eq!(h.0, "imap.mail.me.com");
            assert_eq!((h.3.as_str(), h.4, h.5), ("smtp.mail.me.com", 587, Security::StartTls));
        }

        for d in ["yahoo.com", "yahoo.co.uk", "ymail.com", "rocketmail.com"] {
            let h = hosts(&format!("someone@{d}"));
            assert_eq!(h.0, "imap.mail.yahoo.com", "{d}");
            assert_eq!((h.3.as_str(), h.4), ("smtp.mail.yahoo.com", 465));
        }

        assert_eq!(hosts("someone@fastmail.com").0, "imap.fastmail.com");
        assert_eq!(hosts("someone@fastmail.com").3, "smtp.fastmail.com");
        assert_eq!(hosts("someone@zoho.com").0, "imap.zoho.com");
        assert_eq!(hosts("someone@zohomail.eu").0, "imap.zoho.eu");
        assert_eq!(hosts("someone@gmx.com").0, "imap.gmx.com");
        assert_eq!(hosts("someone@gmx.com").3, "mail.gmx.com");
        assert_eq!(hosts("someone@gmx.de").0, "imap.gmx.net");
        assert_eq!(hosts("someone@gmx.net").3, "mail.gmx.net");
        assert_eq!(hosts("someone@aol.com").0, "imap.aol.com");
        assert_eq!(hosts("someone@web.de").0, "imap.web.de");
        assert_eq!(hosts("someone@posteo.net").0, "posteo.de");
        assert_eq!(hosts("someone@yandex.ru").0, "imap.yandex.com");
    }

    #[test]
    fn proton_points_at_the_local_bridge() {
        for d in ["proton.me", "protonmail.com", "pm.me"] {
            assert_eq!(
                hosts(&format!("someone@{d}")),
                (
                    "127.0.0.1".into(),
                    1143,
                    Security::StartTls,
                    "127.0.0.1".into(),
                    1025,
                    Security::StartTls
                )
            );
        }
    }

    #[test]
    fn case_and_spaces_do_not_matter() {
        assert_eq!(hosts("  Someone@GMail.COM ").0, "imap.gmail.com");
        assert_eq!(hosts("\"odd@local\"@gmail.com").0, "imap.gmail.com");
    }

    #[test]
    fn unknown_or_broken_gives_none() {
        for bad in [
            "someone@example.test",
            "someone@some-company.example",
            "someone@yahoo.co.jp",
            "not-an-address",
            "@gmail.com",
            "someone@",
            "someone@localhost",
            "someone@bad domain.com",
            "",
        ] {
            assert!(guess_settings(bad).is_none(), "{bad:?} should be unknown");
        }
        // A look-alike must not match a family rule by accident.
        for bad in [
            "someone@gmail.com.example.test",
            "someone@outlook.example.test",
            "someone@live.example",
            "someone@yahoo.school.example",
            "someone@hotmail.co.example",
        ] {
            assert!(guess_settings(bad).is_none(), "{bad:?} should be unknown");
        }
    }

    #[test]
    fn knows_who_saves_sent_mail() {
        assert!(provider_saves_sent("smtp.gmail.com"));
        assert!(provider_saves_sent("SMTP.Office365.com"));
        assert!(provider_saves_sent("smtp-mail.outlook.com"));
        assert!(!provider_saves_sent("smtp.fastmail.com"));
        assert!(!provider_saves_sent("127.0.0.1"));
    }
}
