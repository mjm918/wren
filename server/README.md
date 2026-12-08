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

All four are open source. Three of them are written in Rust.

## Sending email from the sign-in server

Invites and password resets need a mail server. Fill in the `[email]` part of
`config/rauthy.toml`, then run `docker compose restart signin`.

Without it, you can still add people by hand and set their first password in
the admin page.

## Back up

Everything lives in two Docker volumes: `wren_homeserver` and `wren_signin`,
plus the `config/` folder. Copy all three somewhere safe on a schedule.
If you lose `config/`, the server cannot read its own data.

## Update

```sh
docker compose pull
docker compose up -d
```

## Try it on your own computer first

```sh
./local-up.sh        # start everything on localhost, with test secrets
./local-up.sh down   # stop
./local-up.sh wipe   # stop and delete the test data
```

Then type `http://localhost:8009` as the team address in the app.
The test admin sign-in is in `.local/secrets.env`.
Mail the sign-in server sends shows up at `http://localhost:1080`.

`compose.dev.yml` is a smaller one with only the chat server, used by the
automated tests.
