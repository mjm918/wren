# Your team's Wren server

Wren has no company server. Each team runs its own. It costs only what the
computer costs you (a small cloud machine, or a spare computer in the office).

The server never sees your messages, files, tasks or docs. They are locked on
your devices before they leave. The server only stores and passes on the
locked data.

## What you need

- A computer that is always on, with Docker. 2 GB of memory is enough for a small team.
- A web address for it, like `team.example.com`, pointing at that computer.
- These ports open: 80 and 443 (TCP), 443 (UDP), 7881 (TCP), 50100 to 50200 (UDP).

## Set it up (about 10 minutes)

```sh
./setup.sh team.example.com you@example.com
docker compose up -d
```

1. Open `https://team.example.com/auth/v1/` and sign in with your email.
   The first password is in `config/secrets.env`.
2. Add a passkey for yourself (Account, then MFA).
3. Add your teammates under Users.
4. Everyone opens the Wren app and types `team.example.com`.

## What runs

| Part | What it does |
| --- | --- |
| `proxy` (Caddy) | Gets the HTTPS certificate by itself. Sends requests to the right part. |
| `homeserver` (Tuwunel) | Chats, files, rooms. Stores only locked data. |
| `signin` (Rauthy) | Accounts, passkeys, groups and roles. |
| `calls` (LiveKit) | Carries the sound and video of meetings. |
| `guests` (Wren) | Guest links: the page people without Wren join a meeting from. |

All five are open source. Four of them are written in Rust. `guests` is built
from this folder the first time you start the server, which takes a few minutes.

## Guest links

In a meeting, **Invite**, then **Copy guest link** gives a link you can send to
anyone. They open it in a browser, type a name and ask to join. Nobody gets in
until someone of the team in that meeting clicks **Let in**.

- Guests get into that one meeting only. They have no account and see no chats,
  files or tasks.
- The call stays encrypted end to end. The part of the link after `#` opens the
  call's key, and browsers do not send that part to the server. So treat the
  link like a key: send it only to the people you invite.
- Guests run a page that comes from your server, so they trust your server for
  that page. Teammates use the app, which does not.
- Turn the link off under **Invite**. Guests already in the call stay; take
  one out under **People**, next to the AI notes. Copy the link again after
  that and you get a new one, so a link that got around stays off for good.
- If `guests` is started again during a call, the guests have to ask again.

## Already running a web server on this computer?

If ports 80 and 443 already belong to a web server (Caddy, nginx, Traefik),
skip Wren's own proxy and let yours send the requests on.

1. Run `./setup.sh` as above.
2. Next to `compose.yml`, make `compose.override.yml`. Docker reads it by
   itself. Change `my-proxy-network` to the Docker network your web server
   is on (`docker network ls`):

   ```yaml
   services:
     proxy:
       profiles: ["own-proxy"]   # Wren's own proxy no longer starts
     calls:
       networks: [default, web]
     guests:
       networks: [default, web]
     homeserver:
       networks: [default, web]
   networks:
     web:
       name: my-proxy-network
       external: true
   ```

3. `docker compose up -d`
4. Put your web server on `wren_edge`, the sign-in server's own network.
   Don't put anything else on it: the sign-in server believes the visitor
   address that comes from there. In your web server's compose file:

   ```yaml
   services:
     caddy:                # your web server
       networks: [default, wren_edge]
   networks:
     wren_edge:
       external: true
   ```

   Or once, by hand: `docker network connect wren_edge <web server container>`.
   That is lost when the container is made again.
5. Send your team address to the four parts. For Caddy:

   ```
   team.example.com {
   	handle /auth/* {
   		reverse_proxy wren-signin-1:8080
   	}
   	handle /auth/v1/theme/*/* {
   		rewrite * /meet/signin/wren.css
   		reverse_proxy wren-guests-1:8020
   	}
   	handle /auth/v1/theme/rauthy/* {
   		rewrite * /meet/signin/account.css
   		reverse_proxy wren-guests-1:8020
   	}
   	handle /auth/v1/assets/rauthy_*.svg {
   		rewrite * /meet/signin/logo.svg
   		reverse_proxy wren-guests-1:8020
   	}
   	handle_path /livekit/* {
   		reverse_proxy wren-calls-1:7880
   	}
   	handle /meet/* {
   		reverse_proxy wren-guests-1:8020
   	}
   	@chat path /_matrix/* /_tuwunel/* /.well-known/matrix/*
   	handle @chat {
   		reverse_proxy wren-homeserver-1:8008
   	}
   }
   ```

   The three rules with `/meet/signin/` in them give the sign-in pages Wren's
   look. Without them everything works, but the pages look like Rauthy's own.

   Other web servers need the same rules. `/livekit/` has to be cut off the
   path before it reaches the call server, and WebSockets must pass. Requests
   to `/meet/` can take 25 seconds to answer, so don't cut them off sooner.
   Pass on the visitor's address in `X-Forwarded-For` (Caddy does this by
   itself), so one visitor cannot take all the places at the door.

