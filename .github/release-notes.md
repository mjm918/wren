## New in 0.4.2

- **The icons in the sidebar** have the same blue as the main buttons.
- **Signing out** could leave the chats of the old account in the list, when
  the list was just being filled. Now it stays empty.
- **Two people who open the same new room at the same moment** always end up
  in one room. In rare cases each got a room of their own.
- **Tasks, events and docs you saved a moment ago** are always there when the
  list is loaded again right after.

## New in 0.4.1

Fixes for search:

- **Jump to a message you just sent.** When you sent a message and left the
  chat at once, search could find it but said "This message is gone". Now it
  opens it.
- **Edited messages.** In rare cases search kept the words from before an
  edit. Now the newest edit by the writer always counts.
- **Less work in the background.** In chats with very many messages your
  computer has no key for, Wren read the same old pages again every hour.
  When that brings nothing, it now waits longer each time, up to a day.
- **Late keys.** When many keys come at once, Wren reads only the pages they
  are for, not every page that misses one.
- **The Smart search download** no longer starts over again and again when a
  server, or a Wi-Fi with a sign-in page, sends something else than the file.
  It keeps what it has, waits, and goes on.

The list behind search stays as it is: nothing is built again.

## New in 0.4.0

- **Smooth shared screens.** A Mac that shows a whole screen now sends 60
  pictures a second, up from 15. Between two fast screens (120 Hz) it goes up
  to 120 by itself. The Mac's video chip does the work, and the screen stays
  encrypted end to end like everything else in a call.
- **In the browser too.** A guest who joined from a link gets the same smooth
  and sharp screen, and a guest's own shared screen goes up to 60.
- The fast way is used when every device in the call can show it. With
  someone on an older Wren in the call, the screen goes out the old way.
- A single shared window, and a screen shown from Windows or Linux, go out as
  before.

**Running your own server?** Update it first (`git pull`, then
`docker compose up -d --build`). Until then a guest in the browser makes
shared screens go out the old way.

## New in 0.3.1

- **Ask AI** in the search window reads the chat lines around what it found
  again, also when you picked a person or a time. The boxes choose what is
  found; the few lines around it come along, so the AI sees the question an
  answer belongs to. In 0.3.0 it only saw lines that matched the boxes, and
  its answers could miss that.

## New in 0.3.0

- **Search.** Press ⌘K and type. Wren finds every message and doc you can
  read and opens it at the right place. Or ask a whole question, and AI
  answers from what was found and shows what it used. The list behind it is
  built on your own computer and locked there. Smart search (find by meaning,
  across languages) is a switch in Settings: one 479 MB download.
- **Meetings.** Plan a meeting for later: it goes into your calendar, and the
  invitation says when, in which time zone and how to join. Several people can
  share a screen at once, and you can make any one large. Record a meeting.
  Chat, write a doc or draw a mind map inside the call. A teammate can ask to
  control your screen. The meeting stays in a small window while you work
  elsewhere.
- **Mind maps** in Docs: topics, notes, shapes, arrows and a pen.
- **AI.** Pick OpenAI, Claude, Gemini or your own, and paste a key. One person
  adds the key and the whole team can use it.
- **Faster.** Screens open at once, without things sliding in.
- **Email is gone.** Wren has six parts now. The first start of this version
  removes the mail accounts and mail passwords that Wren had saved. A person's
  "Mail" button opens your computer's own mail app.
- A new icon, and a warning in Settings when you have no recovery key yet.

**Running your own server?** Update it first (`git pull`, then
`docker compose up -d --build`): guests in a meeting get the chat and the
bigger screens from it. Run `./setup.sh` once more: it turns on a backup
every night and asks where the backups should go. `./restore.sh` brings one
back. More in `server/README.md`.

## Which file do I need?

| Your computer | Download |
| --- | --- |
| Mac | `Wren-…dmg` |
| Windows | `Wren-…-windows-x64-setup.exe` (or the `.zip` to run without installing) |
| Linux, Intel/AMD | `Wren-…-linux-x64.AppImage`, `.deb` (Ubuntu, Debian) or `.tar.gz` |
| Linux, ARM | `Wren-…-linux-arm64.AppImage`, `.deb` or `.tar.gz` |

The `-mac.zip` file is the same Mac app, for people who prefer a zip.

Wren updates itself: the Mac app, the Windows installer copy and the Linux
AppImage download each new version and ask you to restart. The `.deb`,
`.tar.gz` and Windows `.zip` copies show a link here instead.
`wren-update.json` is what they read: the version, and each file's SHA-256,
signed with the Wren key.

**Coming from 0.2.0 or older on a Mac?** Download the `.dmg` by hand this once
and drag Wren over the old one. The app has a new certificate, so the old copy
cannot fetch it by itself. macOS asks once more for the microphone, the camera
and Wren's saved keys. After that, updates work by themselves again.

The first time you open it:

- **Mac:** nothing special. Wren is signed with an Apple certificate and
  checked by Apple.
- **Windows:** Wren has no paid Windows certificate, so Windows asks. On the
  blue "Windows protected your PC" box, click **More info**, then
  **Run anyway**.
- **Linux (AppImage):** make the file runnable first:
  `chmod +x Wren-*.AppImage`
