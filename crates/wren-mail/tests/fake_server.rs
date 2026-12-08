//! Sign-in paths the Docker test server cannot show, played against a tiny
//! scripted IMAP server that lives inside the test. Needs no Docker.
//!
//! It checks what we put on the wire for SASL sign-ins, how refusals the big
//! providers send are read, and that folder roles come from the server's
//! special-use flags.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::Engine;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use wren_mail::{
    FolderRole, MailAuth, MailClient, MailError, MailSettings, Security, ServerSettings,
};

#[derive(Clone, Copy)]
enum SignIn {
    Accept,
    /// A plain `NO` with these words.
    Refuse(&'static str),
    /// How Gmail and Outlook refuse a bad OAuth token: first a second "+"
    /// line with the reason, and the `NO` only after the client answers it.
    RefuseOAuthInTwoSteps,
}

const FOLDERS: &str = "* LIST (\\HasNoChildren) \"/\" \"INBOX\"\r\n\
* LIST (\\HasChildren \\Noselect) \"/\" \"[Gmail]\"\r\n\
* LIST (\\All \\HasNoChildren) \"/\" \"[Gmail]/All Mail\"\r\n\
* LIST (\\Drafts \\HasNoChildren) \"/\" \"[Gmail]/Entw&APw-rfe\"\r\n\
* LIST (\\HasNoChildren \\Sent) \"/\" \"[Gmail]/Gesendet\"\r\n\
* LIST (\\HasNoChildren \\Junk) \"/\" \"[Gmail]/Spam\"\r\n\
* LIST (\\HasNoChildren \\Trash) \"/\" \"[Gmail]/Papierkorb\"\r\n\
* LIST (\\HasNoChildren) \"/\" \"Projekte/&AMQ-rger\"\r\n";

async fn serve(stream: TcpStream, sign_in: SignIn, seen: Arc<Mutex<Vec<String>>>) -> std::io::Result<()> {
    let (read, mut write) = stream.into_split();
    let mut lines = BufReader::new(read).lines();
    write.write_all(b"* OK fake server ready\r\n").await?;

    while let Some(line) = lines.next_line().await? {
        seen.lock().unwrap().push(line.clone());
        let mut words = line.splitn(3, ' ');
        let tag = words.next().unwrap_or("");
        let command = words.next().unwrap_or("").to_ascii_uppercase();
        let rest = words.next().unwrap_or("");

        let reply = match command.as_str() {
            "LOGIN" => match sign_in {
                SignIn::Accept => format!("{tag} OK signed in\r\n"),
                SignIn::Refuse(words) => format!("{tag} NO {words}\r\n"),
                SignIn::RefuseOAuthInTwoSteps => format!("{tag} NO use OAuth\r\n"),
            },
            "AUTHENTICATE" => {
                write.write_all(b"+ \r\n").await?;
                let answer = lines.next_line().await?.unwrap_or_default();
                seen.lock().unwrap().push(format!("SASL {answer}"));
                match sign_in {
                    SignIn::Accept => format!("{tag} OK signed in\r\n"),
                    SignIn::Refuse(words) => format!("{tag} NO {words}\r\n"),
                    SignIn::RefuseOAuthInTwoSteps => {
                        // base64 of {"status":"400","schemes":"Bearer","scope":"https://mail.example.test/"}
                        write
                            .write_all(b"+ eyJzdGF0dXMiOiI0MDAiLCJzY2hlbWVzIjoiQmVhcmVyIiwic2NvcGUiOiJodHRwczovL21haWwuZXhhbXBsZS50ZXN0LyJ9\r\n")
                            .await?;
                        let second = lines.next_line().await?.unwrap_or_default();
                        seen.lock().unwrap().push(format!("SASL-2 {second:?}"));
                        format!("{tag} NO [AUTHENTICATIONFAILED] Invalid credentials (Failure)\r\n")
                    }
                }
            }
            "CAPABILITY" => format!("* CAPABILITY IMAP4rev1 UIDPLUS MOVE IDLE\r\n{tag} OK done\r\n"),
            "LIST" => format!("{FOLDERS}{tag} OK done\r\n"),
            "STATUS" => {
                let name = rest.split(" (").next().unwrap_or("INBOX");
                format!("* STATUS {name} (MESSAGES 7 UIDNEXT 20 UNSEEN 2)\r\n{tag} OK done\r\n")
            }
            "LOGOUT" => {
                write
                    .write_all(format!("* BYE bye\r\n{tag} OK done\r\n").as_bytes())
                    .await?;
                break;
            }
            _ => format!("{tag} OK done\r\n"),
        };
        write.write_all(reply.as_bytes()).await?;
    }
    Ok(())
}

/// Starts the fake server. Returns its port and everything clients send it.
async fn fake_imap(sign_in: SignIn) -> (u16, Arc<Mutex<Vec<String>>>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let seen = Arc::new(Mutex::new(Vec::new()));
    let log = seen.clone();
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            tokio::spawn(serve(stream, sign_in, log.clone()));
        }
    });
    (port, seen)
}

fn client(port: u16, username: &str, auth: MailAuth) -> MailClient {
    let server = ServerSettings {
        host: "127.0.0.1".into(),
        port,
        security: Security::None,
    };
    MailClient::new(MailSettings {
        email: "aina@example.test".into(),
        display_name: "Aina Tester".into(),
        username: username.into(),
        auth,
        incoming: server.clone(),
        outgoing: server,
    })
}

