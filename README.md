<p align="center">
  <img src="app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png" width="128" height="128" alt="The Wren app icon: a white bird on a dark grey tile">
</p>

<h1 align="center">Wren</h1>

<p align="center">
  <b>Chat, meetings, docs, calendar and tasks in one app.</b><br>
  End-to-end encrypted, on a server your team owns. Free and open source.
</p>

<p align="center">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-2f6fde"></a>
  <img alt="macOS, Windows and Linux" src="https://img.shields.io/badge/desktop-macOS%20%7C%20Windows%20%7C%20Linux-555">
  <img alt="Made with Rust and Flutter" src="https://img.shields.io/badge/made%20with-Rust%20%2B%20Flutter-c2410c">
</p>

<p align="center">
  <a href="https://github.com/mjm918/wren/releases/latest"><b>Download for Mac, Windows and Linux</b></a>
</p>

<p align="center">
  <img src="docs/screenshots/messenger.png" width="900" alt="Wren Messenger: a team chat with an AI catch-up of the last 14 messages, and the Ask AI panel open on the right">
</p>

## Why Wren

Most team apps keep your company's conversations on their servers and charge
you for every person. Wren does neither.

- **One app for the work day.** Messenger, Meetings, Calendar, Docs, Contacts
  and Tasks live in one window, with one search and one list of people.
- **Your server, your data.** Your team runs a small server with Docker. It
  only ever holds locked data it can't read. There is no Wren company in the
  middle.
- **Encrypted end to end.** Chats, calls, files, docs, tasks and calendars are
  locked on your device before they leave it.
- **AI that waits to be asked.** Run a model on your own computer so nothing
  leaves it, or pick a service such as OpenAI, Claude or Gemini and paste a key.
  One person adds the key and the whole team can use it. AI only reads what you
  point it at.
- **Free for good.** MIT licence. No seats, no plans, no limits.

## A quick tour

### Messenger

Chats, groups, files and voice messages. Catch up on a busy chat in three
lines, read a message in your own language, or turn what was agreed into tasks.

### Meetings

Encrypted voice and video calls with live captions. AI writes the notes and
finds the action items, and one click puts them in Tasks. People without Wren
can join from a browser with a guest link, once someone in the meeting lets them
in.

- **Work on it together.** Chat, write a doc or draw a mind map without leaving
  the call.
- **Plan ahead.** Pick a day and a time, and the meeting goes into your
  calendar by itself. The invitation you copy says when it is, in which time
  zone, and how to join.
- **Share more than one screen.** Several people can show theirs at the same
  time, and you can make any one of them large. A teammate can ask to control
  your screen, and you say yes first.
- **Record.** The Mac of the person who presses Record makes the video, locks it
  and saves it on your team's server. The server can't watch it. Everybody in
  the meeting sees that it is being recorded.
- **Keep working.** Open Messenger or Tasks and the meeting stays with you in a
  small window you can move, resize or hide.

<p align="center"><img src="docs/screenshots/meetings.png" width="900" alt="A Wren video call with four people, live captions at the bottom and AI notes with action items on the right"></p>

### Docs

Write together in real time and see where everyone's cursor is. Leave
comments, ask AI to shorten or fix a paragraph, or listen to the doc. Mind maps
live here too: topics, notes, shapes, arrows and a pen on an endless page.

<p align="center"><img src="docs/screenshots/docs.png" width="900" alt="A Wren doc with Mei's and Ravi's cursors in the text, a comment thread on the right and the AI writing menu open"></p>

### Tasks

Lists, boards, steps and due dates. Wren spots to-dos in your chats and
meetings and asks before it adds them.

<p align="center"><img src="docs/screenshots/tasks.png" width="900" alt="A Wren task board in dark mode with Today, This week and Later columns, and two suggested tasks found in chats and meetings"></p>

### Calendar and Contacts

A team calendar, your own calendars, and calendars shared with a few people.
Contacts holds your team and your guests.

### Search

Press ⌘K and type. Wren finds every message and doc you can read and opens it
at the right place. Or ask a whole question: AI answers from what was found and
shows the messages and docs it used.

The list that makes this fast is built on your own computer and locked there.
The server never sees it. Want "price list" to also find "pricing page", even
across languages? Turn on Smart search in Settings: one 479 MB download, and
it runs on your computer.

## Who can see what

<p align="center"><img src="docs/screenshots/sharing.png" width="700" alt="The Share window: only the people added can see this list"></p>

- A new task list, calendar or doc is private. Share it with a few people, or
  with the whole team. Each one is encrypted only for the people it is shared
  with: not for the server, not for the rest of the team.
- When you stop sharing with someone, Wren deletes it from their computer and
  the server stops giving it to them. Copies they made themselves, like a
  screenshot, can't be taken back.
- Deleted means deleted. When something is deleted or taken off "Everyone in
  the team", each person's Wren deletes the copies it sent.
- In a doc you see who else is there and where their cursor is. Cursors go
  straight to their devices, encrypted, and are never stored.
- Keys and your sign-in are locked with your system keychain (macOS Keychain,
  Windows Credential Manager or the Linux keyring).
- An AI key for the team is sent to each teammate's Wren, encrypted. So when
  someone leaves the team, make a new key.
