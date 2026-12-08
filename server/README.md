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
5. Send your team address to the three parts. For Caddy:

   ```
   team.example.com {
   	handle /auth/* {
   		reverse_proxy wren-signin-1:8080
   	}
   	handle_path /livekit/* {
   		reverse_proxy wren-calls-1:7880
   	}
   	@chat path /_matrix/* /_tuwunel/* /.well-known/matrix/*
   	handle @chat {
   		reverse_proxy wren-homeserver-1:8008
   	}
   }
   ```

   Other web servers need the same four rules. `/livekit/` has to be cut off
   the path before it reaches the call server, and WebSockets must pass.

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
