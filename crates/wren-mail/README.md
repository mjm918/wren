# wren-mail

The mail engine for Wren: read mail over IMAP, send over SMTP. Pure Rust,
async (tokio), TLS by rustls with Mozilla's root list (no OpenSSL).

It is a standalone crate (not in a workspace). The Flutter bridge is written
on top of it; everything public is an owned, plain type so it bridges easily.

## What it does

- `guess_settings(email)`: server settings for well-known providers, offline.
- `discover_settings(email)`: looks them up online (the domain's own
  autoconfig, then Thunderbird's public list). Only the domain is sent.
- `MailClient`:
  - `check`: can we sign in to both IMAP and SMTP?
  - `folders`: all folders with their role (Inbox, Sent, Drafts, ...), unread
    and total counts.
  - `list`, `search`, `message`, `attachment`: read mail. Nothing here marks
    a mail as read.
  - `set_seen`, `set_flagged`, `set_answered`, `move_to`, `archive`, `trash`.
  - `send` (also keeps a copy in Sent), `save_draft`.
  - `wait_for_change`: waits for new mail (IMAP IDLE, or polling).
- `thread_messages(items)`: groups listed mails into conversations.
- `MailError::user_message()`: a plain line to show to the user.

Sign-in is by password or by OAuth token (SASL XOAUTH2). Getting the token is
the app's job. Passwords and tokens never appear in `Debug` output or errors.

## Build

```sh
cargo build -j 4
```

## Tests

```sh
cargo test -j 4
```

There are three sets:

1. Unit tests in `src/` (no network).
2. `tests/fake_server.rs`: sign-in paths played against a tiny fake IMAP
   server inside the test (no Docker).
3. `tests/greenmail.rs`: end to end against a real local mail server,
   [GreenMail](https://greenmail-mail-test.github.io/greenmail/) in Docker.
   If the server is not running, each of these tests prints a line starting
   with `SKIPPED` and passes.

Start the test server (image from Docker Hub):

```sh
docker run -d --name wren-mail-test \
  -p 127.0.0.1:3025:3025 -p 127.0.0.1:3143:3143 \
  -p 127.0.0.1:3465:3465 -p 127.0.0.1:3993:3993 \
  -e GREENMAIL_OPTS='-Dgreenmail.setup.test.all -Dgreenmail.hostname=0.0.0.0 -Dgreenmail.users=aina:pw-aina@example.test,ben:pw-ben@example.test,cleo:pw-cleo@example.test,dan:pw-dan@example.test,eli:pw-eli@example.test,fay:pw-fay@example.test,gus:pw-gus@example.test,hana:pw-hana@example.test,ivo:pw-ivo@example.test,juno:pw-juno@example.test,kai:pw-kai@example.test,lena:pw-lena@example.test -Dgreenmail.verbose' \
  greenmail/standalone:2.1.17
```

Stop it with `docker rm -f wren-mail-test`. Mail lives in memory only, and
each test empties its own accounts first, so runs can be repeated.

The accounts are made up (`aina@example.test` with password `pw-aina`, and so
on). The tests never talk to a real provider.

Where the tests look for the server (change with environment variables):

| Variable | Default |
| --- | --- |
| `WREN_MAIL_TEST_HOST` | `127.0.0.1` |
| `WREN_MAIL_TEST_IMAP_PORT` | `3143` |
| `WREN_MAIL_TEST_SMTP_PORT` | `3025` |
| `WREN_MAIL_TEST_IMAPS_PORT` | `3993` |
| `WREN_MAIL_TEST_SMTPS_PORT` | `3465` |

The test server's certificate is self-signed. The tests accept it through
`TestOptions { danger_accept_invalid_certs: true, .. }`, a hidden, test-only
switch that is off by default. Do not use it in the app.
