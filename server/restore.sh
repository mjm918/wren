#!/usr/bin/env bash
# Brings a Wren server back from a backup made by backup.sh: on a new
# computer after the old one died, or on the same one to go back in time.
#
#   ./restore.sh                from the place this server backs up to
#   ./restore.sh <place>        from somewhere else, like /mnt/backup-disk/wren
#                               or sftp:backup@192.168.1.20:wren-backups
#   ./restore.sh --at <id>      not the newest backup but this one (./backup.sh list)
#   ./restore.sh --no-start     bring everything back, but do not start the server yet
#   ./restore.sh --yes          do not ask first (for tests)
#
# It REPLACES the chats, accounts and settings on this computer with the
# ones from the backup. It tells you what and asks before it does.
# You need the backup password. More in README.md, "Back up and restore".
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=backup-lib.sh
. ./backup-lib.sh

ASK=1
START=1
AT=""
FROM=""
# A new computer's key for the other computer, until the restore is done.
# It is in .gitignore.
NEW_KEY_DIR=".restore-ssh"
KEY_COPY=""
STAGE=""
STAMP="$(date '+%Y%m%d-%H%M%S')"

# Runs when the script ends, also after an error: settings and keys that
# were on their way are not left lying around.
tidy_up() {
  if [ -n "$STAGE" ]; then rm -rf "$STAGE"; fi
  if [ -n "$KEY_COPY" ]; then rm -rf "$KEY_COPY"; fi
}
AT_EXIT=tidy_up

usage() {
  sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --yes) ASK=0 ;;
    --no-start) START=0 ;;
    --at)
      shift
      AT="${1:-}"
      [ -n "$AT" ] || usage
      ;;
    -*) usage ;;
    *)
      [ -z "$FROM" ] || usage
      FROM="$1"
      ;;
  esac
  shift
done

ask_password() {
  [ -t 0 ] || die "The backup password is needed. Run this in a terminal, or set WREN_BACKUP_PASSWORD."
  printf 'Backup password: ' >&2
  IFS= read -rs RESTIC_PASSWORD
  printf '\n' >&2
  [ -n "$RESTIC_PASSWORD" ] || die "No password given. Nothing was changed."
  export RESTIC_PASSWORD
}

start_up
need_docker
find_project
take_lock

# 1. Where the backups are.
if [ -z "$FROM" ]; then FROM="$(setting WREN_BACKUP_TO "")"; fi
if [ -z "$FROM" ] && [ -d "$DEFAULT_PLACE" ]; then FROM="$DEFAULT_PLACE"; fi
[ -n "$FROM" ] || die "Where are the backups? Give the place, like:
  $0 /mnt/backup-disk/wren
  $0 sftp:backup@192.168.1.20:wren-backups"
