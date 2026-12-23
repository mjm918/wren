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

   Other web servers need the same rules. `/livekit/` has to be cut off the
   path before it reaches the call server, and WebSockets must pass. Requests
   to `/meet/` can take 25 seconds to answer, so don't cut them off sooner.
   Pass on the visitor's address in `X-Forwarded-For` (Caddy does this by
   itself), so one visitor cannot take all the places at the door.

Calls still need ports 7881 (TCP) and 50100 to 50200 (UDP) open on the
computer itself.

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
