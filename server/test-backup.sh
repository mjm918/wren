#!/usr/bin/env bash
# Proves that a backup can really be brought back.
#
# It starts a small test server, puts real data in it (a person, a room, a
# message, a file, a locked copy of chat keys, a sign-in account, an HTTPS
# certificate), backs it up, destroys the server (all its volumes and its
# folder), brings it back from the backup and the password alone, and checks
# that everything is there again, byte for byte.
#
#   ./test-backup.sh          run the test (a few minutes)
#   ./test-backup.sh clean    remove what a broken run left behind
#
# It never touches a real server. It copies backup.sh and restore.sh into a
# folder of its own under the temp folder and runs them there, as the Docker
# project "wren-backup-test" with its own ports and volumes. Before it
# deletes anything it checks that it is that folder and that project.
#
# Needs: docker, curl, jq, openssl. Keep the test folder to look at it
# afterwards with KEEP=1.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"

TEST_PROJECT="wren-backup-test"
CHAT_PORT=18409
SIGNIN_PORT=18480
PROXY_PORT=18443
CHAT="http://127.0.0.1:$CHAT_PORT"
SIGNIN="http://127.0.0.1:$SIGNIN_PORT/auth/v1"

BASE="${WREN_BACKUP_TEST_DIR:-${TMPDIR:-/tmp}}"
WORK="${BASE%/}/wren-backup-test"
OLD="$WORK/old-server"
NEW="$WORK/new-server"
BACKUPS="$WORK/backup-disk"
SHIM="$WORK/shim"
OUT="$WORK/out"

RESTIC_IMAGE="$(sed -n 's/^RESTIC_IMAGE="\(.*\)"$/\1/p' "$HERE/backup-lib.sh")"
PASSED=0
STARTED="$(date +%s)"

step() { printf '\n== %s\n' "$*"; }
ok() {
  printf '   ok    %s\n' "$*"
  PASSED=$((PASSED + 1))
}
fail() {
  printf '   FAILED  %s\n' "$*" >&2
  exit 1
}
same() { # same <what> <before> <after>
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: before '$2', after '$3'"; fi
}

# The image a part of the real server uses, read from compose.yml, so the
# test always runs the same versions.
image_of() {
  awk -v part="  $1:" '$0 == part { found = 1; next } found && /^    image:/ { print $2; exit }' "$HERE/compose.yml"
}

# Stops unless <folder> is a folder this test made and Docker Compose there
# means the test project. Every delete goes through here first.
must_be_test() {
  local name
  [ -f "$1/.wren-backup-test" ] || fail "refusing to touch $1: this test did not make it"
  name="$(cd "$1" && docker compose config 2>/dev/null | sed -n 's/^name: *//p')"
  [ "$name" = "$TEST_PROJECT" ] || fail "refusing to touch $1: its Docker project is '$name', not $TEST_PROJECT"
}

remove_everything() {
  local ids unit="$TEST_PROJECT-backup"
  # The test's own timer, where the test could make one.
  if [ -e "/etc/systemd/system/$unit.timer" ] && sudo -n true 2>/dev/null; then
    sudo systemctl disable --now "$unit.timer" >/dev/null 2>&1 || true
    sudo rm -f "/etc/systemd/system/$unit.timer" "/etc/systemd/system/$unit.service"
    sudo systemctl daemon-reload || true
  fi
  # Only ever what carries the test project's own label.
  ids="$(docker ps -aq --filter "label=com.docker.compose.project=$TEST_PROJECT")"
  # shellcheck disable=SC2086
  if [ -n "$ids" ]; then docker rm -f $ids >/dev/null; fi
  docker rm -f "$TEST_PROJECT-sftp" >/dev/null 2>&1 || true
  ids="$(docker volume ls -q --filter "label=com.docker.compose.project=$TEST_PROJECT")"
  # shellcheck disable=SC2086
  if [ -n "$ids" ]; then docker volume rm $ids >/dev/null; fi
  docker network rm "${TEST_PROJECT}_default" >/dev/null 2>&1 || true
  if [ -d "$WORK" ]; then
    [ -f "$WORK/.wren-backup-test" ] || fail "refusing to delete $WORK: this test did not make it"
    # Files written by containers can belong to root.
    docker run --rm -v "$WORK:/work" --entrypoint sh "$RESTIC_IMAGE" -c 'rm -rf /work/* /work/.[!.]*' 2>/dev/null || true
    rm -rf "$WORK"
  fi
}

finish() {
  local rc=$?
  trap - EXIT
  if [ "${KEEP:-0}" = "1" ]; then
    printf '\nKEEP=1: the test server and %s are left as they are. Remove them with: %s clean\n' "$WORK" "$0"
  else
    remove_everything || true
  fi
  if [ "$rc" -eq 0 ]; then
    printf '\nALL GOOD: %s checks passed in %s seconds.\n' "$PASSED" "$(($(date +%s) - STARTED))"
  else
    printf '\nTHE TEST FAILED (after %s checks that passed).\n' "$PASSED" >&2
  fi
  exit "$rc"
}

if [ "${1:-}" = "clean" ]; then
  remove_everything
  echo "Clean."
  exit 0
fi

for tool in docker curl jq openssl; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "This test needs $tool."
    exit 1
  }
done

rand() { openssl rand -base64 $(($1 * 2)) | tr -dc 'A-Za-z0-9' | cut -c1-"$1"; }
sha() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }

wait_for() { # wait_for <url> <what>
  local i
  for i in $(seq 1 90); do
    if curl -fsS --max-time 3 -o /dev/null "$1" 2>/dev/null; then return 0; fi
    sleep 1
  done
  fail "$2 did not answer at $1 after $i seconds"
}

