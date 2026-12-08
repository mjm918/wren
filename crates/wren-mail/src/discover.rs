//! Online lookup of server settings (Mozilla "autoconfig").

use std::time::Duration;

use crate::error::{short, MailError};
use crate::providers::domain_of;
use crate::types::{Security, ServerSettings};

const ISPDB_HOST: &str = "autoconfig.thunderbird.net";
const MAX_BODY: usize = 512 * 1024;

/// Looks up IMAP and SMTP settings for the address online and returns
/// `(incoming IMAP, outgoing SMTP)`, or `Ok(None)` when nobody has settings
/// for this domain.
///
/// # What leaves the computer
///
/// Only the **domain** (the part after `@`). The part before the `@`, the
/// password and anything else are never sent. Up to three HTTPS requests are
/// made, in this order, stopping at the first that answers with settings:
///
/// 1. `https://autoconfig.<domain>/mail/config-v1.1.xml`: the provider's own
///    autoconfig server
/// 2. `https://<domain>/.well-known/autoconfig/mail/config-v1.1.xml`
/// 3. `https://autoconfig.thunderbird.net/v1.1/<domain>`: the public
///    Thunderbird ISP database, run by MZLA/Mozilla. They see the domain and
///    your IP address.
///
/// Plain HTTP is never used, and servers that offer no encryption are skipped.
/// This is optional: call [`crate::guess_settings`] first, it works offline.
///
/// Not done: DNS lookups (MX or SRV records), so a company domain hosted at a
/// big provider is only found if the company publishes autoconfig itself.
///
/// # Errors
///
/// `Invalid` if `email` is not an address. `CannotReach` if the lookup could
/// not be made at all (no internet). A domain nobody knows is `Ok(None)`.
pub async fn discover_settings(
    email: &str,
) -> Result<Option<(ServerSettings, ServerSettings)>, MailError> {
    let email = email.trim();
    let domain = domain_of(email)
        .ok_or_else(|| MailError::Invalid("this is not an email address".to_string()))?;

    let client = reqwest::Client::builder()
        .https_only(true)
        .connect_timeout(Duration::from_secs(6))
        .timeout(Duration::from_secs(10))
        .redirect(reqwest::redirect::Policy::limited(3))
        .user_agent("wren-mail")
        .build()
        .map_err(|e| MailError::Other(short(format!("cannot start the lookup: {e}"))))?;

    let urls = [
        format!("https://autoconfig.{domain}/mail/config-v1.1.xml"),
        format!("https://{domain}/.well-known/autoconfig/mail/config-v1.1.xml"),
        format!("https://{ISPDB_HOST}/v1.1/{domain}"),
    ];

    let mut last_was_unreachable = false;
    for url in &urls {
        match fetch(&client, url).await {
            Fetched::Body(xml) => {
                last_was_unreachable = false;
                if let Some(found) = parse_autoconfig(&xml, email) {
                    return Ok(Some(found));
                }
            }
            Fetched::NotThere => last_was_unreachable = false,
            Fetched::Unreachable => last_was_unreachable = true,
        }
    }

    // The first two hosts often do not exist, which is normal. If even the
    // public database could not be reached, we are most likely offline.
    if last_was_unreachable {
        return Err(MailError::CannotReach {
            host: ISPDB_HOST.to_string(),
        });
    }
    Ok(None)
}

enum Fetched {
    Body(String),
    NotThere,
    Unreachable,
}

async fn fetch(client: &reqwest::Client, url: &str) -> Fetched {
    let mut resp = match client.get(url).send().await {
        Ok(r) => r,
        Err(_) => return Fetched::Unreachable,
    };
    if !resp.status().is_success() {
        return Fetched::NotThere;
    }
    let mut body: Vec<u8> = Vec::new();
    loop {
        match resp.chunk().await {
            Ok(Some(chunk)) => {
                if body.len() + chunk.len() > MAX_BODY {
                    return Fetched::NotThere;
                }
                body.extend_from_slice(&chunk);
            }
            Ok(None) => break,
            Err(_) => return Fetched::Unreachable,
        }
    }
    Fetched::Body(String::from_utf8_lossy(&body).into_owned())
}

/// Reads a Mozilla autoconfig document (`clientConfig` v1.1) and picks the
/// first encrypted IMAP server and the first encrypted SMTP server.
pub(crate) fn parse_autoconfig(xml: &str, email: &str) -> Option<(ServerSettings, ServerSettings)> {
    let doc = roxmltree::Document::parse(xml).ok()?;
    let root = doc.root_element();
    if !root.has_tag_name("clientConfig") {
        return None;
    }
    let provider = root.children().find(|n| n.has_tag_name("emailProvider"))?;

    let pick = |tag: &str, kind: &str| -> Option<ServerSettings> {
        provider
            .children()
            .filter(|n| n.has_tag_name(tag) && n.attribute("type") == Some(kind))
            .find_map(|n| server_from(&n, email))
    };

    let incoming = pick("incomingServer", "imap")?;
    let outgoing = pick("outgoingServer", "smtp")?;
    Some((incoming, outgoing))
}

