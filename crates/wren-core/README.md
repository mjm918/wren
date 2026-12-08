# wren-core

The Matrix core of Wren. One Rust type, `WrenCore`, does everything the app
needs from the server: sign-in, room list, timelines, files, app data stored
as custom events, key recovery and device checks.

Built on `matrix-sdk` 0.20 and `matrix-sdk-ui` 0.20. Uses rustls and the
bundled SQLite. Nothing from the Matrix SDK shows in the public API: all
public types are plain data (strings, numbers, lists), ready for an FFI
bridge.

## Use

```rust
use futures::StreamExt;
use wren_core::{CoreConfig, WrenCore};

let core = WrenCore::new(CoreConfig {
    data_dir: "/path/to/app/data".into(),
    device_name: "Wren on my Mac".into(),
})?;

if core.restore().await?.is_none() {
    core.login_password("https://chat.example.org", "ana", "secret").await?;
}

let mut rooms = core.watch_rooms();
while let Some(list) = rooms.next().await {
    println!("{} rooms", list.len());
}
```

- `WrenCore` is cheap to clone and safe to share between tasks.
- Streams named `watch_*` that return a list give the whole list on every
  change, and the first one right away.
- Call `shutdown()` before the app quits.

## What is on disk

Inside `data_dir`:

- `session.json`: the saved session (tokens and the database secret), mode
  0600. Swap it for the system keychain by passing your own `SecretStore` to
  `WrenCore::with_secret_store`.
- `store/<id>/`: the encrypted SQLite databases of the current sign-in.
- `media/`: files fetched with `download_media` (decrypted).

`logout()` deletes all three.

## Shared rooms and calls

- `open_shared_room("general", "General", None)` gives the room everybody on
  the server finds under `#general:<server>`: it joins it, or makes it when
  it is not there yet (encrypted, anyone on the server may join).
- `call_ticket(room_id)` gives the address of the call (LiveKit) server and a
  token for the call of that room. The server must have calls set up, else
  the error is `WrenError::CallsNotSetUp`.

## App data

Everything Wren adds on top of Matrix lives under one namespace, the constant
`NS` (`app.wren`). Change it there and nowhere else. `send_app_event`,
`load_app_events` and `watch_app_events` only take types inside it. These
events are encrypted like messages and never show up in `watch_timeline`.

## Tests

The integration tests need a local Tuwunel server:

```sh
docker compose -f ../../server/compose.dev.yml up -d
cargo test
```

One test (call tickets) also needs the full local stack with LiveKit:

```sh
../../server/local-up.sh
```

Settings (all optional):

- `WREN_TEST_HOMESERVER`, default `http://127.0.0.1:8008`
- `WREN_TEST_REG_TOKEN`, default `wren-dev-token`
- `WREN_TEST_CALL_HOMESERVER`, default `http://localhost:8009`
- `WREN_TEST_CALL_REG_TOKEN`, default: `REGISTRATION_TOKEN` read from
  `../../server/.local/secrets.env`
- `WREN_TEST_LOG`, a log filter such as `warn,wren_core=trace`; the log of a
  failing test is printed with it

Every test makes its own random users (`wren_<tag>_<random>`), so runs do not
get in each other's way.