Calls still need ports 7881 (TCP) and 50100 to 50200 (UDP) open on the
computer itself.

## The look of the sign-in pages

The sign-in server is Rauthy, and its pages are Rauthy's. The web server in
front swaps two things on the way: the stylesheet and the logo. Both are in
`guests/web`: `src/signin/wren.css` and `public/signin/logo.svg`.

- Your own logo on the sign-in page: in the admin page, open Clients, `wren`,
  Branding. The colours there do nothing, because Wren's stylesheet is used.
- After a new Rauthy version, look at the pages once. A part that Rauthy renamed
  falls back to Rauthy's shape, in Wren's colours.
- A browser that knew the old look keeps it until the page is loaded fresh
  (Shift and the reload button).

## Sending email from the sign-in server

Invites and password resets need a mail server. Fill in the `[email]` part of
`config/rauthy.toml`, then run `docker compose restart signin`.

Without it, you can still add people by hand and set their first password in
the admin page.

## Back up and restore

One command backs up everything on the server. One command brings it all back
on a new computer. Nobody has to do anything on their own computer: people
open Wren again and carry on.

### What is saved

- Everything your team made: chats, files, docs, mind maps, tasks, the
  calendar, contacts, meetings and recordings.
- Accounts, passkeys, groups and roles.
- The HTTPS certificate.
- The server's settings and secrets: `config/`, `.env` and, if you made one,
  `compose.override.yml`. Without `config/` the server cannot read its own data.

The call server and the guest links keep nothing, so there is nothing to save
there. If you changed other files in this folder, keep your own copy of them.

Every backup is locked with the **backup password** before it is written.
What your team made was already locked on their devices, so the backup holds
it locked twice.

### The backup password

`./setup.sh` shows it once, like this:

```
  Backup password:   ABCD-EFGH-JKLM-NPQR-STUV-WXYZ
```

Write it down and keep it somewhere that is **not the server**: a password
manager, or paper in a safe place. If the server dies, this password and the
backup are all you have. Without the password nobody can open the backups,
not even you.

While the server lives, the password is also in `config/backup-password`.
Only the owner of that file can read it. The nightly backup reads it there.

### Back up now

```sh
./backup.sh
```

- First everything new is copied while the server stays on. Then the server
  is off for a few seconds, so that the copy is of one single moment and not
  half of one and half of the next. On our test server that was 2 to 3
  seconds, also right after 360 MB of new files, and up to 5 seconds when
  the computer was very busy. The apps reconnect by themselves.
- Only what changed since the last backup is stored, so a backup is quick
  and small.
- One backup is kept for each of the last 7 days (the last one made that
  day), and one for each of the last 4 weeks. Older ones are removed. To
  keep more, put `WREN_BACKUP_KEEP_DAILY=14` or `WREN_BACKUP_KEEP_WEEKLY=8`
  in `config/backup.env`.

### Every night

`./setup.sh` turns on a backup every night at 03:30 (a systemd timer named
`wren-backup`). That needs root: if you are not root, it shows the one
command to run with `sudo`. Is your server older than this? Run `./setup.sh`
again: it changes nothing else. For another time of night:
`sudo ./backup.sh schedule 02:00`. On a computer without systemd, it shows a
line to put in cron.

See how it is going:

```sh
./backup.sh status
```

```
Backups go to:      /var/backups/wren
Last good backup:   2026-12-23 03:31  (5 hours ago, id 08847d0c, 382.3 MB)
Backups kept:       9  (96.3 MB in all)
Nightly backup:     on, next run Thu 2026-12-24 03:30:00 UTC
```

It ends with an error when the last good backup is older than 36 hours, or
when the last run failed. So you can let whatever watches your servers run it.
Nothing tells you by itself when a backup fails: look at this now and then.

### Where the backups go

You choose. `./setup.sh` asks once:

```
Where should the backups go?

  1  This server, in the folder /var/backups/wren
  2  Another computer, over ssh
  3  A disk, or another folder on this server

Type 1, 2 or 3 and press Enter. Enter alone means 1, this server:
```

Change it any time. This asks the same question, and makes a backup at the
new place right away:

```sh
./backup.sh choose
```