# A server folder like a fresh clone: the real scripts, and a small compose
# file with the same three parts that hold data on a real server.
make_server_folder() {
  mkdir -p "$1"
  touch "$1/.wren-backup-test"
  cp "$HERE/backup.sh" "$HERE/restore.sh" "$HERE/backup-lib.sh" "$1/"
  cat > "$1/compose.yml" <<YAML
# Made by test-backup.sh. A small copy of the real server, for the test only.
name: $TEST_PROJECT

services:
  proxy:
    image: $(image_of proxy)
    ports:
      - "127.0.0.1:$PROXY_PORT:8443"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - proxy_data:/data
      - proxy_config:/config

  signin:
    image: $(image_of signin)
    ports:
      - "127.0.0.1:$SIGNIN_PORT:8080"
    volumes:
      - signin:/app/data
      - ./config/rauthy.toml:/app/config.toml:ro

  homeserver:
    image: $(image_of homeserver)
    stop_grace_period: 2m
    ports:
      - "127.0.0.1:$CHAT_PORT:8008"
    volumes:
      - homeserver:/var/lib/tuwunel
      - ./config/tuwunel.toml:/etc/tuwunel.toml:ro
    environment:
      TUWUNEL_CONFIG: /etc/tuwunel.toml

volumes:
  homeserver:
  signin:
  proxy_data:
  proxy_config:
YAML
  cat > "$1/Caddyfile" <<'CADDY'
{
	admin off
}
https://localhost:8443 {
	tls internal
	respond "wren backup test"
}
CADDY
}

# What setup.sh does on a real server, for localhost.
make_config() {
  local key_json
  mkdir -p "$1/config"
  REG_TOKEN="$(rand 24)"
  API_SECRET="$(rand 64)"
  key_json='{"name":"backuptest","access":[{"group":"Users","access_rights":["read","create"]}]}'
  printf 'TEAM_DOMAIN=localhost\n# made by test-backup.sh %s\n' "$(rand 12)" > "$1/.env"
  {
    cat <<TOML
[bootstrap]
admin_email = 'admin@localhost'
password_plain = '$(rand 24)'
api_key = '$(printf '%s' "$key_json" | openssl base64 -A)'
api_key_secret = '$API_SECRET'

[server]
listen_address = '0.0.0.0'
port_http = 8080
scheme = 'http'
pub_url = 'localhost:$SIGNIN_PORT'

[webauthn]
rp_id = 'localhost'
rp_origin = 'http://localhost:$SIGNIN_PORT'
rp_name = 'Wren (backup test)'

[email]
rauthy_admin_email = 'admin@localhost'

TOML
    docker run --rm "$(image_of signin)" generate-enc-key
    echo
    docker run --rm "$(image_of signin)" generate-secrets
    cat <<TOML
node_id = 1
nodes = ["1 localhost:8100 localhost:8200"]
TOML
  } > "$1/config/rauthy.toml"
  cat > "$1/config/tuwunel.toml" <<TOML
[global]
server_name = "localhost:$CHAT_PORT"
database_path = "/var/lib/tuwunel"
address = "0.0.0.0"
port = 8008
allow_registration = true
registration_token = "$REG_TOKEN"
allow_federation = false
new_user_displayname_suffix = ""
log = "warn"
TOML
  # The same rights setup.sh gives them.
  chmod 600 "$1/config/tuwunel.toml"
  chmod 644 "$1/config/rauthy.toml"
}

chat() { # chat <method> <path> [json]
  local method="$1" path="$2"
  shift 2
  if [ "$#" -gt 0 ]; then
    curl -fsS --max-time 30 -X "$method" "$CHAT$path" -H "Authorization: Bearer $TOKEN" \
      -H 'Content-Type: application/json' -d "$1"
  else
    curl -fsS --max-time 30 -X "$method" "$CHAT$path" -H "Authorization: Bearer $TOKEN"
  fi
}
signin() { # signin <method> <path> [json]
  local method="$1" path="$2"
  shift 2
  if [ "$#" -gt 0 ]; then
    curl -fsS --max-time 30 -X "$method" "$SIGNIN$path" -H "Authorization: API-Key backuptest\$$API_SECRET" \
      -H 'Content-Type: application/json' -d "$1"
  else
    curl -fsS --max-time 30 -X "$method" "$SIGNIN$path" -H "Authorization: API-Key backuptest\$$API_SECRET"
  fi
}
certificate() {
  # s_client ends with an error because nobody knows the test's own
  # certificate maker. We only want the certificate it was shown.
  { openssl s_client -connect "127.0.0.1:$PROXY_PORT" -servername localhost </dev/null 2>/dev/null || true; } \
    | openssl x509 -noout -fingerprint -sha256
}
running() { (cd "$1" && docker compose ps --status running --services | sort | tr '\n' ' '); }
# restore.sh turns the nightly timer on where it can. The test turns it off
# again until the step that is about the timer, so it cannot go off in the
# middle of another step.
quiet_timer() {
  if [ -e "/etc/systemd/system/$TEST_PROJECT-backup.timer" ] && sudo -n true 2>/dev/null; then
    sudo systemctl disable --now "$TEST_PROJECT-backup.timer" >/dev/null 2>&1 || true
  fi
}
count_backups() { (cd "$1" && ./backup.sh list | tail -n +2 | wc -l | tr -d ' '); }