case "$FROM" in
  /* | *:*) ;;
  *) die "\"$FROM\" is not a place. Give a full path that starts with /, or something like sftp:user@computer:folder" ;;
esac
PLACE="$FROM"
case "$PLACE" in
  /*) [ -d "$PLACE" ] || die "There are no backups at $PLACE. Nothing was changed." ;;
esac

# 2. Another computer has to let this one in. The key for it is kept outside
# config/ until the end, because config/ is replaced below.
case "$PLACE" in
  sftp:*)
    if [ -f "$SSH_DIR/id_ed25519" ]; then
      # This computer has a key already. Go on with a copy of it. (Copied in
      # a container, because the files can belong to root.)
      KEY_COPY=".restore-key-$STAMP"
      mkdir "$KEY_COPY"
      docker run --rm --mount "type=bind,source=$PWD/$SSH_DIR,target=/from,readonly" \
        --mount "type=bind,source=$PWD/$KEY_COPY,target=/to" \
        --entrypoint cp "$RESTIC_IMAGE" -a /from/. /to/ >"$LOG" 2>&1 \
        || die_with_log "Could not read this computer's key for the other computer."
      SSH_DIR="$KEY_COPY"
    else
      # A new computer gets a new key.
      SSH_DIR="$NEW_KEY_DIR"
      if ! ensure_ssh_key; then
        show_ssh_key
        say "Then run this again:  $0 $PLACE"
        exit 1
      fi
    fi
    ;;
esac

# 3. The password.
password_from="typed"
if [ -n "${WREN_BACKUP_PASSWORD:-}" ]; then
  RESTIC_PASSWORD="$WREN_BACKUP_PASSWORD"
  export RESTIC_PASSWORD
elif [ -s "$PASSWORD_FILE" ]; then
  read_password
  password_from="file"
else
  ask_password
fi

rc=0
place_state || rc=$?
if [ "$rc" -eq 12 ] && [ "$password_from" = "file" ]; then
  say "The password saved on this computer does not open the backups at $PLACE."
  ask_password
  rc=0
  place_state || rc=$?
fi
case "$rc" in
  0) ;;
  10) die "There are no backups at $PLACE. Nothing was changed." ;;
  12) die "That password does not open the backups at $PLACE. Nothing was changed." ;;
  *)
    case "$PLACE" in sftp:*) show_ssh_key ;; esac
    die_with_log "Cannot reach $PLACE. Nothing was changed."
    ;;
esac

# 4. Which backup.
# shellcheck disable=SC2016  # jq code, not shell
found="$(query_backups 'sort_by(.time) | .[] | "\(.short_id) \(.time | seconds)"' 2>"$LOG")" \
  || die_with_log "Could not read the backups at $PLACE."
[ -n "$found" ] || die "There are no backups at $PLACE. Nothing was changed."
if [ -n "$AT" ]; then
  chosen="$(printf '%s\n' "$found" | grep "^$AT " || true)"
  [ -n "$chosen" ] || die "There is no backup with the id $AT. See them with: ./backup.sh list"
else
  chosen="${found##*$'\n'}"
fi
SNAPSHOT="${chosen%% *}"
MADE="$(show_time "${chosen##* }")"

# The parts inside that backup: /data/homeserver, /data/signin, ...
# shellcheck disable=SC2016
inside="$(in_restic -- 'r ls --json "$1" /data | jq -r '"'"'select(.struct_type == "node" and .type == "dir") | .path'"'"'' \
  "$SNAPSHOT" 2>"$LOG")" || die_with_log "Could not look into the backup."
has_part() { printf '%s\n' "$inside" | grep -qx "/data/$1"; }
has_part config || die "The backup $SNAPSHOT has no settings in it. It was not made by backup.sh."

what_of() {
  case "$1" in
    homeserver) say "chats, files, docs and tasks" ;;
    signin) say "accounts and passkeys" ;;
    proxy_data) say "the HTTPS certificate" ;;
  esac
}

# 5. Say what happens, and ask.
say ""
say "Backup to bring back:  made $MADE  (id $SNAPSHOT, from $PLACE)"
say ""
say "It REPLACES what is on this computer now:"
for part in $PARTS; do
  has_part "$part" || continue
  if [ -n "$(volume_of "$part")" ]; then now="there now, will be replaced"; else now="not here yet"; fi
  say "  - $(what_of "$part")  (Docker volume ${PROJECT}_$part: $now)"
done
if [ -d config ]; then
  say "  - the server's settings and secrets  (config/: the one here now is kept as config.before-restore-$STAMP)"
else
  say "  - the server's settings and secrets  (config/: not here yet)"
fi
say ""
say "Everything that happened on this server after $MADE is lost."
say ""
if [ "$ASK" -eq 1 ]; then
  [ -t 0 ] || die "Not run from a terminal, so nobody can say yes. Nothing was changed. (For scripts: --yes)"
  printf 'Type the word restore to go on: '
  read -r answer
  [ "$answer" = "restore" ] || die "Stopped. Nothing was changed."
fi

# 6. Stop what runs here.
say "Stopping the server ..."
docker compose down >"$LOG" 2>&1 || die_with_log "Could not stop the server. Nothing was changed."

# 7. The settings first: Docker needs them before it can make the volumes.
say "Bringing back the settings ..."
# They come out into a new folder first and are moved into place when all of
# them are there. (A new name every time: Docker on a Mac does not see a
# folder that was deleted and made again under the same name.)
STAGE=".restore-$STAMP"
mkdir "$STAGE"
# shellcheck disable=SC2016
in_restic --mount "type=bind,source=$PWD/$STAGE,target=/out" -- \
  'r restore "$1:/data" --target /out --include /config --include /files --verify
chown -R "$2" /out' "$SNAPSHOT" "$(id -u):$(id -g)" >"$LOG" 2>&1 \
  || die_with_log "Could not read the settings from the backup.
No data was changed, but the server is stopped. Start it again: docker compose up -d"
[ -d "$STAGE/config" ] || die "The settings did not come out of the backup.
No data was changed, but the server is stopped. Start it again: docker compose up -d"

if [ -d config ]; then mv config "config.before-restore-$STAMP"; fi
mv "$STAGE/config" config
for file in .env compose.override.yml; do
  if [ -f "$STAGE/files/$file" ]; then
    if [ -f "$file" ]; then mv "$file" "$file.before-restore-$STAMP"; fi
    mv "$STAGE/files/$file" "$file"
  fi
done
rm -rf "$STAGE"

half_done() {
  die_with_log "$1
The restore is NOT finished and the server is not started.
Fix what is wrong and run it again: it starts from the beginning."
}

# 8. The volumes. Docker Compose makes them, so they are named the same as
# on any other Wren server.
say "Bringing back the data. This can take a while ..."
find_project
active="$(docker compose config --services 2>"$LOG")" || half_done "Docker Compose cannot read the settings from the backup."
services=()
skip=()
for part in $PARTS; do
  has_part "$part" || continue
  service="$part"
  if [ "$part" = "proxy_data" ]; then service="proxy"; fi
  if printf '%s\n' "$active" | grep -qx "$service"; then
    services+=("$service")
  else
    # Like Wren's own proxy when you use your own web server.
    skip+=(--exclude "/$part")
  fi
done
[ "${#services[@]}" -gt 0 ] || half_done "The backup has no data for this server in it."
docker compose up --no-start --no-deps "${services[@]}" >"$LOG" 2>&1 \
  || half_done "Docker could not get the server parts ready."

mounts=()
for part in $PARTS; do
  volume="$(volume_of "$part")"
  if has_part "$part" && [ -n "$volume" ]; then
    mounts+=(--mount "type=volume,source=$volume,target=/restore/$part")
  fi
done
[ "${#mounts[@]}" -gt 0 ] || half_done "Docker did not make the volumes."
# --delete: what is in the volumes now and not in the backup goes away.
# --verify: every file is read again after it is written.
# shellcheck disable=SC2016
in_restic "${mounts[@]}" -- 'snapshot="$1"
shift
r restore "$snapshot:/data" --target /restore --delete --verify --exclude /config --exclude /files "$@"' \
  "$SNAPSHOT" ${skip[@]+"${skip[@]}"} >"$LOG" 2>&1 \
  || half_done "The data could not be brought back."

# 9. From now on this server backs up to the place it was restored from,
# with the password and the key that just worked.
say "$RESTIC_PASSWORD" | put_file "$PASSWORD_FILE"
set_setting WREN_BACKUP_TO "$PLACE"
say "$PLACE" | put_file "$READY_FILE"
rm -f "$PROBLEM_FILE"
case "$PLACE" in
  sftp:*)
    rm -rf config/backup-ssh
    mv "$SSH_DIR" config/backup-ssh
    ;;
esac

# 10. Start.
if [ "$START" -eq 1 ]; then
  say "Starting the server ..."
  docker compose up -d || die "The data is back, but the server did not start. Look at the lines above, then run: docker compose up -d"
fi

say ""
say "Done. The server is back as it was at $MADE."
if [ "$START" -eq 1 ]; then
  say "People just open Wren again. There is nothing to do on their computers."
else
  say "It is not started. Start it with: docker compose up -d"
fi
say ""
say "Still for you to do:"
say "  - If this is a new computer: point the team address (DNS) at it and open"
say "    the same ports as before."
say "  - The nightly backup goes to $PLACE from now on."
./backup.sh schedule || true