fn child_text<'a>(node: &roxmltree::Node<'a, '_>, tag: &str) -> Option<&'a str> {
    node.children()
        .find(|n| n.has_tag_name(tag))
        .and_then(|n| n.text())
        .map(str::trim)
}

fn server_from(node: &roxmltree::Node<'_, '_>, email: &str) -> Option<ServerSettings> {
    let security = match child_text(node, "socketType")?.to_ascii_uppercase().as_str() {
        "SSL" | "TLS" => Security::Tls,
        "STARTTLS" => Security::StartTls,
        // "plain" means no encryption. Never hand that out.
        _ => return None,
    };
    let port: u16 = child_text(node, "port")?.parse().ok()?;
    if port == 0 {
        return None;
    }

    let (local, domain) = email.rsplit_once('@').unwrap_or(("", ""));
    let host = child_text(node, "hostname")?
        .replace("%EMAILADDRESS%", email)
        .replace("%EMAILLOCALPART%", local)
        .replace("%EMAILDOMAIN%", domain)
        .to_ascii_lowercase();
    let host_ok = !host.is_empty()
        && host.len() <= 253
        && host
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-');
    if !host_ok {
        return None;
    }

    Some(ServerSettings {
        host,
        port,
        security,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<clientConfig version="1.1">
  <emailProvider id="example.test">
    <domain>example.test</domain>
    <displayName>Example Mail</displayName>
    <incomingServer type="pop3">
      <hostname>pop.example.test</hostname>
      <port>995</port>
      <socketType>SSL</socketType>
      <username>%EMAILADDRESS%</username>
      <authentication>password-cleartext</authentication>
    </incomingServer>
    <incomingServer type="imap">
      <hostname>imap.example.test</hostname>
      <port>143</port>
      <socketType>plain</socketType>
      <username>%EMAILADDRESS%</username>
      <authentication>password-cleartext</authentication>
    </incomingServer>
    <incomingServer type="imap">
      <hostname>IMAP.%EMAILDOMAIN%</hostname>
      <port>993</port>
      <socketType>SSL</socketType>
      <username>%EMAILADDRESS%</username>
      <authentication>password-cleartext</authentication>
    </incomingServer>
    <outgoingServer type="smtp">
      <hostname>smtp.example.test</hostname>
      <port>587</port>
      <socketType>STARTTLS</socketType>
      <username>%EMAILADDRESS%</username>
      <authentication>password-cleartext</authentication>
    </outgoingServer>
    <outgoingServer type="smtp">
      <hostname>smtp.example.test</hostname>
      <port>465</port>
      <socketType>SSL</socketType>
    </outgoingServer>
  </emailProvider>
</clientConfig>"#;

    #[test]
    fn reads_autoconfig_xml() {
        let (i, o) = parse_autoconfig(SAMPLE, "aina@example.test").unwrap();
        // The plain IMAP entry and the POP3 entry are skipped.
        assert_eq!(
            i,
            ServerSettings {
                host: "imap.example.test".into(),
                port: 993,
                security: Security::Tls
            }
        );
        // First usable SMTP entry wins.
        assert_eq!(
            o,
            ServerSettings {
                host: "smtp.example.test".into(),
                port: 587,
                security: Security::StartTls
            }
        );
    }

    #[test]
    fn rejects_what_is_not_autoconfig() {
        assert!(parse_autoconfig("", "aina@example.test").is_none());
        assert!(parse_autoconfig("<html><body>404</body></html>", "aina@example.test").is_none());
        assert!(parse_autoconfig("<clientConfig version=\"1.1\"/>", "aina@example.test").is_none());
        // IMAP only, no SMTP: not enough to set up an account.
        let imap_only = r#"<clientConfig><emailProvider id="x">
            <incomingServer type="imap"><hostname>imap.example.test</hostname><port>993</port><socketType>SSL</socketType></incomingServer>
        </emailProvider></clientConfig>"#;
        assert!(parse_autoconfig(imap_only, "aina@example.test").is_none());
        // A host name with odd characters is refused.
        let odd = r#"<clientConfig><emailProvider id="x">
            <incomingServer type="imap"><hostname>imap.example.test/evil?</hostname><port>993</port><socketType>SSL</socketType></incomingServer>
            <outgoingServer type="smtp"><hostname>smtp.example.test</hostname><port>465</port><socketType>SSL</socketType></outgoingServer>
        </emailProvider></clientConfig>"#;
        assert!(parse_autoconfig(odd, "aina@example.test").is_none());
    }

    #[tokio::test]
    async fn refuses_non_addresses_without_any_network() {
        assert!(matches!(
            discover_settings("not-an-address").await,
            Err(MailError::Invalid(_))
        ));
    }
}