/// The decoded SASL answer the fake server got.
fn sasl_answer(seen: &Arc<Mutex<Vec<String>>>) -> Vec<u8> {
    let lines = seen.lock().unwrap();
    let line = lines
        .iter()
        .find_map(|l| l.strip_prefix("SASL "))
        .expect("a SASL answer");
    base64::engine::general_purpose::STANDARD
        .decode(line)
        .expect("base64")
}

async fn within<T>(what: impl std::future::Future<Output = T>) -> T {
    tokio::time::timeout(Duration::from_secs(20), what)
        .await
        .expect("the fake server exchange got stuck")
}

#[tokio::test(flavor = "multi_thread")]
async fn oauth_token_is_sent_as_xoauth2() {
    let (port, seen) = fake_imap(SignIn::Accept).await;
    let c = client(port, "aina@example.test", MailAuth::OAuthToken("tok-123".into()));
    within(c.folders()).await.expect("signed in with the token");

    assert!(seen.lock().unwrap()[0].ends_with(" AUTHENTICATE XOAUTH2"));
    assert_eq!(
        sasl_answer(&seen),
        b"user=aina@example.test\x01auth=Bearer tok-123\x01\x01".to_vec()
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_oauth_token_is_reported_as_wrong_password() {
    let (port, seen) = fake_imap(SignIn::RefuseOAuthInTwoSteps).await;
    let c = client(port, "aina@example.test", MailAuth::OAuthToken("old-token".into()));
    let err = within(c.folders()).await.unwrap_err();
    assert_eq!(err, MailError::WrongPassword);
    // The server's second "+" line was answered with an empty line, as the
    // XOAUTH2 rules ask; without that the sign-in would hang.
    assert!(seen.lock().unwrap().iter().any(|l| l == "SASL-2 \"\""));
    assert!(!format!("{err:?}").contains("old-token"));
}

#[tokio::test(flavor = "multi_thread")]
async fn passwords_with_other_letters_use_sasl_plain() {
    let (port, seen) = fake_imap(SignIn::Accept).await;
    let c = client(port, "jürgen@example.test", MailAuth::Password("pässwört ✓".into()));
    within(c.folders()).await.expect("signed in");

    assert!(seen.lock().unwrap()[0].ends_with(" AUTHENTICATE PLAIN"));
    assert_eq!(
        sasl_answer(&seen),
        "\0jürgen@example.test\0pässwört ✓".as_bytes().to_vec()
    );

    // Plain ASCII goes through the normal LOGIN command.
    let (port, seen) = fake_imap(SignIn::Accept).await;
    let c = client(port, "aina", MailAuth::Password("pw \"quoted\" \\ one".into()));
    within(c.folders()).await.expect("signed in");
    let first = seen.lock().unwrap()[0].clone();
    assert!(
        first.ends_with(" LOGIN \"aina\" \"pw \\\"quoted\\\" \\\\ one\""),
        "{first}"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn provider_refusals_are_told_apart() {
    let (port, _) = fake_imap(SignIn::Refuse(
        "[ALERT] Application-specific password required: https://support.example.test/185833 (Failure)",
    ))
    .await;
    let c = client(port, "aina@example.test", MailAuth::Password("normal-password".into()));
    let err = within(c.folders()).await.unwrap_err();
    assert_eq!(err, MailError::AppPasswordNeeded);
    assert!(err.user_message().contains("app password"));

    let (port, _) = fake_imap(SignIn::Refuse("[AUTHENTICATIONFAILED] Invalid credentials (Failure)")).await;
    let c = client(port, "aina@example.test", MailAuth::Password("normal-password".into()));
    assert_eq!(within(c.folders()).await.unwrap_err(), MailError::WrongPassword);
}

#[tokio::test(flavor = "multi_thread")]
async fn folder_roles_come_from_the_servers_flags() {
    let (port, _) = fake_imap(SignIn::Accept).await;
    let c = client(port, "aina", MailAuth::Password("pw".into()));
    let folders = within(c.folders()).await.expect("folders");

    let got: Vec<(&str, FolderRole)> = folders.iter().map(|f| (f.id.as_str(), f.role)).collect();
    assert_eq!(
        got,
        vec![
            ("INBOX", FolderRole::Inbox),
            ("[Gmail]/Entw&APw-rfe", FolderRole::Drafts),
            ("[Gmail]/Gesendet", FolderRole::Sent),
            ("[Gmail]/All Mail", FolderRole::Archive),
            ("[Gmail]/Spam", FolderRole::Junk),
            ("[Gmail]/Papierkorb", FolderRole::Trash),
            ("Projekte/&AMQ-rger", FolderRole::Other),
        ],
        "{folders:#?}"
    );
    // Names are decoded for people; ids stay as the server spells them.
    let drafts = &folders[1];
    assert_eq!(drafts.name, "Entwürfe");
    assert_eq!(drafts.path, vec!["[Gmail]".to_string(), "Entwürfe".to_string()]);
    let other = &folders[6];
    assert_eq!(other.name, "Ärger");
    assert_eq!(other.path, vec!["Projekte".to_string(), "Ärger".to_string()]);
    assert_eq!((other.total, other.unread), (7, 2));
}