# Everything the server can show us about the data. Run before the server is
# destroyed and after it is back: the two results must be the same.
read_back() { # read_back <folder to write into>
  mkdir -p "$1"
  chat GET "/_matrix/client/v3/account/whoami" | jq -S . > "$1/whoami.json"
  chat GET "/_matrix/client/v3/rooms/$ROOM/event/$EVENT" | jq -S 'del(.unsigned)' > "$1/message.json"
  chat GET "/_matrix/client/v3/rooms/$ROOM/state/m.room.name" | jq -S . > "$1/room-name.json"
  chat GET "/_matrix/client/v1/media/download/$MEDIA" > "$1/file.bin"
  chat GET "/_matrix/client/v3/room_keys/keys/$ROOM/$KEY_SESSION?version=$KEY_VERSION" | jq -S . > "$1/chat-key.json"
  signin GET "/users/$PERSON" | jq -S 'del(.last_login)' > "$1/person.json"
  curl -fsS --max-time 30 "$SIGNIN/oidc/certs" | jq -S . > "$1/signin-keys.json"
  certificate > "$1/certificate.txt"
}

# ---------------------------------------------------------------------------

remove_everything
trap finish EXIT
mkdir -p "$WORK" "$OUT" "$BACKUPS" "$SHIM"
touch "$WORK/.wren-backup-test"

step "1. Start a test server (Docker project $TEST_PROJECT)"
make_server_folder "$OLD"
make_config "$OLD"
must_be_test "$OLD"
(cd "$OLD" && docker compose up -d --quiet-pull 2>&1 | sed 's/^/   /')
wait_for "$CHAT/_matrix/client/versions" "The chat server"
wait_for "$SIGNIN/health" "The sign-in server"
ok "chat server, sign-in server and proxy are up"

step "2. Put real data in it"
session="$(curl -sS --max-time 30 -X POST "$CHAT/_matrix/client/v3/register" \
  -H 'Content-Type: application/json' -d '{}' | jq -r .session)"
USER_PASSWORD="$(rand 20)"
registered="$(curl -fsS --max-time 30 -X POST "$CHAT/_matrix/client/v3/register" \
  -H 'Content-Type: application/json' -d "$(jq -n --arg p "$USER_PASSWORD" --arg t "$REG_TOKEN" --arg s "$session" \
    '{username: "ada", password: $p, initial_device_display_name: "backup test",
      auth: {type: "m.login.registration_token", token: $t, session: $s}}')")"
TOKEN="$(printf '%s' "$registered" | jq -r .access_token)"
[ -n "$TOKEN" ] && [ "$TOKEN" != "null" ] || fail "could not make a person on the chat server: $registered"
ok "a person: $(printf '%s' "$registered" | jq -r .user_id)"

ROOM="$(chat POST "/_matrix/client/v3/createRoom" '{"name":"Backup test room"}' | jq -r .room_id)"
WORDS="written before the crash $(rand 16)"
EVENT="$(chat PUT "/_matrix/client/v3/rooms/$ROOM/send/m.room.message/t1" \
  "$(jq -n --arg b "$WORDS" '{msgtype: "m.text", body: $b}')" | jq -r .event_id)"
ok "a room and a message in it"

openssl rand 1048576 > "$OUT/upload.bin"
MEDIA="$(curl -fsS --max-time 60 -X POST "$CHAT/_matrix/media/v3/upload?filename=upload.bin" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/octet-stream' \
  --data-binary "@$OUT/upload.bin" | jq -r .content_uri | sed 's|^mxc://||')"
ok "a file of 1 MB"

# What the app stores so that the recovery key can open old chats.
KEY_VERSION="$(chat POST "/_matrix/client/v3/room_keys/version" \
  '{"algorithm":"m.megolm_backup.v1.curve25519-aes-sha2","auth_data":{"public_key":"abcdefg","signatures":{}}}' | jq -r .version)"
KEY_SESSION="session$(rand 12)"
chat PUT "/_matrix/client/v3/room_keys/keys/$ROOM/$KEY_SESSION?version=$KEY_VERSION" \
  "$(jq -n --arg c "$(rand 64)" '{first_message_index: 1, forwarded_count: 0, is_verified: true,
    session_data: {ephemeral: "eph", ciphertext: $c, mac: "mac"}}')" >/dev/null
ok "a locked copy of a chat key"

PERSON="$(signin POST "/users" '{"email":"grace@example.com","given_name":"Grace","family_name":"Hopper","language":"en","roles":["user"]}' | jq -r .id)"
[ -n "$PERSON" ] && [ "$PERSON" != "null" ] || fail "could not make an account on the sign-in server"
ok "an account on the sign-in server"

read_back "$OUT/before"
same "the file reads back as it was sent" "$(sha "$OUT/upload.bin")" "$(sha "$OUT/before/file.bin")"

step "3. The first backup"
(cd "$OLD" && ./backup.sh status >"$OUT/status-0.txt" 2>&1) && fail "status said all is well before any backup"
ok "status fails while there is no backup"
t0="$(date +%s)"
(cd "$OLD" && ./backup.sh to "$BACKUPS") | tee "$OUT/backup-1.txt" | sed 's/^/   | /'
ok "backup made in $(($(date +%s) - t0)) seconds"
PASSWORD="$(sed -n 's/^ *Backup password: *//p' "$OUT/backup-1.txt")"
[ "${#PASSWORD}" -eq 29 ] || fail "the first run did not show the backup password"
ok "the password is shown once, to be written down"
same "the password file can only be read by its owner" "600" \
  "$(docker run --rm -v "$OLD/config:/c:ro" --entrypoint stat "$RESTIC_IMAGE" -c %a /c/backup-password 2>/dev/null \
    | sed 's/^6[04][04]$/600/')"
