//! Shared helpers for the tests that talk to a real local mail server
//! (GreenMail in Docker). See the README for how to start it.
#![allow(dead_code)]

use std::io::Write;
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use wren_mail::{
    Address, FolderRole, MailAuth, MailClient, MailSettings, MessageSummary, OutgoingMail,
    Security, ServerSettings, TestOptions,
};

pub const DOMAIN: &str = "example.test";

/// Where the test server lives. Every value can be changed with an
/// environment variable; the defaults match the docker command in the README.
#[derive(Clone, Debug)]
pub struct Server {
    pub host: String,
    pub imap: u16,
    pub smtp: u16,
    pub imaps: u16,
    pub smtps: u16,
}

fn env_or(name: &str, default: &str) -> String {
    std::env::var(name)
        .ok()
        .filter(|v| !v.trim().is_empty())
        .unwrap_or_else(|| default.to_string())
}

fn port(name: &str, default: u16) -> u16 {
    env_or(name, &default.to_string())
        .parse()
        .unwrap_or_else(|_| panic!("{name} must be a port number"))
}

fn can_connect(host: &str, port: u16) -> bool {
    let addrs: Vec<SocketAddr> = match (host, port).to_socket_addrs() {
        Ok(a) => a.collect(),
        Err(_) => return false,
    };
    addrs
        .iter()
        .any(|a| TcpStream::connect_timeout(a, Duration::from_secs(2)).is_ok())
}

/// The test server, or `None` (after saying so, loudly) when it is not up.
pub fn server() -> Option<Server> {
    let s = Server {
        host: env_or("WREN_MAIL_TEST_HOST", "127.0.0.1"),
        imap: port("WREN_MAIL_TEST_IMAP_PORT", 3143),
        smtp: port("WREN_MAIL_TEST_SMTP_PORT", 3025),
        imaps: port("WREN_MAIL_TEST_IMAPS_PORT", 3993),
        smtps: port("WREN_MAIL_TEST_SMTPS_PORT", 3465),
    };
    if can_connect(&s.host, s.imap) && can_connect(&s.host, s.smtp) {
        return Some(s);
    }
    // Written straight to stderr so it shows even though the test harness
    // hides the output of passing tests.
    let _ = writeln!(
        std::io::stderr(),
        "\nSKIPPED: no test mail server at {}:{} (IMAP) / {}:{} (SMTP). \
         Start GreenMail (see crates/wren-mail/README.md) to run this test.",
        s.host, s.imap, s.host, s.smtp
    );
    None
}

/// Use at the top of a test: `let Some(srv) = common::server() else { return };`
pub fn email(user: &str) -> String {
    format!("{user}@{DOMAIN}")
}

pub fn person(user: &str) -> Address {
    Address::new("", email(user))
}

pub fn display_name(user: &str) -> String {
    let mut chars = user.chars();
    match chars.next() {
        Some(first) => format!("{}{} Tester", first.to_uppercase(), chars.as_str()),
        None => "Tester".to_string(),
    }
}

/// Which pair of ports to use.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Ports {
    /// 3143 / 3025 without encryption.
    Plain,
    /// 3143 / 3025, upgraded with STARTTLS.
    StartTls,
    /// 3993 / 3465, TLS from the start.
    Tls,
}

pub fn settings_with(srv: &Server, user: &str, ports: Ports, auth: MailAuth) -> MailSettings {
    let (imap, smtp, security) = match ports {
        Ports::Plain => (srv.imap, srv.smtp, Security::None),
        Ports::StartTls => (srv.imap, srv.smtp, Security::StartTls),
        Ports::Tls => (srv.imaps, srv.smtps, Security::Tls),
    };
    MailSettings {
        email: email(user),
        display_name: display_name(user),
        // GreenMail signs users in by their short name.
        username: user.to_string(),
        auth,
        incoming: ServerSettings {
            host: srv.host.clone(),
            port: imap,
            security,
        },
        outgoing: ServerSettings {
            host: srv.host.clone(),
            port: smtp,
            security,
        },
    }
}

pub fn password(user: &str) -> MailAuth {
    MailAuth::Password(format!("pw-{user}"))
}

/// A client on the plain ports with the right password.
pub fn client(srv: &Server, user: &str) -> MailClient {
    MailClient::new(settings_with(srv, user, Ports::Plain, password(user)))
}

/// The test server's certificate is self-signed.
pub fn trusting() -> TestOptions {
    TestOptions {
        danger_accept_invalid_certs: true,
        ..Default::default()
    }
}

/// A short text that is different on every run, to tell this run's mails apart.
pub fn token() -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    format!("t{:x}", nanos % 0xffff_ffff_ffff)
}

pub fn text_mail(to: &[&str], subject: &str, text: &str) -> OutgoingMail {
    OutgoingMail {
        to: to.iter().map(|u| person(u)).collect(),
        subject: subject.to_string(),
        text: text.to_string(),
        ..Default::default()
    }
}

/// Empties every folder of the account, so a test starts from a known state
/// no matter what earlier runs left behind. Uses only the public API.
pub async fn wipe(client: &MailClient) {
    let folders = client.folders().await.expect("folders for wipe");
    let trash: Option<String> = folders
        .iter()
        .find(|f| f.role == FolderRole::Trash)
        .map(|f| f.id.clone());

    for folder in folders.iter().filter(|f| Some(&f.id) != trash.as_ref()) {
        loop {
            let mails = client.list(&folder.id, 500, None).await.expect("list for wipe");
            if mails.is_empty() {
                break;
            }
            let uids: Vec<u32> = mails.iter().map(|m| m.uid).collect();
            client.trash(&folder.id, &uids).await.expect("trash for wipe");
        }
    }
    // Trash last (it may have just been made): deleting there is for good.
    let folders = client.folders().await.expect("folders for wipe");
    if let Some(trash) = folders.iter().find(|f| f.role == FolderRole::Trash) {
        loop {
            let mails = client.list(&trash.id, 500, None).await.expect("list trash");
            if mails.is_empty() {
                break;
            }
            let uids: Vec<u32> = mails.iter().map(|m| m.uid).collect();
            client.trash(&trash.id, &uids).await.expect("empty trash");
        }
    }
}

/// Lists `folder` until a mail matching `want` shows up (delivery is quick
/// but not instant), or fails after a few seconds.
pub async fn wait_for_mail(
    client: &MailClient,
    folder: &str,
    what: &str,
    want: impl Fn(&MessageSummary) -> bool,
) -> MessageSummary {
    let started = Instant::now();
    loop {
        let mails = client.list(folder, 50, None).await.expect("list while waiting");
        if let Some(found) = mails.into_iter().find(|m| want(m)) {
            return found;
        }
        if started.elapsed() > Duration::from_secs(10) {
            panic!("mail did not arrive in {folder}: {what}");
        }
        tokio::time::sleep(Duration::from_millis(150)).await;
    }
}

pub async fn folder_id(client: &MailClient, role: FolderRole) -> String {
    client
        .folders()
        .await
        .expect("folders")
        .into_iter()
        .find(|f| f.role == role)
        .unwrap_or_else(|| panic!("no folder with role {role:?}"))
        .id
}

pub fn subjects(mails: &[MessageSummary]) -> Vec<String> {
    mails.iter().map(|m| m.subject.clone()).collect()
}