- While live captions are on, what people say goes to ElevenLabs to become
  text. Everybody in the meeting can see that captions are on. Without a voice
  key, nothing is sent.
- In a meeting, guests can read the chat. They can't open the team's docs and
  mind maps, or control a screen.

## Try it

Wren is new (version 0.1). The main features are tested against a real
server, but expect rough edges. Bug reports help a lot.

### Download

Get the newest build from the
[latest release](https://github.com/mjm918/wren/releases/latest). A new one
comes out every time the code changes.

| Your computer | File |
| --- | --- |
| Mac | `Wren-…dmg` |
| Windows | `Wren-…-windows-x64-setup.exe` |
| Linux | `Wren-…-linux-x64.AppImage`, or `.deb` for Ubuntu and Debian (`arm64` files for ARM) |

The first time you open it:

- **Mac:** nothing special. Wren is signed with an Apple certificate and
  checked by Apple.
- **Windows:** Wren has no paid Windows certificate, so Windows asks. On the
  blue "Windows protected your PC" box, click **More info**, then
  **Run anyway**.
- **Linux (AppImage):** make the file runnable first:
  `chmod +x Wren-*.AppImage`

Wren updates itself. Every few hours it looks for a new version, downloads it
in the background and checks it is signed by the Wren builds. Then
**Restart to update** shows in the sidebar. This works for the Mac app, the
Windows installer and the Linux AppImage. The `.deb`, `.tar.gz` and Windows
`.zip` copies show a link to the download page instead. To turn off the
downloads, open Settings, then Updates.

### Build it yourself

You need [Flutter](https://docs.flutter.dev/get-started/install) 3.41 and
[Rust](https://rustup.rs). For a server you also need Docker.

**Just look around (1 minute, no server):**

```sh
git clone https://github.com/mjm918/wren.git
cd wren/app
flutter run -d macos --dart-define=WREN_DEMO=true   # or -d windows, -d linux
```

**Run it for real on your computer:**

```sh
cd wren/server && ./local-up.sh    # chat, sign-in and call servers on this computer
cd ../app && flutter run -d macos
```


## Run your team's server

Each team runs its own small server. It only ever stores locked data, so it
can't read your messages, files or docs. Setting it up takes about 10 minutes.

**You need:**

- A Linux computer that is always on, with [Docker](https://docs.docker.com/engine/install/).
  A small cloud machine with 2 GB of memory is enough for a small team.
- A web address for it, like `team.example.com`, pointing at that computer
  (a DNS "A" record).
- These ports open: 80 and 443 (TCP), 443 (UDP), 7881 (TCP), and 50100 to
  50200 (UDP) for calls.

**Install it:**

```sh
git clone https://github.com/mjm918/wren.git
cd wren/server
./setup.sh team.example.com you@example.com   # makes the config and secrets, once
docker compose up -d                          # starts everything
```

**Then:**

1. Open `https://team.example.com/auth/v1/` and sign in with the email you
   gave. The first password is in `config/secrets.env`.
2. Add a passkey for yourself (Account, then MFA).
3. Add your teammates under Users.
4. Everyone opens the Wren app and types `team.example.com`.

The server gets its HTTPS certificate by itself. To update it later:
`docker compose pull && docker compose up -d`.

`setup.sh` also turns on a back-up every night and asks where it should go.
`./restore.sh` brings one back.

Already running a web server on ports 80 and 443? Back-ups, email for
invites, and more are in [server/README.md](server/README.md).

## How it is made

| Folder | What is in it |
| --- | --- |
| `app/` | The desktop app, in Flutter. |
| `crates/wren-core` | Chat, rooms and encryption, on [matrix-rust-sdk](https://github.com/matrix-org/matrix-rust-sdk). |
| `crates/wren-docs` | Live editing together, on the [Loro](https://loro.dev) CRDT. |
| `crates/wren-vault` | The keychain-locked store for keys and the chat sign-in. |
| `crates/wren-ai` | AI and voice. |
| `crates/wren-index` | Search: one locked file on your computer, with [SQLCipher](https://www.zetetic.net/sqlcipher/), SQLite's FTS5 and [sqlite-vec](https://github.com/asg017/sqlite-vec). |
| `server/` | The team server in Docker: [Tuwunel](https://github.com/matrix-construct/tuwunel), [Rauthy](https://github.com/sebadob/rauthy), [LiveKit](https://livekit.io) and [Caddy](https://caddyserver.com). |

Wren speaks the open [Matrix](https://matrix.org) protocol under the hood.

**Tests:** `flutter test` in `app/`, and `cargo test` in each folder of
`crates/`. The tests that run against a real server are in
`app/integration_test/`.

**Installers:** every push to `main` builds the Mac, Windows and Linux
installers on GitHub and puts them on a new release
(`.github/workflows/release.yml`). To build one on your own computer:
`scripts/package-macos.sh`, `scripts/package-linux.sh` or
`scripts/package-windows.ps1`.

## Help make it better

Issues and pull requests are welcome. Good places to start:

- Try it on Windows or Linux and tell us what breaks.
- Write a guide for running the server on your favourite cloud.
- Fix something in the [issues](https://github.com/mjm918/wren/issues).

## Licence

MIT. See [LICENSE](LICENSE).