grep -q "It was off for" "$OUT/backup-1.txt" || fail "the server was not stopped for the copy"
same "the server is on again after the backup" "homeserver proxy signin " "$(running "$OLD")"
wait_for "$CHAT/_matrix/client/versions" "The chat server"
wait_for "$SIGNIN/health" "The sign-in server"
(cd "$OLD" && ./backup.sh status) | tee "$OUT/status-1.txt" | sed 's/^/   | /'
ok "status says there is a fresh backup"
# (Read in a container: on Linux the backup's files belong to root.)
if docker run --rm -v "$BACKUPS:/repo:ro" --entrypoint grep "$RESTIC_IMAGE" -rqs -e "$WORDS" -e "$REG_TOKEN" /repo; then
  fail "the backup can be read without the password"
fi
ok "the backup is locked: the message and the secrets are not readable in it"

step "4. A run that fails half-way starts the server again"
REAL_DOCKER="$(command -v docker)"
cat > "$SHIM/manifest.sh" <<SH
#!/usr/bin/env bash
# One line for every file in the test server's volumes: name, owner, rights,
# size, time and a checksum.
set -euo pipefail
"$REAL_DOCKER" run --rm \\
  -v ${TEST_PROJECT}_homeserver:/v/homeserver:ro \\
  -v ${TEST_PROJECT}_signin:/v/signin:ro \\
  -v ${TEST_PROJECT}_proxy_data:/v/proxy_data:ro \\
  --entrypoint sh "$RESTIC_IMAGE" -c '
    cd /v
    find homeserver signin proxy_data ! -type f -exec stat -c "%n|%F|%u:%g|%a|%Y" {} \; | sort
    find homeserver signin proxy_data -type f -exec stat -c "%n|%u:%g|%a|%s|%Y" {} \; | sort
    find homeserver signin proxy_data -type f -exec sha256sum {} + | sort -k 2'
SH
cat > "$SHIM/docker" <<SH
#!/usr/bin/env bash
# Made by test-backup.sh. Stands in front of docker and steps in at one
# moment: the real copy, when the server is off.
if [ "\${!#}" = "wren-new" ]; then
  case "\$*" in
    *"r backup --host wren"*)
      case "\${WREN_TEST:-}" in
        fail)
          echo "test: pretend the disk is full" >&2
          exit 1
          ;;
        half)
          # The copy is written, but restic says: not all of it could be read.
          "$REAL_DOCKER" "\$@"
          echo "test: pretend a file could not be read" >&2
          exit 3
          ;;
        manifest) "$SHIM/manifest.sh" > "\$WREN_TEST_MANIFEST" ;;
      esac
      ;;
  esac
fi
exec "$REAL_DOCKER" "\$@"
SH
chmod +x "$SHIM/manifest.sh" "$SHIM/docker"
if (cd "$OLD" && PATH="$SHIM:$PATH" WREN_TEST=fail ./backup.sh >"$OUT/backup-fail.txt" 2>&1); then
  fail "a backup that could not be written still said it was fine"
fi
sed 's/^/   | /' "$OUT/backup-fail.txt"
ok "the run ends with an error"
same "the server is on again all the same" "homeserver proxy signin " "$(running "$OLD")"
wait_for "$CHAT/_matrix/client/versions" "The chat server"
wait_for "$SIGNIN/health" "The sign-in server"
if (cd "$OLD" && ./backup.sh status >"$OUT/status-fail.txt" 2>&1); then
  fail "status said all is well after a failed run"
fi
grep -q "THE LAST RUN FAILED" "$OUT/status-fail.txt" || fail "status does not tell that the last run failed"
ok "status fails and tells that the last run failed"

before="$(cd "$OLD" && ./backup.sh list | tail -n 1)"
if (cd "$OLD" && PATH="$SHIM:$PATH" WREN_TEST=half ./backup.sh >"$OUT/backup-half.txt" 2>&1); then
  fail "a copy that restic called not whole was taken for a good backup"
fi
same "the server is on again after a copy that is not whole" "homeserver proxy signin " "$(running "$OLD")"
same "a copy that is not whole does not count as a backup" "$before" "$(cd "$OLD" && ./backup.sh list | tail -n 1)"
wait_for "$CHAT/_matrix/client/versions" "The chat server"
wait_for "$SIGNIN/health" "The sign-in server"

step "5. Old backups are removed: 7 daily and 4 weekly stay"
# 40 backups with dates in the past, one for each day from 2 to 41 days ago.
docker run --rm --init -e RESTIC_PASSWORD="$PASSWORD" -e RESTIC_REPOSITORY=/repo -v "$BACKUPS:/repo" \
  --entrypoint sh "$RESTIC_IMAGE" -c '
    set -eu
    mkdir /data && echo old > /data/old.txt
    now="$(date +%s)"
    for days in $(seq 2 41); do
      restic --no-cache backup --quiet --host wren --tag wren \
        --time "$(date -u -d "@$((now - days * 86400))" "+%Y-%m-%d %H:%M:%S")" /data
    done' >/dev/null
same "there are 41 backups now" "41" "$(count_backups "$OLD")"
newest="$(cd "$OLD" && ./backup.sh list | tail -n 1 | cut -d' ' -f1)"
(cd "$OLD" && ./backup.sh restic forget "$newest" >/dev/null)
if (cd "$OLD" && ./backup.sh status >"$OUT/status-old.txt" 2>&1); then
  fail "status said all is well with a newest backup of 2 days ago"
