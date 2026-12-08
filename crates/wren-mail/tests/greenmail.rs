//! End-to-end tests against a real local mail server (GreenMail in Docker).
//!
//! Each test owns its accounts and empties them first, so tests can run side
//! by side and runs do not depend on each other. Only made-up accounts at
//! `example.test` on the local server are used. Without the server every
//! test prints "SKIPPED" and passes.

mod common;

use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use common::*;
use wren_mail::{
    thread_messages, Address, FolderRole, MailAuth, MailClient, MailError, OutgoingAttachment,
    OutgoingMail, TestOptions,
};

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64
}

// ---------------------------------------------------------------- sign-in

#[tokio::test(flavor = "multi_thread")]
async fn check_accepts_good_and_refuses_wrong_password() {
    let Some(srv) = server() else { return };

    client(&srv, "aina").check().await.expect("good password");

    let wrong = MailClient::new(settings_with(
        &srv,
        "aina",
        Ports::Plain,
        MailAuth::Password("not-the-password".into()),
    ));
    let err = wrong.check().await.unwrap_err();
    assert_eq!(err, MailError::WrongPassword);
    assert_eq!(
        err.user_message(),
        "The email or password is wrong. Check them and try again."
    );
    // The secret is in neither the error nor the debug output.
    assert!(!format!("{err:?} {wrong:?}").contains("not-the-password"));

    // The IMAP half alone reports it too.
    assert_eq!(wrong.folders().await.unwrap_err(), MailError::WrongPassword);

    let nobody = MailClient::new(settings_with(
        &srv,
        "nobody-here",
        Ports::Plain,
        MailAuth::Password("pw-aina".into()),
    ));
    assert_eq!(nobody.check().await.unwrap_err(), MailError::WrongPassword);
}

#[tokio::test(flavor = "multi_thread")]
async fn tls_and_starttls_work_and_untrusted_certificates_are_refused() {
    let Some(srv) = server() else { return };

    // TLS from the start (993/465 style). The server's certificate is
    // self-signed, so by default we must refuse it...
    let strict = MailClient::new(settings_with(&srv, "aina", Ports::Tls, password("aina")));
    let err = strict.check().await.unwrap_err();
    assert!(matches!(err, MailError::Tls(_)), "{err:?}");
    assert!(matches!(strict.folders().await, Err(MailError::Tls(_))));

    // ...and accept it only with the test switch.
    let tls = strict.clone().with_test_options(trusting());
    tls.check().await.expect("TLS sign-in");
    let folders = tls.folders().await.expect("folders over TLS");
    assert!(folders.iter().any(|f| f.role == FolderRole::Inbox));

    // STARTTLS on the plain ports.
    let strict = MailClient::new(settings_with(&srv, "aina", Ports::StartTls, password("aina")));
    assert!(matches!(strict.check().await, Err(MailError::Tls(_))));
    let starttls = strict.with_test_options(trusting());
    starttls.check().await.expect("STARTTLS sign-in");
    assert!(!starttls.folders().await.expect("folders over STARTTLS").is_empty());

    // Wrong password over TLS is still "wrong password", not a TLS error.
    let wrong = MailClient::new(settings_with(
        &srv,
        "aina",
        Ports::Tls,
        MailAuth::Password("nope".into()),
    ))
    .with_test_options(trusting());
    assert_eq!(wrong.check().await.unwrap_err(), MailError::WrongPassword);
}