**This server** is the usual answer, and what you get if you just press
Enter. That saves you from a bad update or a deleted volume. It does **not**
save you from a dead disk, a stolen computer or a closed cloud account: then
the backups are gone together with the server. So think about sending them
somewhere else. A second computer or a spare disk is enough. It costs nothing.

`./backup.sh to <place>` does the same as `choose` without questions. The
examples below use it.

**A second computer, over ssh.** Any computer the server can reach with ssh
will do: an old PC, a Raspberry Pi, a NAS.

1. On that computer, make a user for the backups, say `backup`.
2. On the server:

   ```sh
   ./backup.sh to sftp:backup@192.168.1.20:wren-backups
   ```

   The first time, it shows one line that starts with `ssh-ed25519`. On the
   other computer, add that line to the file `~/.ssh/authorized_keys` of the
   `backup` user.
3. Run the same command again. The first backup goes over now, and every
   night's backup after it.

**An external disk.** Plug it into the server and mount it, say at
`/mnt/backup-disk`. Put it in `/etc/fstab`, so that it is there again after a
restart. Then:

```sh
./backup.sh to /mnt/backup-disk/wren
```

If the disk is not there one night, the backup fails and `status` says so.
It never writes to the server's own disk instead.

**Storage you already have.** The backups are made by
[restic](https://restic.net), so every place restic can write to works, like
S3-compatible storage: `./backup.sh to s3:https://host/bucket/wren`, with
`AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` in `config/backup.env`. We
have not tested these.

The backups you made before stay where they were. New ones go to the new place.

### Restore on a new server

1. Install Docker on the new computer and get Wren:
   `git clone https://github.com/mjm918/wren.git && cd wren/server`.
   Do not run `./setup.sh`.
2. Say where the backups are:

   ```sh
   ./restore.sh sftp:backup@192.168.1.20:wren-backups
   ```

   or `./restore.sh /mnt/backup-disk/wren` for a disk.

   - It asks for the backup password.
   - Over ssh, a new computer gets a new key. It shows the line for
     `authorized_keys` as above. Add it and run the command again.
   - It shows what it is going to put on this computer and waits until you
     type `restore`.
3. Point your team address (DNS) at the new computer and open the same ports
   as before.
4. People open Wren. They are still signed in. There is nothing to do on
   their computers.

From then on the new server backs up to the place it was restored from.
`restore.sh` turns the nightly backup on again too, and says so if it needs
`sudo` for that.

It brings back the newest backup. For an older one: `./backup.sh list` shows
them, and `./restore.sh --at <id>` takes that one.

The same command works on the server itself, to go back after a bad day:
`./restore.sh`. It replaces what is on the server. The `config/` that was
there is kept next to it as `config.before-restore-<date>`.

### Check that a backup is good

- Every night after the backup, it is checked, and one seventh of everything
  stored is read back. So in a week all of it is read once. If something is
  wrong, the run fails and `./backup.sh status` says so.
- `./backup.sh check` reads everything back right now.
- The real proof is a restore. `./test-backup.sh` does a whole one on your
  own computer: it starts a small test server, puts a message, a file and an
  account in it, backs it up, destroys the server, restores it, and compares
  every file byte for byte. It takes a few minutes and never touches a real
  server.
- To try your own backup: on a spare computer, do the steps of "Restore on a
  new server" with `./restore.sh --no-start <place>`. Everything is put
  back, but the server is not started.

Anything else restic can do with your backups: `./backup.sh restic <command>`.

### What no backup can fix

- **A person who loses every device and their recovery key loses their old
  messages.** The server only ever holds locked data, and so does the backup.
  The key is with the person. Wren's Settings warn when someone has no
  recovery key yet.
- **A restore brings the server back to the moment of the last backup.**
  What happened after it is gone from the server. With a backup every night,
  that is at most one day.

## Update

```sh
git pull
docker compose pull
docker compose up -d --build
```

Does your server use your own web server instead of Wren's proxy, and is it
older than guest links? Then also add the `guests` and `/meet/*` lines from
[the part above](#already-running-a-web-server-on-this-computer) once.

## Try it on your own computer first

```sh
./local-up.sh        # start everything on localhost, with test secrets
./local-up.sh down   # stop
./local-up.sh wipe   # stop and delete the test data
```

Then type `http://localhost:8009` as the team address in the app.
The test admin sign-in is in `.local/secrets.env`.
Mail the sign-in server sends shows up at `http://localhost:1080`.

There is no proxy on localhost, so to try guest links there, tell the app where
they are: `flutter run -d macos --dart-define=WREN_GUEST_URL=http://localhost:8020/meet`.

`compose.dev.yml` is a smaller one with only the chat server, used by the
automated tests.