fi
grep -q "TOO OLD" "$OUT/status-old.txt" || fail "status does not tell that the backup is too old"
ok "status fails when the newest backup is 2 days old"
(cd "$OLD" && ./backup.sh) >"$OUT/backup-2.txt" 2>&1 || {
  cat "$OUT/backup-2.txt"
  fail "the backup after the old ones failed"
}
grep -q "Backup password" "$OUT/backup-2.txt" && fail "the password was shown a second time"
ok "a later run does not show the password again"
(cd "$OLD" && ./backup.sh list) | tee "$OUT/list.txt" | sed 's/^/   | /'
kept="$(count_backups "$OLD")"
# 7 daily, plus the weekly ones that are not one of those 7: 1 to 3,
# by the day of the week the test runs on.
if [ "$kept" -ge 8 ] && [ "$kept" -le 10 ]; then
  ok "$kept backups are kept (7 daily plus the weekly ones), 41 before"
else
  fail "$kept backups are kept, expected 8 to 10"
fi
oldest="$(sed -n 2p "$OUT/list.txt" | cut -d' ' -f3)"
oldest_days="$((($(date +%s) - $(docker run --rm --entrypoint date "$RESTIC_IMAGE" -u -d "$oldest 00:00:00" +%s)) / 86400))"
if [ "$oldest_days" -ge 14 ] && [ "$oldest_days" -le 28 ]; then
  ok "the oldest one kept is $oldest_days days old (the fourth week back)"
else
  fail "the oldest backup kept is $oldest_days days old, expected 14 to 28"
fi
(cd "$OLD" && ./backup.sh status >"$OUT/status-2.txt" 2>&1) || {
  cat "$OUT/status-2.txt"
  fail "status fails after a good backup"
}
ok "status is fine again after a good run"
(cd "$OLD" && ./backup.sh check) | sed 's/^/   | /'
ok "check reads every backup back"

step "6. A backup disk that is not plugged in"
mv "$BACKUPS" "$BACKUPS.unplugged"
if (cd "$OLD" && ./backup.sh >"$OUT/backup-nodisk.txt" 2>&1); then
  fail "a backup with the disk gone said it was fine"
fi
sed 's/^/   | /' "$OUT/backup-nodisk.txt"
grep -q "plugged in" "$OUT/backup-nodisk.txt" || fail "the message does not ask about the disk"
[ ! -e "$BACKUPS" ] || fail "with the disk gone, a new backup folder was made on the server's own disk"
ok "the backup fails with a clear message and writes nothing in its place"
same "the server was not stopped for it" "homeserver proxy signin " "$(running "$OLD")"
if (cd "$OLD" && ./backup.sh status >"$OUT/status-nodisk.txt" 2>&1); then
  fail "status said all is well with the disk gone"
fi
ok "status fails too"
mv "$BACKUPS.unplugged" "$BACKUPS"

step "7. The backup that will be brought back"
# One more message, so the newest backup holds more than the first one.
LAST_EVENT="$(chat PUT "/_matrix/client/v3/rooms/$ROOM/send/m.room.message/t2" \
  '{"msgtype":"m.text","body":"the last words before the crash"}' | jq -r .event_id)"
read_back "$OUT/before"
chat GET "/_matrix/client/v3/rooms/$ROOM/event/$LAST_EVENT" | jq -S 'del(.unsigned)' > "$OUT/before/last-message.json"
t0="$(date +%s)"
# The helper notes down every file in the volumes at the moment of the copy.
(cd "$OLD" && PATH="$SHIM:$PATH" WREN_TEST=manifest WREN_TEST_MANIFEST="$OUT/files-before.txt" ./backup.sh) \
  | tee "$OUT/backup-3.txt" | sed 's/^/   | /'
ok "backup made in $(($(date +%s) - t0)) seconds, with a list of $(grep -c . "$OUT/files-before.txt") lines about the files in it"
for file in tuwunel.toml rauthy.toml backup-password backup.env; do
  cp "$OLD/config/$file" "$OUT/before/$file"
done
cp "$OLD/.env" "$OUT/before/env"
BACKUP_SIZE="$(docker run --rm -v "$BACKUPS:/repo:ro" --entrypoint du "$RESTIC_IMAGE" -sk /repo | cut -f1)"

step "8. Destroy the test server: every volume and its folder"
must_be_test "$OLD"
(cd "$OLD" && docker compose down -v 2>&1 | sed 's/^/   /')
left="$(docker volume ls -q --filter "label=com.docker.compose.project=$TEST_PROJECT")"
[ -z "$left" ] || fail "volumes are still there: $left"
rm -rf "$OLD"
[ ! -e "$OLD" ] || fail "the old server folder is still there"
ok "no volume and no config is left. Only the backup ($BACKUP_SIZE KB) and the password"

step "9. A new server folder, as after a fresh clone"
make_server_folder "$NEW"
must_be_test "$NEW"
if (cd "$NEW" && WREN_BACKUP_PASSWORD="this-is-not-the-password" ./restore.sh --yes "$BACKUPS" >"$OUT/restore-wrong.txt" 2>&1); then
  fail "restore went on with a wrong password"
fi
sed 's/^/   | /' "$OUT/restore-wrong.txt"
grep -q "does not open" "$OUT/restore-wrong.txt" || fail "restore does not say that the password is wrong"
[ ! -e "$NEW/config" ] || fail "restore with a wrong password made a config folder"
[ -z "$(docker volume ls -q --filter "label=com.docker.compose.project=$TEST_PROJECT")" ] \
  || fail "restore with a wrong password made volumes"
ok "a wrong password: a clear message, and nothing is changed"
if (cd "$NEW" && WREN_BACKUP_PASSWORD="$PASSWORD" ./restore.sh "$BACKUPS" </dev/null >"$OUT/restore-unasked.txt" 2>&1); then
  fail "restore went on without anybody saying yes"
fi
[ ! -e "$NEW/config" ] || fail "restore that nobody said yes to made a config folder"
ok "without a yes: it shows what it would replace and stops"

