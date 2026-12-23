# shellcheck shell=bash
# Shared by backup.sh and restore.sh. It does nothing when run on its own.
#
# The backups are made by restic (https://restic.net). It runs from its own
# Docker image, so nothing has to be installed on this computer. restic locks
# every backup with a password, stores only what changed since the last one,
# and can write to a folder, to another computer over ssh, or to storage like S3.

# Most names below are used by the scripts that load this file.
# shellcheck disable=SC2034

# One fixed version, so a restore years from now works the same way.
RESTIC_IMAGE="restic/restic:0.20.0"

# The Docker volumes that are saved, by their names in compose.yml.
# proxy_config and the call server are left out: they hold nothing that is
# not made again by itself.
PARTS="homeserver signin proxy_data"
# The parts that must stand still while the copy is taken, so that the copy
# is not half of one moment and half of the next.
STOP_FOR_COPY="homeserver signin"

PASSWORD_FILE="config/backup-password"
SETTINGS_FILE="config/backup.env"
# Holds the place that already has our backups. If they are gone from there
# one day (a disk that is not plugged in), that is an error, not a new start.
READY_FILE="config/backup.ready"
# Holds why the last run failed. "backup.sh status" shows it.
PROBLEM_FILE="config/backup.problem"
SSH_DIR="config/backup-ssh"
DEFAULT_PLACE="/var/backups/wren"

PROJECT=""
PLACE=""
STOPPED=""
LOCK_DIR=""
LOG=""
# A function of the script that loaded this file, to run when it ends.
# It gets the exit code.
AT_EXIT=""

say() { printf '%s\n' "$*"; }
die() { printf '%s\n' "$*" >&2; exit 1; }

# Stops with a message and shows what the tool underneath said.
die_with_log() {
  printf '%s\n' "$*" >&2
  if [ -n "$LOG" ] && [ -s "$LOG" ]; then
    printf '\nThis is what the backup tool said:\n' >&2
    sed 's/^/  /' "$LOG" >&2
  fi
  exit 1
}

# Runs when the script ends, also after an error or Ctrl-C. The server is
# always started again here if we stopped it.
cleanup() {
  local rc=$?
  trap - EXIT INT TERM
  # Nothing in here may end the script early: every line below has to run.
  set +e
  if [ -n "$STOPPED" ]; then
    say "Starting the server again ..."
    # shellcheck disable=SC2086  # a list of names, one word each
    if ! docker compose start $STOPPED >/dev/null 2>&1; then
      printf '%s\n' "THE SERVER DID NOT START AGAIN. Start it by hand: docker compose up -d" >&2
      rc=1
    fi
    STOPPED=""
  fi
  if [ -n "$AT_EXIT" ]; then "$AT_EXIT" "$rc"; fi
  if [ -n "$LOCK_DIR" ]; then rm -rf "$LOCK_DIR"; fi
  if [ -n "$LOG" ]; then rm -f "$LOG"; fi
  exit "$rc"
}

start_up() {
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  LOG="$(mktemp "${TMPDIR:-/tmp}/wren-backup.XXXXXX")"
}

need_docker() {
  docker compose version >/dev/null 2>&1 \
    || die "Docker with 'docker compose' is needed. See https://docs.docker.com/engine/install/"
  docker info >/dev/null 2>&1 \
    || die "Docker is not running, or you may not use it. Try again with sudo."
}

# The name Docker Compose gives this server ("wren"). Volumes and the nightly
# timer are named after it.
find_project() {
  local found
  found="$(docker compose config 2>/dev/null | sed -n 's/^name: *//p' | tr -d "\"'")" || true
  PROJECT="${found%%$'\n'*}"
  [ -n "$PROJECT" ] \
    || die "Docker Compose cannot read the files in this folder. Run 'docker compose config' to see why."
}

# The real name of one of this server's Docker volumes, or nothing if it is
# not there.
volume_of() {
  local found
  found="$(docker volume ls -q \
    --filter "label=com.docker.compose.project=$PROJECT" \
    --filter "label=com.docker.compose.volume=$1")"
  printf '%s' "${found%%$'\n'*}"
}

# A setting from config/backup.env, or the default.
setting() {
  local name="$1" default="$2" value=""
  if [ -f "$SETTINGS_FILE" ]; then
    value="$(sed -n "s/^${name}=//p" "$SETTINGS_FILE")"
    value="${value##*$'\n'}"
  fi
  printf '%s' "${value:-$default}"
}

set_setting() {
  local name="$1" value="$2"
  mkdir -p config
  {
    if [ -f "$SETTINGS_FILE" ]; then
      grep -v "^${name}=" "$SETTINGS_FILE" || true
    else
      say "# Settings for backup.sh. See README.md, \"Back up and restore\"."
    fi
    printf '%s=%s\n' "$name" "$value"
  } | put_file "$SETTINGS_FILE"
}

# Writes what it reads into a file in config/, by making a new file and
# moving it into place. This also works when the file there now belongs to
# root (from the nightly run) and you are not root.
put_file() {
  local tmp
  tmp="$(mktemp "$1.XXXXXX")"
  cat > "$tmp"
  chmod 600 "$tmp"
  mv -f "$tmp" "$1"
}

# Only one backup or restore at a time on this server.
take_lock() {
  local dir="${TMPDIR:-/tmp}/wren-backup-$PROJECT.lock" pid=""
  if ! mkdir "$dir" 2>/dev/null; then
    pid="$(cat "$dir/pid" 2>/dev/null || true)"
    if [ -n "$pid" ] && ps -p "$pid" >/dev/null 2>&1; then
      die "A backup or restore is already running here (process $pid). Try again when it is done."
    fi
    # Left behind by a run that was killed.
    rm -rf "$dir" 2>/dev/null || die "Cannot remove the old lock $dir. Remove it by hand (sudo rm -rf $dir) and try again."
    mkdir "$dir"
  fi
  LOCK_DIR="$dir"
  printf '%s\n' "$$" > "$dir/pid"
}