#[tokio::test(flavor = "multi_thread")]
async fn wrong_security_setting_is_a_tls_error() {
    let Some(srv) = server() else { return };
    // Asking for TLS on the port that speaks plain text.
    let mut settings = settings_with(&srv, "aina", Ports::Tls, password("aina"));
    settings.incoming.port = srv.imap;
    settings.outgoing.port = srv.smtp;
    let c = MailClient::new(settings).with_test_options(trusting());
    assert!(matches!(c.folders().await, Err(MailError::Tls(_))));
    assert!(matches!(c.check().await, Err(MailError::Tls(_))));

    // IMAP set up right, only SMTP wrong: the SMTP side reports it the same way.
    let mut settings = settings_with(&srv, "aina", Ports::Plain, password("aina"));
    settings.outgoing.security = wren_mail::Security::Tls;
    let c = MailClient::new(settings).with_test_options(trusting());
    c.folders().await.expect("IMAP side is fine");
    let err = c.check().await.unwrap_err();
    assert!(matches!(err, MailError::Tls(_)), "{err:?}");
    let err = c.send(text_mail(&["aina"], "x", "y")).await.unwrap_err();
    assert!(matches!(err, MailError::Tls(_)), "{err:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn oauth_token_signs_in_with_xoauth2() {
    let Some(srv) = server() else { return };
    // GreenMail offers XOAUTH2 on IMAP and SMTP and takes the account's
    // password as the token. That checks the XOAUTH2 exchange itself; it says
    // nothing about getting real tokens from Google or Microsoft.
    let good = MailClient::new(settings_with(
        &srv,
        "aina",
        Ports::Plain,
        MailAuth::OAuthToken("pw-aina".into()),
    ));
    good.check().await.expect("XOAUTH2 on IMAP and SMTP");
    assert!(!good.folders().await.unwrap().is_empty());

    let bad = MailClient::new(settings_with(
        &srv,
        "aina",
        Ports::Plain,
        MailAuth::OAuthToken("expired-token".into()),
    ));
    assert_eq!(bad.check().await.unwrap_err(), MailError::WrongPassword);
    assert_eq!(bad.folders().await.unwrap_err(), MailError::WrongPassword);

    // A mail sent with token sign-in really goes out.
    let lena = client(&srv, "lena");
    wipe(&lena).await;
    let tok = token();
    let subject = format!("Token mail {tok}");
    let sent = good
        .send(text_mail(&["lena"], &subject, "sent with XOAUTH2"))
        .await
        .expect("send with XOAUTH2");
    let got = wait_for_mail(&lena, "INBOX", &subject, |m| m.subject == subject).await;
    assert_eq!(got.message_id, sent.message_id);
}

#[tokio::test(flavor = "multi_thread")]
async fn unreachable_servers_are_reported_with_their_host() {
    let Some(srv) = server() else { return };

    // Nothing listens on port 1.
    let mut settings = settings_with(&srv, "aina", Ports::Plain, password("aina"));
    settings.incoming.port = 1;
    settings.outgoing.port = 1;
    let c = MailClient::new(settings);
    let err = c.check().await.unwrap_err();
    assert_eq!(
        err,
        MailError::CannotReach {
            host: srv.host.clone()
        }
    );
    assert!(err.user_message().contains(&srv.host));
    assert!(matches!(
        c.list("INBOX", 5, None).await,
        Err(MailError::CannotReach { .. })
    ));
    assert!(matches!(
        c.send(text_mail(&["aina"], "x", "y")).await,
        Err(MailError::CannotReach { .. })
    ));

    // A name that does not exist (".invalid" never resolves).
    let mut settings = settings_with(&srv, "aina", Ports::Plain, password("aina"));
    settings.incoming.host = "imap.nowhere.invalid".into();
    settings.outgoing.host = "smtp.nowhere.invalid".into();
    let err = MailClient::new(settings).check().await.unwrap_err();
    assert_eq!(
        err,
        MailError::CannotReach {
            host: "imap.nowhere.invalid".into()
        }
    );

    // IMAP fine, only SMTP down: the error names the SMTP side.
    let mut settings = settings_with(&srv, "aina", Ports::Plain, password("aina"));
    settings.outgoing.host = "smtp.nowhere.invalid".into();
    let err = MailClient::new(settings).check().await.unwrap_err();
    assert_eq!(
        err,
        MailError::CannotReach {
            host: "smtp.nowhere.invalid".into()
        }
    );
}

// ------------------------------------------------- send, read, reply, find

#[tokio::test(flavor = "multi_thread")]
async fn send_receive_read_flags_reply_thread_and_search() {
    let Some(srv) = server() else { return };
    let ben = client(&srv, "ben");
    let cleo = client(&srv, "cleo");
    let kai = client(&srv, "kai");
    wipe(&ben).await;
    wipe(&cleo).await;
    wipe(&kai).await;

    let tok = token();
    let subject = format!("Grüße aus Köln – 日本語 🎉 zebra{tok}");
    let text = format!("Hallo Cleo,\n\nüber den Plan reden wir später. quokka{tok}\n\nBen");
    let html = format!("<html><body><p>Hallo <b>Cleo</b>,</p><p>über den Plan reden wir später. quokka{tok}</p><p>Ben</p></body></html>");
    let big: Vec<u8> = (0..150_000u32).map(|i| (i % 251) as u8).collect();
    let started = now();

    let sent = ben
        .send(OutgoingMail {
            to: vec![Address::new("Cléo Tester", email("cleo"))],
            cc: vec![],
            bcc: vec![person("kai")],
            subject: subject.clone(),
            text: text.clone(),
            html: Some(html.clone()),
            in_reply_to: None,
            references: vec![],
            attachments: vec![
                OutgoingAttachment {
                    name: "Übersicht 2026.bin".into(),
                    mime: "application/octet-stream".into(),
                    data: big.clone(),
                },
                OutgoingAttachment {
                    name: "note.txt".into(),
                    mime: "text/plain".into(),
                    data: b"hello from a file\n".to_vec(),
                },
            ],
        })
        .await
        .expect("send");
    assert!(sent.message_id.ends_with("@example.test"));
    assert!(sent.saved_to_sent);

    // --- Cleo lists it.
    let listed = wait_for_mail(&cleo, "INBOX", "first mail", |m| m.subject == subject).await;
    assert_eq!(cleo.list("INBOX", 20, None).await.unwrap().len(), 1);
    assert_eq!(listed.message_id, sent.message_id);
    assert_eq!(listed.from, Address::new("Ben Tester", email("ben")));
    assert_eq!(listed.to, vec![Address::new("Cléo Tester", email("cleo"))]);
    assert!(listed.cc.is_empty());
    assert_eq!(listed.in_reply_to, None);
    assert!(listed.references.is_empty());
    assert_eq!(listed.thread_key, format!("id:{}", sent.message_id));
    assert!(!listed.seen && !listed.flagged && !listed.answered);
    assert!(listed.has_attachments);
    assert!(listed.size > 150_000, "size {}", listed.size);
    assert!((listed.date - started).abs() < 300, "date {}", listed.date);
    assert!(
        listed.preview.starts_with("Hallo Cleo, über den Plan reden wir später."),
        "{:?}",
        listed.preview
    );

    // --- Cleo reads it.
    let detail = cleo.message("INBOX", listed.uid).await.expect("message");
    assert_eq!(detail.summary.uid, listed.uid);
    assert_eq!(detail.summary.subject, subject);
    assert_eq!(detail.summary.message_id, sent.message_id);
    assert_eq!(detail.summary.from, listed.from);
    assert_eq!(detail.text, text);
    assert!(detail.html.as_deref().unwrap().contains("<b>Cleo</b>"));
    assert!(detail.summary.has_attachments);
    assert_eq!(detail.summary.preview, listed.preview);
    assert_eq!(detail.attachments.len(), 2, "{:?}", detail.attachments);
    let file = &detail.attachments[0];
    assert_eq!(file.name, "Übersicht 2026.bin");
    assert_eq!(file.mime, "application/octet-stream");
    assert_eq!(file.size as usize, big.len());
    assert!(!file.inline);
    let note = &detail.attachments[1];
    assert_eq!((note.name.as_str(), note.mime.as_str()), ("note.txt", "text/plain"));

    let bytes = cleo.attachment("INBOX", listed.uid, &file.id).await.expect("attachment");
    assert_eq!(bytes, big);
    // A fresh client has nothing cached: this one downloads the mail again.
    let fresh = client(&srv, "cleo");
    assert_eq!(
        fresh.attachment("INBOX", listed.uid, &note.id).await.unwrap(),
        b"hello from a file\n".to_vec()
    );
    assert_eq!(
        cleo.attachment("INBOX", listed.uid, "999").await.unwrap_err(),
        MailError::NotFound("this attachment".into())
    );
    assert!(matches!(
        cleo.message("INBOX", listed.uid + 1000).await,
        Err(MailError::NotFound(_))
    ));

    // Listing, reading and fetching attachments did not mark it as read.
    let again = &cleo.list("INBOX", 20, None).await.unwrap()[0];
    assert!(!again.seen);

    // --- Flags go there and back.
    let uid = [listed.uid];
    cleo.set_seen("INBOX", &uid, true).await.unwrap();
    cleo.set_flagged("INBOX", &uid, true).await.unwrap();
    cleo.set_answered("INBOX", &uid, true).await.unwrap();
    let m = &cleo.list("INBOX", 20, None).await.unwrap()[0];
    assert!(m.seen && m.flagged && m.answered);
    let d = cleo.message("INBOX", listed.uid).await.unwrap();
    assert!(d.summary.seen && d.summary.flagged && d.summary.answered);
    let inbox = &cleo.folders().await.unwrap()[0];
    assert_eq!((inbox.role, inbox.total, inbox.unread), (FolderRole::Inbox, 1, 0));

    cleo.set_seen("INBOX", &uid, false).await.unwrap();
    cleo.set_flagged("INBOX", &uid, false).await.unwrap();
    let m = &cleo.list("INBOX", 20, None).await.unwrap()[0];
    assert!(!m.seen && !m.flagged && m.answered);
    assert_eq!(cleo.folders().await.unwrap()[0].unread, 1);

    // --- Ben has a copy in Sent, already read.
    let ben_sent = folder_id(&ben, FolderRole::Sent).await;
    let copies = ben.list(&ben_sent, 20, None).await.unwrap();
    assert_eq!(copies.len(), 1);
    assert_eq!(copies[0].message_id, sent.message_id);
    assert_eq!(copies[0].subject, subject);
    assert!(copies[0].seen);
    assert!(copies[0].has_attachments);

    // --- The Bcc person got it, without being named in the mail.
    let blind = wait_for_mail(&kai, "INBOX", "bcc copy", |m| m.subject == subject).await;
    assert_eq!(blind.to, vec![Address::new("Cléo Tester", email("cleo"))]);
    assert!(blind.cc.is_empty());

    // --- Cleo answers, Ben answers back: one conversation.
    let re_subject = format!("Re: {subject}");
    let reply = cleo
        .send(OutgoingMail {
            to: vec![person("ben")],
            subject: re_subject.clone(),
            text: "Danke, passt!".into(),
            in_reply_to: Some(listed.message_id.clone()),
            references: vec![listed.message_id.clone()],
            ..Default::default()
        })
        .await
        .expect("reply");

    let got_reply = wait_for_mail(&ben, "INBOX", "reply", |m| m.subject == re_subject).await;
    assert_eq!(got_reply.message_id, reply.message_id);
    assert_eq!(got_reply.in_reply_to.as_deref(), Some(sent.message_id.as_str()));
    assert_eq!(got_reply.references, vec![sent.message_id.clone()]);
    assert_eq!(got_reply.thread_key, listed.thread_key);
    assert_eq!(got_reply.preview, "Danke, passt!");
    assert!(!got_reply.has_attachments);

    let reply2 = ben
        .send(OutgoingMail {
            to: vec![person("cleo")],
            subject: re_subject.clone(),
            text: "Super, bis dann.".into(),
            // Ids with angle brackets are fine too.
            in_reply_to: Some(format!("<{}>", got_reply.message_id)),
            references: vec![
                format!("<{}>", sent.message_id),
                format!("<{}>", got_reply.message_id),
            ],
            ..Default::default()
        })
        .await
        .expect("second reply");

    // Something unrelated in between.
    let other_subject = format!("Something else {tok}");
    ben.send(text_mail(&["cleo"], &other_subject, "not part of the thread"))
        .await
        .unwrap();
    wait_for_mail(&cleo, "INBOX", "unrelated", |m| m.subject == other_subject).await;

    let cleo_inbox = cleo.list("INBOX", 20, None).await.unwrap();
    assert_eq!(cleo_inbox.len(), 3);
    // Newest first.
    assert!(cleo_inbox.windows(2).all(|w| w[0].uid > w[1].uid));
    let second = cleo_inbox
        .iter()
        .find(|m| m.message_id == reply2.message_id)
        .expect("second reply listed");
    assert_eq!(
        second.references,
        vec![sent.message_id.clone(), reply.message_id.clone()]
    );
    assert_eq!(second.in_reply_to.as_deref(), Some(reply.message_id.as_str()));
    assert_eq!(second.thread_key, listed.thread_key);

    let threads = thread_messages(&cleo_inbox);
    assert_eq!(threads.len(), 2, "{threads:#?}");
    let talk = threads
        .iter()
        .find(|t| t.key == listed.thread_key)
        .expect("the conversation");
    assert_eq!(talk.uids, vec![listed.uid, second.uid]);
    assert_eq!(talk.subject, subject);
    assert_eq!(talk.unread_count, 2);
    assert_eq!(talk.last_date, second.date);
    assert_eq!(talk.participants, vec![Address::new("Ben Tester", email("ben"))]);

    // --- Search: subject, body, sender, nothing.
    let by_subject = cleo.search("INBOX", &format!("zebra{tok}"), 10).await.unwrap();
    assert_eq!(by_subject.len(), 2, "{:?}", subjects(&by_subject));
    assert!(by_subject.windows(2).all(|w| w[0].uid > w[1].uid));
    assert!(by_subject.iter().all(|m| m.subject.contains(&format!("zebra{tok}"))));

    let by_body = cleo.search("INBOX", &format!("quokka{tok}"), 10).await.unwrap();
    assert_eq!(by_body.len(), 1);
    assert_eq!(by_body[0].uid, listed.uid);
    assert!(by_body[0].has_attachments);
    assert!(!by_body[0].preview.is_empty());

    let by_sender = cleo.search("INBOX", "ben@example.test", 10).await.unwrap();
    assert_eq!(by_sender.len(), 3);
    assert_eq!(cleo.search("INBOX", "ben@example.test", 2).await.unwrap().len(), 2);

    assert!(cleo.search("INBOX", &format!("nothing-{tok}"), 10).await.unwrap().is_empty());
    assert!(cleo.search("INBOX", "   ", 10).await.unwrap().is_empty());
    // Text that would break a careless SEARCH command is just text.
    assert!(cleo.search("INBOX", "\" OR ALL \\ \r\n", 10).await.unwrap().is_empty());
    assert!(matches!(
        cleo.search("No Such Folder", "x", 10).await,
        Err(MailError::NotFound(_))
    ));
}

// ------------------------------------ folders, drafts, move, archive, trash

#[tokio::test(flavor = "multi_thread")]
async fn folders_roles_drafts_move_archive_and_trash() {
    let Some(srv) = server() else { return };
    let dan = client(&srv, "dan");
    wipe(&dan).await;
    let tok = token();

    for name in ["Alpha", "Beta", "Gamma"] {
        dan.send(text_mail(&["dan"], &format!("{name} {tok}"), &format!("body of {name}")))
            .await
            .unwrap();
    }
    wait_for_mail(&dan, "INBOX", "Gamma", |m| m.subject.starts_with("Gamma")).await;
    let inbox = dan.list("INBOX", 20, None).await.unwrap();
    assert_eq!(
        subjects(&inbox),
        vec![format!("Gamma {tok}"), format!("Beta {tok}"), format!("Alpha {tok}")]
    );
    let uid_of = |name: &str| inbox.iter().find(|m| m.subject.starts_with(name)).unwrap().uid;
    let (alpha, beta, gamma) = (uid_of("Alpha"), uid_of("Beta"), uid_of("Gamma"));

    // --- A draft without recipients, with an attachment.
    dan.save_draft(OutgoingMail {
        subject: format!("Draft {tok}"),
        text: "not finished".into(),
        bcc: vec![person("lena")],
        attachments: vec![OutgoingAttachment {
            name: "idea.txt".into(),
            mime: "text/plain".into(),
            data: b"an idea".to_vec(),
        }],
        ..Default::default()
    })
    .await
    .expect("save_draft");
    let drafts_id = folder_id(&dan, FolderRole::Drafts).await;
    let drafts = dan.list(&drafts_id, 10, None).await.unwrap();
    assert_eq!(subjects(&drafts), vec![format!("Draft {tok}")]);
    assert!(drafts[0].seen);
    assert!(drafts[0].to.is_empty());
    assert!(drafts[0].has_attachments);
    let draft = dan.message(&drafts_id, drafts[0].uid).await.unwrap();
    assert_eq!(draft.text, "not finished");
    assert_eq!(
        dan.attachment(&drafts_id, drafts[0].uid, &draft.attachments[0].id).await.unwrap(),
        b"an idea".to_vec()
    );
    // A draft is only saved, never sent.
    let lena = client(&srv, "lena");
    assert!(!lena
        .list("INBOX", 50, None)
        .await
        .unwrap()
        .iter()
        .any(|m| m.subject == format!("Draft {tok}")));

    // --- Archive (the folder is made on first use).
    dan.archive("INBOX", &[alpha]).await.expect("archive");
    let archive_id = folder_id(&dan, FolderRole::Archive).await;
    assert_eq!(subjects(&dan.list(&archive_id, 10, None).await.unwrap()), vec![format!("Alpha {tok}")]);

    // --- Plain move, by folder id.
    dan.move_to("INBOX", &[beta], &archive_id).await.expect("move_to");
    assert_eq!(
        subjects(&dan.list(&archive_id, 10, None).await.unwrap()),
        vec![format!("Beta {tok}"), format!("Alpha {tok}")]
    );
    assert_eq!(subjects(&dan.list("INBOX", 10, None).await.unwrap()), vec![format!("Gamma {tok}")]);

    // Moving to a folder that is not there fails cleanly and moves nothing.
    assert!(matches!(
        dan.move_to("INBOX", &[gamma], "No Such Folder").await,
        Err(MailError::NotFound(_))
    ));
    assert!(matches!(
        dan.move_to("No Such Folder", &[1], "INBOX").await,
        Err(MailError::NotFound(_))
    ));
    assert_eq!(dan.list("INBOX", 10, None).await.unwrap().len(), 1);

    // --- Trash: first into Trash, then gone for good.
    dan.trash("INBOX", &[gamma]).await.expect("trash");
    assert!(dan.list("INBOX", 10, None).await.unwrap().is_empty());
    let trash_id = folder_id(&dan, FolderRole::Trash).await;
    let in_trash = dan.list(&trash_id, 10, None).await.unwrap();
    assert_eq!(subjects(&in_trash), vec![format!("Gamma {tok}")]);

    dan.trash(&trash_id, &[in_trash[0].uid]).await.expect("delete for good");
    assert!(dan.list(&trash_id, 10, None).await.unwrap().is_empty());

    // --- The folder list shows it all, in a steady order.
    let folders = dan.folders().await.unwrap();
    let roles: Vec<FolderRole> = folders.iter().map(|f| f.role).collect();
    assert_eq!(
        roles,
        vec![
            FolderRole::Inbox,
            FolderRole::Drafts,
            FolderRole::Sent,
            FolderRole::Archive,
            FolderRole::Trash,
        ],
        "{folders:#?}"
    );
    let by_role = |r: FolderRole| folders.iter().find(|f| f.role == r).unwrap();
    assert_eq!(by_role(FolderRole::Inbox).id, "INBOX");
    assert_eq!(by_role(FolderRole::Inbox).name, "Inbox");
    assert_eq!((by_role(FolderRole::Inbox).total, by_role(FolderRole::Inbox).unread), (0, 0));
    assert_eq!(by_role(FolderRole::Sent).name, "Sent");
    assert_eq!((by_role(FolderRole::Sent).total, by_role(FolderRole::Sent).unread), (3, 0));
    assert_eq!(by_role(FolderRole::Drafts).total, 1);
    assert_eq!((by_role(FolderRole::Archive).total, by_role(FolderRole::Archive).unread), (2, 2));
    assert_eq!(by_role(FolderRole::Trash).total, 0);
    assert_eq!(by_role(FolderRole::Archive).path, vec!["Archive".to_string()]);

    // --- Missing things are NotFound, not a crash.
    assert_eq!(
        dan.list("No Such Folder", 10, None).await.unwrap_err(),
        MailError::NotFound("the folder \"No Such Folder\"".into())
    );
    assert!(matches!(dan.set_seen("No Such Folder", &[1], true).await, Err(MailError::NotFound(_))));
    assert!(matches!(dan.list("", 10, None).await, Err(MailError::Invalid(_))));
    // Flagging a uid that is gone is not an error (IMAP ignores it).
    dan.set_seen("INBOX", &[gamma], true).await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn move_and_delete_work_without_the_move_command() {
    let Some(srv) = server() else { return };
    // Same account, but pretend the server has no MOVE: copy + delete + expunge.
    let ivo = client(&srv, "ivo").with_test_options(TestOptions {
        disable_move: true,
        ..Default::default()
    });
    wipe(&ivo).await;
    let tok = token();

    for name in ["One", "Two", "Three"] {
        ivo.send(text_mail(&["ivo"], &format!("{name} {tok}"), "x")).await.unwrap();
    }
    wait_for_mail(&ivo, "INBOX", "Three", |m| m.subject.starts_with("Three")).await;
    let inbox = ivo.list("INBOX", 10, None).await.unwrap();
    let uid_of = |name: &str| inbox.iter().find(|m| m.subject.starts_with(name)).unwrap().uid;

    ivo.archive("INBOX", &[uid_of("One"), uid_of("Three")]).await.expect("archive by copy");
    let archive_id = folder_id(&ivo, FolderRole::Archive).await;
    assert_eq!(
        subjects(&ivo.list(&archive_id, 10, None).await.unwrap()),
        vec![format!("Three {tok}"), format!("One {tok}")]
    );
    // Only the moved mails left the inbox.
    assert_eq!(subjects(&ivo.list("INBOX", 10, None).await.unwrap()), vec![format!("Two {tok}")]);

    ivo.trash("INBOX", &[uid_of("Two")]).await.expect("trash by copy");
    assert!(ivo.list("INBOX", 10, None).await.unwrap().is_empty());
    let trash_id = folder_id(&ivo, FolderRole::Trash).await;
    let in_trash = ivo.list(&trash_id, 10, None).await.unwrap();
    assert_eq!(in_trash.len(), 1);
    ivo.trash(&trash_id, &[in_trash[0].uid]).await.unwrap();
    assert!(ivo.list(&trash_id, 10, None).await.unwrap().is_empty());
    assert!(matches!(
        ivo.move_to(&archive_id, &[1], "No Such Folder").await,
        Err(MailError::NotFound(_))
    ));
}

// ------------------------------------------------------------ paging etc.

#[tokio::test(flavor = "multi_thread")]
async fn paging_and_the_simple_listing_fallback() {
    let Some(srv) = server() else { return };
    let hana = client(&srv, "hana");
    wipe(&hana).await;
    let tok = token();

    for i in 1..=7 {
        hana.send(text_mail(&["hana"], &format!("Page {i} {tok}"), &format!("Text of mail number {i}.")))
            .await
            .unwrap();
    }
    // One HTML-only mail and one with a file, to compare both listing ways.
    hana.send(OutgoingMail {
        to: vec![person("hana")],
        subject: format!("Page 8 {tok}"),
        text: "Plain part of number 8.".into(),
        html: Some("<p>HTML part of number 8.</p>".into()),
        attachments: vec![OutgoingAttachment {
            name: "f.bin".into(),
            mime: "application/octet-stream".into(),
            data: vec![1, 2, 3],
        }],
        ..Default::default()
    })
    .await
    .unwrap();
    wait_for_mail(&hana, "INBOX", "Page 8", |m| m.subject.starts_with("Page 8")).await;

    let page = |n: &[u32]| n.iter().map(|i| format!("Page {i} {tok}")).collect::<Vec<_>>();

    let p1 = hana.list("INBOX", 3, None).await.unwrap();
    assert_eq!(subjects(&p1), page(&[8, 7, 6]));
    let p2 = hana.list("INBOX", 3, Some(p1[2].uid)).await.unwrap();
    assert_eq!(subjects(&p2), page(&[5, 4, 3]));
    let p3 = hana.list("INBOX", 3, Some(p2[2].uid)).await.unwrap();
    assert_eq!(subjects(&p3), page(&[2, 1]));
    assert!(hana.list("INBOX", 3, Some(p3[1].uid)).await.unwrap().is_empty());
    assert!(hana.list("INBOX", 0, None).await.unwrap().is_empty());
    assert!(hana.list("INBOX", 3, Some(1)).await.unwrap().is_empty());
    assert!(hana.list("INBOX", 3, Some(0)).await.unwrap().is_empty());
    assert_eq!(hana.list("INBOX", 500, None).await.unwrap().len(), 8);
    // A uid far above everything is the same as "from the top".
    assert_eq!(subjects(&hana.list("INBOX", 2, Some(u32::MAX)).await.unwrap()), page(&[8, 7]));

    let all = hana.list("INBOX", 50, None).await.unwrap();
    assert_eq!(all[7].preview, "Text of mail number 1.");
    assert_eq!(all[0].preview, "Plain part of number 8.");
    assert!(all[0].has_attachments);
    assert!(all[1..].iter().all(|m| !m.has_attachments));

    // The page anchor itself was deleted meanwhile: paging still works.
    let gone = p2[1].uid; // "Page 4"
    hana.trash("INBOX", &[gone]).await.unwrap();
    let after = hana.list("INBOX", 3, Some(gone)).await.unwrap();
    assert_eq!(subjects(&after), page(&[3, 2, 1]));
    let after = hana.list("INBOX", 2, Some(p2[0].uid)).await.unwrap(); // below "Page 5"
    assert_eq!(subjects(&after), page(&[3, 2]));

    // --- The fallback used when a server's BODYSTRUCTURE cannot be read.
    let simple = client(&srv, "hana").with_test_options(TestOptions {
        disable_bodystructure: true,
        ..Default::default()
    });
    let normal = hana.list("INBOX", 50, None).await.unwrap();
    let fallback = simple.list("INBOX", 50, None).await.unwrap();
    assert_eq!(fallback.len(), normal.len());
    for (f, n) in fallback.iter().zip(&normal) {
        assert_eq!(f.uid, n.uid);
        assert_eq!(f.subject, n.subject);
        assert_eq!(f.message_id, n.message_id);
        assert_eq!(f.from, n.from);
        assert_eq!(f.date, n.date);
        assert_eq!(f.size, n.size);
        assert_eq!(f.seen, n.seen);
        assert_eq!(f.has_attachments, n.has_attachments, "{}", n.subject);
    }
    // Single-part mails keep their preview; the multipart one has none.
    assert_eq!(fallback[1].preview, normal[1].preview);
    assert_eq!(fallback[1].preview, "Text of mail number 7.");
    assert_eq!(fallback[0].preview, "");
    let found = simple.search("INBOX", &format!("Page 2 {tok}"), 5).await.unwrap();
    assert_eq!(subjects(&found), page(&[2]));
}

#[tokio::test(flavor = "multi_thread")]
async fn many_calls_at_once_on_one_client() {
    let Some(srv) = server() else { return };
    let juno = client(&srv, "juno");
    wipe(&juno).await;
    let tok = token();
    for i in 1..=3 {
        juno.send(text_mail(&["juno"], &format!("Busy {i} {tok}"), &format!("body {i}")))
            .await
            .unwrap();
    }
    wait_for_mail(&juno, "INBOX", "Busy 3", |m| m.subject.starts_with("Busy 3")).await;
    let sent_id = folder_id(&juno, FolderRole::Sent).await;
    let inbox = juno.list("INBOX", 10, None).await.unwrap();
    let first = inbox[0].uid;

    // Different folders and different kinds of calls, all in flight together,
    // from separate tasks (which also proves the futures are `Send`).
    let mut tasks = Vec::new();
    for round in 0..4 {
        let c = juno.clone();
        let sent_id = sent_id.clone();
        let tok = tok.clone();
        tasks.push(tokio::spawn(async move {
            let query = format!("Busy 2 {tok}");
            let uids = [first];
            let (folders, inbox, sent, found, detail, flag) = tokio::join!(
                c.folders(),
                c.list("INBOX", 10, None),
                c.list(&sent_id, 10, None),
                c.search("INBOX", &query, 10),
                c.message("INBOX", first),
                c.set_flagged("INBOX", &uids, round % 2 == 0),
            );
            assert!(folders.unwrap().len() >= 2);
            assert_eq!(inbox.unwrap().len(), 3);
            assert_eq!(sent.unwrap().len(), 3);
            assert_eq!(found.unwrap().len(), 1);
            assert_eq!(detail.unwrap().text, "body 3");
            flag.unwrap();
        }));
    }
    for t in tasks {
        t.await.expect("task");
    }
    // Still healthy afterwards.
    assert_eq!(juno.list("INBOX", 10, None).await.unwrap().len(), 3);
}

// ------------------------------------------------------- waiting for mail

#[tokio::test(flavor = "multi_thread")]
async fn wait_for_change_wakes_up_on_new_mail_with_idle() {
    let Some(srv) = server() else { return };
    let eli = client(&srv, "eli");
    wipe(&eli).await;
    let tok = token();

    // Nothing happens: it gives up after the timeout and says "no change".
    let t = Instant::now();
    assert!(!eli.wait_for_change("INBOX", Duration::from_millis(600)).await.unwrap());
    assert!(t.elapsed() >= Duration::from_millis(500), "{:?}", t.elapsed());
    assert!(t.elapsed() < Duration::from_secs(8), "{:?}", t.elapsed());

    // New mail arrives while we wait: it returns early with "changed".
    let waiter = {
        let eli = eli.clone();
        tokio::spawn(async move {
            let t = Instant::now();
            let changed = eli.wait_for_change("INBOX", Duration::from_secs(30)).await;
            (changed, t.elapsed())
        })
    };
    tokio::time::sleep(Duration::from_millis(1200)).await;
    let sender = client(&srv, "eli");
    sender
        .send(text_mail(&["eli"], &format!("Ping {tok}"), "wake up"))
        .await
        .unwrap();
    let (changed, took) = waiter.await.unwrap();
    assert!(changed.expect("wait_for_change"), "should report the new mail");
    assert!(took >= Duration::from_millis(1000), "woke before the mail: {took:?}");
    assert!(took < Duration::from_secs(15), "did not wake early: {took:?}");
    assert_eq!(eli.list("INBOX", 10, None).await.unwrap().len(), 1);

    // Quiet again.
    assert!(!eli.wait_for_change("INBOX", Duration::from_millis(600)).await.unwrap());

    // Mail that arrives while nobody is waiting is noticed by the next wait,
    // at once.
    sender
        .send(text_mail(&["eli"], &format!("Pong {tok}"), "missed me?"))
        .await
        .unwrap();
    wait_for_mail(&eli, "INBOX", "Pong", |m| m.subject.starts_with("Pong")).await;
    let t = Instant::now();
    assert!(eli.wait_for_change("INBOX", Duration::from_secs(30)).await.unwrap());
    assert!(t.elapsed() < Duration::from_secs(5), "{:?}", t.elapsed());

    assert!(matches!(
        eli.wait_for_change("No Such Folder", Duration::from_secs(1)).await,
        Err(MailError::NotFound(_))
    ));
    // The client is still fine for normal work.
    assert_eq!(eli.list("INBOX", 10, None).await.unwrap().len(), 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn wait_for_change_works_by_polling_without_idle() {
    let Some(srv) = server() else { return };
    let gus = client(&srv, "gus").with_test_options(TestOptions {
        disable_idle: true,
        ..Default::default()
    });
    wipe(&gus).await;
    let tok = token();

    let t = Instant::now();
    assert!(!gus.wait_for_change("INBOX", Duration::from_millis(700)).await.unwrap());
    assert!(t.elapsed() >= Duration::from_millis(600));

    let waiter = {
        let gus = gus.clone();
        tokio::spawn(async move { gus.wait_for_change("INBOX", Duration::from_secs(3)).await })
    };
    tokio::time::sleep(Duration::from_millis(500)).await;
    client(&srv, "gus")
        .send(text_mail(&["gus"], &format!("Poll {tok}"), "hi"))
        .await
        .unwrap();
    // Without IDLE the change is seen at the next look, here at the end.
    assert!(waiter.await.unwrap().unwrap());

    assert!(!gus.wait_for_change("INBOX", Duration::from_millis(300)).await.unwrap());

    // Reading a mail elsewhere changes the unread count: also a change.
    let uid = gus.list("INBOX", 1, None).await.unwrap()[0].uid;
    gus.set_seen("INBOX", &[uid], true).await.unwrap();
    assert!(gus.wait_for_change("INBOX", Duration::from_secs(5)).await.unwrap());

    assert!(matches!(
        gus.wait_for_change("No Such Folder", Duration::from_secs(1)).await,
        Err(MailError::NotFound(_))
    ));
}