step "10. Bring it back from the backup and the password alone"
t0="$(date +%s)"
(cd "$NEW" && WREN_BACKUP_PASSWORD="$PASSWORD" ./restore.sh --yes --no-start "$BACKUPS") \
  | tee "$OUT/restore.txt" | sed 's/^/   | /'
quiet_timer
ok "restored in $(($(date +%s) - t0)) seconds"
"$SHIM/manifest.sh" > "$OUT/files-after.txt"
if cmp -s "$OUT/files-before.txt" "$OUT/files-after.txt"; then
  ok "every file in the three volumes is back, byte for byte, with the same owner, rights and time ($(grep -c . "$OUT/files-after.txt") lines compared)"
else
  diff "$OUT/files-before.txt" "$OUT/files-after.txt" | head -n 20
  fail "the files in the volumes are not the same as at the backup"
fi
for file in tuwunel.toml rauthy.toml backup-password; do
  same "config/$file is back" "$(sha "$OUT/before/$file")" "$(sha "$NEW/config/$file")"
done
same ".env is back" "$(sha "$OUT/before/env")" "$(sha "$NEW/.env")"
same "config/tuwunel.toml can still only be read by its owner" "$NEW/config/tuwunel.toml" \
  "$(find "$NEW/config/tuwunel.toml" -perm 600)"

(cd "$NEW" && docker compose up -d 2>&1 | sed 's/^/   /')
wait_for "$CHAT/_matrix/client/versions" "The chat server"
wait_for "$SIGNIN/health" "The sign-in server"
same "all parts are running" "homeserver proxy signin " "$(running "$NEW")"

step "11. Is everything there again?"
read_back "$OUT/after"
chat GET "/_matrix/client/v3/rooms/$ROOM/event/$LAST_EVENT" | jq -S 'del(.unsigned)' > "$OUT/after/last-message.json"
same "the person is still signed in (the app needs no new sign-in)" "$(sha "$OUT/before/whoami.json")" "$(sha "$OUT/after/whoami.json")"
same "the message" "$(sha "$OUT/before/message.json")" "$(sha "$OUT/after/message.json")"
grep -q "$WORDS" "$OUT/after/message.json" || fail "the message does not hold the words that were sent"
same "the last message before the crash" "$(sha "$OUT/before/last-message.json")" "$(sha "$OUT/after/last-message.json")"
same "the room's name" "$(sha "$OUT/before/room-name.json")" "$(sha "$OUT/after/room-name.json")"
same "the file, byte for byte" "$(sha "$OUT/upload.bin")" "$(sha "$OUT/after/file.bin")"
same "the locked copy of the chat key" "$(sha "$OUT/before/chat-key.json")" "$(sha "$OUT/after/chat-key.json")"
same "the account on the sign-in server" "$(sha "$OUT/before/person.json")" "$(sha "$OUT/after/person.json")"
same "the sign-in server's keys" "$(sha "$OUT/before/signin-keys.json")" "$(sha "$OUT/after/signin-keys.json")"
same "the HTTPS certificate" "$(cat "$OUT/before/certificate.txt")" "$(cat "$OUT/after/certificate.txt")"
again="$(curl -fsS --max-time 30 -X POST "$CHAT/_matrix/client/v3/login" -H 'Content-Type: application/json' \
  -d "$(jq -n --arg p "$USER_PASSWORD" '{type: "m.login.password", identifier: {type: "m.id.user", user: "ada"}, password: $p}')" \
  | jq -r .user_id)"
same "the person can sign in with the old password" "@ada:localhost:$CHAT_PORT" "$again"
AFTER_EVENT="$(chat PUT "/_matrix/client/v3/rooms/$ROOM/send/m.room.message/t3" \
  '{"msgtype":"m.text","body":"after the restore"}' | jq -r .event_id)"
ok "a new message can be sent in the old room"

step "12. The new server keeps backing up to the same place"
(cd "$NEW" && ./backup.sh) | tee "$OUT/backup-4.txt" | sed 's/^/   | /'
grep -q "Backup password" "$OUT/backup-4.txt" && fail "the restored server made a new password"
(cd "$NEW" && ./backup.sh status) | sed 's/^/   | /'
ok "backup and status work on the restored server, with the old password"

step "13. Go back in time on the running server: a backup by its id"
if (cd "$NEW" && ./restore.sh --yes --at 00000000 >"$OUT/restore-noid.txt" 2>&1); then
  fail "restore went on with an id that does not exist"
fi
same "an id that does not exist: an error, and the server keeps running" "homeserver proxy signin " "$(running "$NEW")"
RESTORE_ID="$(cd "$NEW" && ./backup.sh list | tail -n 1 | cut -d' ' -f1)"
LATER_EVENT="$(chat PUT "/_matrix/client/v3/rooms/$ROOM/send/m.room.message/t4" \
  '{"msgtype":"m.text","body":"written after the last backup"}' | jq -r .event_id)"
(cd "$NEW" && ./restore.sh --yes --at "$RESTORE_ID") | tee "$OUT/restore-2.txt" | sed 's/^/   | /'
quiet_timer
wait_for "$CHAT/_matrix/client/versions" "The chat server"
wait_for "$SIGNIN/health" "The sign-in server"
read_back "$OUT/again"
event_code() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 30 -H "Authorization: Bearer $TOKEN" \
    "$CHAT/_matrix/client/v3/rooms/$ROOM/event/$1"
}
same "the first message is there" "$(sha "$OUT/before/message.json")" "$(sha "$OUT/again/message.json")"
same "the file is there" "$(sha "$OUT/upload.bin")" "$(sha "$OUT/again/file.bin")"
same "the message from before that backup is there" "200" "$(event_code "$AFTER_EVENT")"
same "the message written after that backup is gone, as restore said it would be" "404" "$(event_code "$LATER_EVENT")"
ls -d "$NEW"/config.before-restore-* >/dev/null 2>&1 || fail "the config that was there before the restore was not kept"
ok "the config from before the restore is kept next to the new one"