# The password is handed to restic through the environment, never on a
# command line, so it does not show up in the list of running programs.
read_password() {
  [ -r "$PASSWORD_FILE" ] || die "You may not read $PASSWORD_FILE. Try again with sudo."
  RESTIC_PASSWORD="$(cat "$PASSWORD_FILE")"
  export RESTIC_PASSWORD
}

# Runs a small shell script inside the restic container, with the place of
# the backups and the password set. Inside, "r" is restic.
#
#   in_restic [docker run arguments ...] -- '<script>' [arguments ...]
in_restic() {
  local -a run
  local script
  # --init: so that Ctrl-C and "stop" reach restic and end it cleanly.
  run=(docker run --rm --init --hostname wren-backup -e RESTIC_PASSWORD)
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    run+=("$1")
    shift
  done
  shift
  script="$1"
  shift
  case "$PLACE" in
    /*)
      run+=(-v "$PLACE:/repo" -e RESTIC_REPOSITORY=/repo)
      ;;
    sftp:*)
      # The other computer's key is remembered the first time. If it ever
      # changes, the backup stops instead of sending data to a stranger.
      run+=(--mount "type=bind,source=$PWD/$SSH_DIR,target=/root/.ssh"
        -e "RESTIC_REPOSITORY=$PLACE"
        -e "WREN_SFTP_ARGS=-o BatchMode=yes -o StrictHostKeyChecking=accept-new")
      ;;
    *)
      run+=(-e "RESTIC_REPOSITORY=$PLACE")
      ;;
  esac
  # Lets config/backup.env carry what other kinds of storage need
  # (for S3: AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY).
  if [ -f "$SETTINGS_FILE" ]; then run+=(--env-file "$SETTINGS_FILE"); fi
  # shellcheck disable=SC2016  # this text is a script for the shell inside
  "${run[@]}" --entrypoint sh "$RESTIC_IMAGE" -c 'set -eu
r() {
  if [ -n "${WREN_SFTP_ARGS:-}" ]; then
    restic --no-cache -o "sftp.args=$WREN_SFTP_ARGS" "$@"
  else
    restic --no-cache "$@"
  fi
}
'"$script" sh "$@"
}

# One restic command:  restic_do [docker run arguments ...] -- <restic arguments ...>
restic_do() {
  local -a before
  before=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    before+=("$1")
    shift
  done
  shift
  # shellcheck disable=SC2016
  in_restic ${before[@]+"${before[@]}"} -- 'r "$@"' "$@"
}

# What is at the place the backups go to?
#   0  backups, and the password opens them
#   10 nothing there
#   12 the password is wrong
#   anything else: it cannot be reached
place_state() {
  local rc=0
  case "$PLACE" in
    /*) [ -d "$PLACE" ] || return 10 ;;
  esac
  restic_do -- cat config >/dev/null 2>"$LOG" || rc=$?
  return "$rc"
}

# For sftp: this server's own key for the other computer. Made once.
# Returns 1 when it was just made, so the caller can show what to do with it.
ensure_ssh_key() {
  if [ -f "$SSH_DIR/id_ed25519" ]; then return 0; fi
  mkdir -p "$SSH_DIR"
  chmod 700 "$SSH_DIR"
  docker run --rm --mount "type=bind,source=$PWD/$SSH_DIR,target=/k" \
    --entrypoint ssh-keygen "$RESTIC_IMAGE" -q -t ed25519 -N '' -C "wren-backup" -f /k/id_ed25519 \
    || die "Could not make a key for the other computer."
  return 1
}

show_ssh_key() {
  say ""
  say "The other computer does not let this server in yet."
  say "On the other computer, add this one line to the file ~/.ssh/authorized_keys"
  say "of the user the backups go to:"
  say ""
  say "  $(cat "$SSH_DIR/id_ed25519.pub")"
  say ""
}

# 1536000 -> "1.5 MB"
human_size() {
  awk -v b="$1" 'BEGIN {
    split("B KB MB GB TB", unit, " ")
    i = 1
    while (b >= 1000 && i < 5) { b /= 1000; i++ }
    if (i == 1) printf "%d %s", b, unit[i]; else printf "%.1f %s", b, unit[i]
  }'
}

# Seconds since 1970 -> "2026-12-23 03:30" on this computer's clock.
# (The first form is Linux, the second is macOS.)
show_time() {
  date -d "@$1" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$1" '+%Y-%m-%d %H:%M'
}

# jq code (run inside the container) that turns restic's time into seconds.
# shellcheck disable=SC2016
JQ_SECONDS='def seconds:
  sub("\\.[0-9]+"; "")
  | if test("Z$") then fromdateiso8601
    else capture("^(?<t>.*)(?<s>[+-])(?<h>[0-9]{2}):(?<m>[0-9]{2})$")
      | ((.t + "Z") | fromdateiso8601)
        - (if .s == "+" then 1 else -1 end) * ((.h | tonumber) * 3600 + (.m | tonumber) * 60)
    end;'

# Runs a jq program over the list of backups that can be restored.
#   query_backups '<jq program>'     ("seconds" is there to use in it)
query_backups() {
  # shellcheck disable=SC2016
  in_restic -- 'r snapshots --host wren --tag wren --json > /tmp/snapshots.json
jq -r "$1" /tmp/snapshots.json' "$JQ_SECONDS $1"
}