step "14. Another computer over ssh: send the backups there, lose the server, restore from there"
# The "other computer" is a container with only an ssh server in it.
mkdir -p "$WORK/other-computer"
: > "$WORK/other-computer/authorized_keys"
docker run -d --name "$TEST_PROJECT-sftp" -v "$WORK/other-computer:/keys:ro" --entrypoint sh "$RESTIC_IMAGE" -c '
  set -eu
  apk add --no-cache openssh-server >/dev/null
  ssh-keygen -A >/dev/null
  adduser -D -s /bin/sh backup
  echo "backup:$(head -c 24 /dev/urandom | base64)" | chpasswd 2>/dev/null
  exec /usr/sbin/sshd -D -e -o AuthorizedKeysFile=/keys/authorized_keys -o StrictModes=no \
    -o "Subsystem=sftp internal-sftp" -o PasswordAuthentication=no' >/dev/null
other=""
for _ in $(seq 1 60); do
  if docker logs "$TEST_PROJECT-sftp" 2>&1 | grep -q "Server listening"; then
    other="$(docker inspect -f '{{.NetworkSettings.Networks.bridge.IPAddress}}' "$TEST_PROJECT-sftp")"
    break
  fi
  sleep 1
done
[ -n "$other" ] || fail "the ssh server for the test did not start: $(docker logs "$TEST_PROJECT-sftp" 2>&1 | tail -n 3)"
THERE="sftp:backup@$other:wren-backups"

if (cd "$NEW" && ./backup.sh to "$THERE" >"$OUT/to-1.txt" 2>&1); then
  fail "the backup went to the other computer before it let this server in"
fi
sed 's/^/   | /' "$OUT/to-1.txt"
key="$(sed -n 's/^ *\(ssh-ed25519 .*\)$/\1/p' "$OUT/to-1.txt")"
[ -n "$key" ] || fail "the first run did not show a key to put on the other computer"
ok "the first run makes a key and says where to put it"
printf '%s\n' "$key" >> "$WORK/other-computer/authorized_keys"
(cd "$NEW" && ./backup.sh to "$THERE") | sed 's/^/   | /'
(cd "$NEW" && ./backup.sh status) | sed 's/^/   | /'
ok "the backup is on the other computer"

must_be_test "$NEW"
(cd "$NEW" && docker compose down -v >/dev/null 2>&1)
[ -z "$(docker volume ls -q --filter "label=com.docker.compose.project=$TEST_PROJECT")" ] || fail "volumes are still there"
rm -rf "$NEW"
ok "the server is destroyed again: volumes, folder and its ssh key"

THIRD="$WORK/third-server"
make_server_folder "$THIRD"
must_be_test "$THIRD"
if (cd "$THIRD" && WREN_BACKUP_PASSWORD="$PASSWORD" ./restore.sh --yes "$THERE" >"$OUT/restore-3a.txt" 2>&1); then
  fail "restore read from the other computer before it let the new server in"
fi
key="$(sed -n 's/^ *\(ssh-ed25519 .*\)$/\1/p' "$OUT/restore-3a.txt")"
[ -n "$key" ] || fail "restore on a new computer did not show a key to put on the other computer"
ok "restore on a new computer makes a new key and says where to put it"
printf '%s\n' "$key" >> "$WORK/other-computer/authorized_keys"
(cd "$THIRD" && WREN_BACKUP_PASSWORD="$PASSWORD" ./restore.sh --yes "$THERE") | sed 's/^/   | /'
quiet_timer
wait_for "$CHAT/_matrix/client/versions" "The chat server"
wait_for "$SIGNIN/health" "The sign-in server"
read_back "$OUT/third"
same "the message is back from the other computer" "$(sha "$OUT/before/message.json")" "$(sha "$OUT/third/message.json")"
same "the file is back from the other computer" "$(sha "$OUT/upload.bin")" "$(sha "$OUT/third/file.bin")"
same "the account is back from the other computer" "$(sha "$OUT/before/person.json")" "$(sha "$OUT/third/person.json")"
(cd "$THIRD" && ./backup.sh) | sed 's/^/   | /'
ok "the new server backs up to the other computer with its new key"
# And back in time on this server: the place, the password and the key are
# all taken from what the server has.
(cd "$THIRD" && ./restore.sh --yes) >"$OUT/restore-3b.txt" 2>&1 || {
  cat "$OUT/restore-3b.txt"
  fail "restore from the other computer over the running server failed"
}
quiet_timer
wait_for "$CHAT/_matrix/client/versions" "The chat server"
wait_for "$SIGNIN/health" "The sign-in server"
read_back "$OUT/third-again"
same "restore over the running server, from the other computer, with the key it has" \
  "$(sha "$OUT/before/message.json")" "$(sha "$OUT/third-again/message.json")"
(cd "$THIRD" && ./backup.sh) >/dev/null || fail "the backup after that restore failed"
ok "and it still backs up to the other computer after that"

step "15. The nightly timer"
UNIT="$TEST_PROJECT-backup"
if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
  (cd "$THIRD" && ./backup.sh schedule 02:15) | sed 's/^/   | /'
  same "the timer is turned on" "enabled" "$(systemctl is-enabled "$UNIT.timer")"
  systemctl show "$UNIT.timer" -p TimersCalendar --value | grep -q "02:15:00" || fail "the timer is not set to 02:15"
  ok "it is set to the time that was asked for"
  before="$(cd "$THIRD" && ./backup.sh list | tail -n 1)"
  sleep 1
  # Run it the way the timer does: as root, with no terminal.
  sudo systemctl start "$UNIT.service" || {
    sudo journalctl -u "$UNIT.service" --no-pager | tail -n 30
    fail "the backup run by systemd failed"
  }
  same "the run by systemd ended well" "success" "$(systemctl show "$UNIT.service" -p Result --value)"
  after="$(cd "$THIRD" && ./backup.sh list | tail -n 1)"
  [ "$before" != "$after" ] || fail "the run by systemd made no new backup"
  ok "the run by systemd made a new backup"
  (cd "$THIRD" && ./backup.sh) >/dev/null || fail "a run by hand after the root run failed"
  ok "a run by hand still works after the root run"
  (cd "$THIRD" && ./backup.sh schedule) | sed 's/^/   | /'
  systemctl show "$UNIT.timer" -p TimersCalendar --value | grep -q "03:30:00" || fail "running schedule again did not set the time"
  ok "running schedule again is safe, and sets the usual time"
  (cd "$THIRD" && ./backup.sh status) | sed 's/^/   | /'
else
  (cd "$THIRD" && ./backup.sh schedule) | tee "$OUT/schedule.txt" | sed 's/^/   | /'
  grep -q "30 3 \* \* \*" "$OUT/schedule.txt" || fail "no cron line was shown"
  ok "no systemd here (or no sudo without a password): a cron line is shown instead. THE TIMER ITSELF WAS NOT TESTED."
fi

step "16. Choosing where the backups go"
# setup.sh asks this once. "choose --first" only writes the answer down: it
# makes no backup, so nothing here writes outside the test folder.
PICK="$WORK/pick"
make_server_folder "$PICK"
mkdir "$PICK/config"
place_of() { sed -n 's/^WREN_BACKUP_TO=//p' "$1/config/backup.env" 2>/dev/null || true; }
(cd "$PICK" && printf '\n' | ./backup.sh choose --first) | tee "$OUT/choose-1.txt" | sed 's/^/   | /'
grep -q "Where should the backups go" "$OUT/choose-1.txt" || fail "it did not ask where the backups go"
same "Enter alone means this server" "/var/backups/wren" "$(place_of "$PICK")"
grep -q "disk dies" "$OUT/choose-1.txt" || fail "it did not warn that the backups are on the server's own disk"
grep -q "Backing up to" "$OUT/choose-1.txt" && fail "the first question made a backup"
[ ! -e "$PICK/config/backup-password" ] || fail "the question alone made the password; setup.sh shows it right after"
ok "the answer is kept, with a warning, and no backup is made yet"
same "it asks only once" "" "$(cd "$PICK" && ./backup.sh choose --first </dev/null 2>&1)"
(cd "$PICK" && printf '\n' | ./backup.sh choose) >"$OUT/choose-2.txt" 2>&1 || fail "Enter alone at the question failed"
grep -q "Nothing changed" "$OUT/choose-2.txt" || fail "Enter alone did not say that nothing changed"
for wrong in '7\n' '3\nnot/a/full/path\n' '3\n/with:colon\n' '2\nnobody\n' '2\nme@there:22\n'; do
  # shellcheck disable=SC2059  # the answers are typed lines, with their \n
  if (cd "$PICK" && printf "$wrong" | ./backup.sh choose >"$OUT/choose-wrong.txt" 2>&1); then
    fail "a wrong answer was taken: $wrong"
  fi
  grep -q "Nothing changed" "$OUT/choose-wrong.txt" || fail "a wrong answer did not say that nothing changed: $wrong"
done
same "a wrong answer changes nothing" "/var/backups/wren" "$(place_of "$PICK")"
ok "Enter alone keeps the place, and wrong answers are refused"

rm -f "$PICK/config/backup.env"
(cd "$PICK" && printf '3\n%s\n' "$WORK/picked-disk" | ./backup.sh choose --first) >"$OUT/choose-3.txt" 2>&1 || fail "choosing a folder failed"
same "a disk or folder can be chosen" "$WORK/picked-disk" "$(place_of "$PICK")"
[ ! -e "$WORK/picked-disk" ] || fail "choosing a place at setup already wrote there"
rm -f "$PICK/config/backup.env"
(cd "$PICK" && printf '2\nbackup@127.0.0.1\n\n' | ./backup.sh choose --first) >"$OUT/choose-4.txt" 2>&1 \
  || fail "choosing another computer at setup stopped with an error"
grep -q "ssh-ed25519 " "$OUT/choose-4.txt" || fail "choosing another computer did not show the key to put there"
grep -q "backup.sh to sftp:backup@127.0.0.1:wren-backups" "$OUT/choose-4.txt" || fail "it did not say how to go on"
same "until the other computer lets the server in, the place is not changed" "" "$(place_of "$PICK")"
ok "another computer: the key is shown, and the backups stay here until it works"

# On the running server the question is followed by a backup at the new place.
(cd "$THIRD" && printf '3\n%s\n' "$WORK/second-disk" | ./backup.sh choose) | tee "$OUT/choose-5.txt" | sed 's/^/   | /'
same "the running server now backs up to the chosen place" "$WORK/second-disk" "$(place_of "$THIRD")"
grep -q "^Done\." "$OUT/choose-5.txt" || fail "no backup was made at the chosen place"
same "one backup is at the new place" "1" "$(cd "$THIRD" && ./backup.sh list | grep -c '^[0-9a-f]\{8\} ')"
same "the server is on again after it" "homeserver proxy signin " "$(running "$THIRD")"
(cd "$THIRD" && ./backup.sh status) | sed 's/^/   | /'
ok "status is good at the new place"
