#!/usr/bin/env bash
# Backs up your team's Wren server: every chat, file, doc and task, the
# accounts, the HTTPS certificate and the server's own secrets. All of it
# goes into one place, locked with the backup password.
#
#   ./backup.sh              back up now
#   ./backup.sh status       when was the last good backup? Fails if it is too old.
#   ./backup.sh list         the backups that are kept
#   ./backup.sh check        read every backup back and check that it is whole
#   ./backup.sh choose       pick where the backups go: it asks, and this server is the usual answer
#   ./backup.sh to <place>   the same without questions: send the backups to <place> from now on
#   ./backup.sh schedule     back up every night (setup.sh does this for you)
#   ./backup.sh restic ...   anything else restic can do with your backups
#
# To get everything back on a new computer: ./restore.sh
# More in README.md, "Back up and restore".
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=backup-lib.sh
. ./backup-lib.sh

# Every backup that can be restored has this label.
TAG="wren"
# The first, rough copy made while the server is still on. It only saves
# time for the real one, and is removed right after.
WARM_TAG="wren-warm"
# The real copy has this label until restic says that all of it was read.
# Only then it becomes "wren". So a half-made copy is never taken for a
# backup, also not when the run is killed at a bad moment.
NEW_TAG="wren-new"
# "status" fails when the newest backup is older than this many hours.
MAX_AGE_HOURS=36

KEEP_DAILY=7
KEEP_WEEKLY=4
STEP=""
MOUNTS=()

load_settings() {
  PLACE="$(setting WREN_BACKUP_TO "$DEFAULT_PLACE")"
  KEEP_DAILY="$(setting WREN_BACKUP_KEEP_DAILY 7)"
  KEEP_WEEKLY="$(setting WREN_BACKUP_KEEP_WEEKLY 4)"
  case "$KEEP_DAILY$KEEP_WEEKLY" in
    '' | *[!0-9]*) die "WREN_BACKUP_KEEP_DAILY and WREN_BACKUP_KEEP_WEEKLY in $SETTINGS_FILE must be numbers." ;;
  esac
}

# Makes the backup password the first time, and shows it once.
ensure_password() {
  local raw password
  if [ -s "$PASSWORD_FILE" ]; then return 0; fi
  mkdir -p config
  raw="$(openssl rand -base64 192 | tr -dc 'A-HJ-NP-Z2-9' | cut -c1-24)"
  [ "${#raw}" -eq 24 ] || die "Could not make a password. Is openssl installed?"
  password="$(printf '%s' "$raw" | sed 's/..../&-/g; s/-$//')"
  (umask 077 && printf '%s\n' "$password" > "$PASSWORD_FILE")
  say ""
  say "=================================================================="
  say "  Backup password:   $password"
  say ""
  say "  Write it down now and keep it somewhere that is NOT this server:"
  say "  a password manager, or paper in a safe place."
  say "  Without it nobody can open the backups. Not even you."
  say "  (While this server lives, it is also in $PASSWORD_FILE.)"
  say "=================================================================="
  say ""
}

# Opens the place the backups go to. Makes it if this is the first time.
open_place() {
  local rc=0
  place_state || rc=$?
  case "$rc" in
    0) ;;
    10)
      if [ -f "$READY_FILE" ] && [ "$(cat "$READY_FILE")" = "$PLACE" ]; then
        die "There are no backups at $PLACE, but they were there before.
If it is a disk: is it plugged in and mounted?
To start new backups there anyway, run: ./backup.sh to $PLACE"
      fi
      say "Nothing at $PLACE yet. Making a new, locked place for the backups ..."
      restic_do -- init >"$LOG" 2>&1 || die_with_log "Could not make it."
      ;;
    12) die "The password in $PASSWORD_FILE does not open the backups at $PLACE." ;;
    *) die_with_log "Cannot reach $PLACE." ;;
  esac
  say "$PLACE" | put_file "$READY_FILE"
}

# A small note that goes into every backup with the settings: when it was
# made and with which versions of the server parts. Handy if a restore ever
# goes wrong.
write_info() {
  {
    say "Wren backup, made $(date -u '+%Y-%m-%d %H:%M') UTC"
    say "Wren version: $(git rev-parse --short HEAD 2>/dev/null || say unknown)"
    say ""
    docker compose images 2>/dev/null || true
  } | put_file config/backup-info.txt
}

# What restic gets to see. The volumes are mounted read-only.
data_mounts() {
  local part volume file
  MOUNTS=(--mount "type=bind,source=$PWD/config,target=/in/config,readonly")
  for part in $PARTS; do
    volume="$(volume_of "$part")"
    if [ -n "$volume" ]; then
      MOUNTS+=(--mount "type=volume,source=$volume,target=/data/$part,readonly")
    elif [ "$part" != "proxy_data" ]; then
      die "This server has no data yet (no Docker volume for \"$part\"). Start it first: docker compose up -d"
    fi
  done
  for file in .env compose.override.yml; do
    if [ -f "$file" ]; then
      MOUNTS+=(--mount "type=bind,source=$PWD/$file,target=/in/files/$file,readonly")
    fi
  done
}

# Runs inside the container. The settings are copied in first: they are a few
# small files, and restic cannot read straight from a Mac's shared folder.
# shellcheck disable=SC2016
COPY_SCRIPT='mkdir -p /data/config
cp -a /in/config/. /data/config/
if [ -d /in/files ]; then
  mkdir -p /data/files
  cp -a /in/files/. /data/files/
fi
r backup --host wren --tag "$1" /data'

# The parts we have to stop, if they are on right now.
running_parts() {
  local on part found=""
  on="$(docker compose ps --status running --status restarting --services 2>/dev/null || true)"
  for part in $STOP_FOR_COPY; do
    if printf '%s\n' "$on" | grep -qx "$part"; then found="$found $part"; fi
  done
  printf '%s' "${found# }"
}

# True when the backups sit on the same disk as the server's data.
on_the_same_disk() {
  local docker_dir a b
  case "$PLACE" in /*) ;; *) return 1 ;; esac
  docker_dir="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)"
  if [ -z "$docker_dir" ] || [ ! -d "$docker_dir" ] || [ ! -d "$PLACE" ]; then return 1; fi
  a="$(df -P "$PLACE" 2>/dev/null | awk 'NR == 2 { print $1 }')"
  b="$(df -P "$docker_dir" 2>/dev/null | awk 'NR == 2 { print $1 }')"
  [ -n "$a" ] && [ "$a" = "$b" ]
}

# Runs when the script ends. If a backup run ended with an error, the reason
# is kept for "status".
note_the_end() {
  if [ "$1" -ne 0 ] && [ -n "$STEP" ] && [ -d config ]; then
    say "$(date '+%Y-%m-%d %H:%M'), while $STEP" | put_file "$PROBLEM_FILE" 2>/dev/null
  fi
}

cmd_backup() {
  local rc running t0 off
  [ -d config ] || die "There is no config/ folder here. Run ./setup.sh first, or ./restore.sh to bring a backup back."
  need_docker
  find_project
  take_lock
  ensure_password
  read_password
  load_settings
  AT_EXIT=note_the_end

  STEP="opening the place the backups go to"
  open_place
  write_info
  data_mounts
  say "Backing up to $PLACE"
  # Clears what a run that was killed left behind: its lock (never one that
  # is in use) and its unfinished copies.
  restic_do -- unlock >/dev/null 2>&1 || true
  restic_do -- forget --host wren --tag "$WARM_TAG" --tag "$NEW_TAG" --unsafe-allow-remove-all >"$LOG" 2>&1 \
    || die_with_log "Could not tidy up at $PLACE."

  running="$(running_parts)"
  if [ -n "$running" ]; then
    # Two steps keep the pause short. Step one copies everything new while
    # the server is on. Step two, with the server off, only has to look at
    # what changed in the minutes between.
    STEP="copying what is new"
    say "Copying what is new. The server stays on ..."
    rc=0
    in_restic "${MOUNTS[@]}" -- "$COPY_SCRIPT" "$WARM_TAG" >"$LOG" 2>&1 || rc=$?
    # 3 means a file went away while it was read. That is normal on a server
    # that is on. The next step reads everything again with the server off.
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ]; then
      die_with_log "The copy failed. Nothing was saved this time."
    fi

    STEP="taking the backup"
    say "Taking the backup. The server is off for a moment ..."
    t0="$(date +%s)"
    STOPPED="$running"
    # shellcheck disable=SC2086  # a list of names, one word each
    docker compose stop $running >"$LOG" 2>&1 || die_with_log "Could not stop the server."
  else
    STEP="taking the backup"
    say "The server is not running. Taking the backup ..."
  fi

  in_restic "${MOUNTS[@]}" -- "$COPY_SCRIPT" "$NEW_TAG" >"$LOG" 2>&1 \
    || die_with_log "The backup failed. Nothing was saved this time."

  if [ -n "$STOPPED" ]; then
    # shellcheck disable=SC2086
    docker compose start $STOPPED >"$LOG" 2>&1 || die_with_log "The backup is made, but the server did not start again."
    STOPPED=""
    off="$(($(date +%s) - t0))"
    say "The server is on again. It was off for about $off s."
  fi

  STEP="marking the backup as good"
  restic_do -- tag --host wren --tag "$NEW_TAG" --set "$TAG" >"$LOG" 2>&1 \
    || die_with_log "The copy is made, but it could not be marked as a good backup."

  STEP="removing old backups"
  restic_do -- forget --host wren --tag "$WARM_TAG" --unsafe-allow-remove-all >"$LOG" 2>&1 \
    || die_with_log "The backup is made, but tidying up failed."
  restic_do -- forget --host wren --tag "$TAG" --group-by '' \
    --keep-daily "$KEEP_DAILY" --keep-weekly "$KEEP_WEEKLY" --prune >"$LOG" 2>&1 \
    || die_with_log "The backup is made, but old backups could not be removed."

  STEP="checking the backup"
  say "Checking the backup ..."
  case "$PLACE" in
    /* | sftp:*)
      # Each night one seventh of everything is read back and checked, so in
      # a week all of it is. This finds a disk that is going bad.
      restic_do -- check --read-data-subset "$(date +%u)/7" >"$LOG" 2>&1 \
        || die_with_log "THE CHECK OF THE BACKUPS AT $PLACE FAILED. Do not count on them until ./backup.sh check says all is good."
      ;;
    *)
      # Reading data back from paid storage can cost money, so only the
      # structure is checked. "./backup.sh check" reads everything.
      restic_do -- check >"$LOG" 2>&1 \
        || die_with_log "THE CHECK OF THE BACKUPS AT $PLACE FAILED. Do not count on them until ./backup.sh check says all is good."
      ;;
  esac

  if [ -n "$running" ]; then
    STEP="looking if the server is still on"
    sleep 2
    [ "$(running_parts)" = "$running" ] \
      || die "The backup is made, but the server is not running as before. Look at: docker compose ps"
  fi

  STEP=""
  rm -f "$PROBLEM_FILE"
  say "Done. Keeping $KEEP_DAILY daily and $KEEP_WEEKLY weekly backups at $PLACE"
  if on_the_same_disk; then
    say ""
    say "Mind: these backups are on the same disk as the server. If that disk dies,"
    say "they die with it. Send them somewhere else:  ./backup.sh to <place>"
    say "(see README.md, \"Back up and restore\")."
  fi
}

cmd_status() {
  local out rc=0 count newest id bytes all age bad=0 unit next
  need_docker
  find_project
  load_settings
  if [ ! -s "$PASSWORD_FILE" ]; then
    say "No backup has been made yet. Make one now: ./backup.sh"
    exit 1
  fi
  read_password
  place_state || rc=$?
  case "$rc" in
    0) ;;
    10)
      say "Backups go to:      $PLACE"
      if [ -f "$READY_FILE" ] && [ "$(cat "$READY_FILE")" = "$PLACE" ]; then
        say "THERE ARE NO BACKUPS THERE, but they were there before."
        say "If it is a disk: is it plugged in and mounted?"
      else
        say "No backup has been made yet. Make one now: ./backup.sh"
      fi
      exit 1
      ;;
    12) die "The password in $PASSWORD_FILE does not open the backups at $PLACE." ;;
    *) die_with_log "Cannot reach $PLACE." ;;
  esac
  # How many there are, then the newest one: when, its id, how big.
  # shellcheck disable=SC2016  # jq code, not shell
  out="$(query_backups 'if length == 0 then "0 0 - 0"
    else (sort_by(.time) | last) as $s
      | "\(length) \($s.time | seconds) \($s.short_id) \($s.summary.total_bytes_processed // 0)"
    end' 2>"$LOG")" || die_with_log "Could not read the backups at $PLACE."
  # shellcheck disable=SC2086  # four words on one line
  set -- $out
  count="$1" newest="$2" id="$3" bytes="$4"
  # shellcheck disable=SC2016
  all="$(in_restic -- 'r stats --mode raw-data --json | jq -r .total_size' 2>"$LOG")" \
    || die_with_log "Could not read the backups at $PLACE."

  say "Backups go to:      $PLACE"
  if [ "$count" -eq 0 ]; then
    say "Last good backup:   NONE. Make one now: ./backup.sh"
    bad=1
  else
    age="$((($(date +%s) - newest) / 60))"
    if [ "$age" -lt 120 ]; then unit="$age minutes ago"; else unit="$((age / 60)) hours ago"; fi
    say "Last good backup:   $(show_time "$newest")  ($unit, id $id, $(human_size "$bytes"))"
    say "Backups kept:       $count  ($(human_size "$all") in all)"
    if [ "$age" -gt "$((MAX_AGE_HOURS * 60))" ]; then
      say "TOO OLD: the last good backup is more than $MAX_AGE_HOURS hours old."
      bad=1
    fi
  fi
  if [ -s "$PROBLEM_FILE" ]; then
    say "THE LAST RUN FAILED: $(cat "$PROBLEM_FILE")"
    bad=1
  fi
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    if systemctl is-enabled "$PROJECT-backup.timer" >/dev/null 2>&1; then
      next="$(systemctl show "$PROJECT-backup.timer" -p NextElapseUSecRealtime --value 2>/dev/null || true)"
      say "Nightly backup:     on${next:+, next run $next}"
    else
      say "Nightly backup:     OFF. Turn it on: sudo ./backup.sh schedule"
    fi
  fi
  if on_the_same_disk; then
    say "Mind: the backups are on the same disk as the server. See README.md."
  fi
  exit "$bad"
}

cmd_list() {
  need_docker
  find_project
  load_settings
  [ -s "$PASSWORD_FILE" ] || die "No backup has been made yet. Make one now: ./backup.sh"
  read_password
  say "id        made (UTC)           size"
  # shellcheck disable=SC2016  # jq code, not shell
  query_backups 'sort_by(.time) | .[]
    | "\(.short_id) \(.time | sub("\\.[0-9]+"; "") | sub("T"; " ") | sub("Z$"; "")) \(.summary.total_bytes_processed // 0)"' 2>"$LOG" \
    | while read -r id day clock bytes; do
      say "$id  $day $clock  $(human_size "$bytes")"
    done || die_with_log "Could not read the backups at $PLACE."
}

cmd_check() {
  need_docker
  find_project
  load_settings
  [ -s "$PASSWORD_FILE" ] || die "No backup has been made yet. Make one now: ./backup.sh"
  read_password
  say "Reading every backup at $PLACE back and checking it. This can take a while ..."
  restic_do -- check --read-data >"$LOG" 2>&1 \
    || die_with_log "THE CHECK OF THE BACKUPS AT $PLACE FAILED. They may be damaged. Do not count on them."
  say "All good. Every backup is whole and can be read with the password."
}

# Checks <place> and makes it the place the backups go to from now on.
# For another computer this server needs a key that it knows. Returns 1 when
# that key was just made, and 2 when the other computer cannot be reached:
# then it has shown what to do there, and nothing was changed.
use_place() {
  local place="$1" rc=0
  [ -d config ] || die "There is no config/ folder here. Run ./setup.sh first."
  case "$place" in
    sftp:*)
      need_docker
      find_project
      ensure_password
      read_password
      PLACE="$place"
      if ! ensure_ssh_key; then
        show_ssh_key
        return 1
      fi
      place_state || rc=$?
      if [ "$rc" -ne 0 ] && [ "$rc" -ne 10 ] && [ "$rc" -ne 12 ]; then
        show_ssh_key
        return 2
      fi
      ;;
  esac
  PLACE="$place"
  set_setting WREN_BACKUP_TO "$PLACE"
  rm -f "$READY_FILE"
}

cmd_to() {
  local place="${1:-}" rc=0
  case "$place" in
    /* | *:*) ;;
    *) die "usage: $0 to <place>
A place is a full path, like /mnt/backup-disk/wren,
or another computer, like sftp:backup@192.168.1.20:wren-backups
To be asked instead:  $0 choose" ;;
  esac
  use_place "$place" || rc=$?
  case "$rc" in
    0) ;;
    1)
      say "Then run this again:  $0 to $place"
      exit 1
      ;;
    *) die_with_log "Then run this again:  $0 to $place" ;;
  esac
  say "From now on the backups go to $PLACE"
  cmd_backup
}

# Asks where the backups should go. This server is the usual answer.
#
#   choose           ask, and make a backup at the new place right away
#   choose --first   for setup.sh: ask only when nobody chose yet, and make
#                    no backup now (the server may not be started yet)
cmd_choose() {
  local first="" chosen="" now answer who folder path place rc=0
  if [ "${1:-}" = "--first" ]; then first=1; fi
  [ -d config ] || die "There is no config/ folder here. Run ./setup.sh first."
  if [ -f "$SETTINGS_FILE" ] && grep -q '^WREN_BACKUP_TO=' "$SETTINGS_FILE"; then chosen=1; fi
  if [ -n "$first" ] && [ -n "$chosen" ]; then return 0; fi
  now="$(setting WREN_BACKUP_TO "$DEFAULT_PLACE")"

  say ""
  say "Where should the backups go?"
  say ""
  say "  1  This server, in the folder $DEFAULT_PLACE"
  say "  2  Another computer, over ssh"
  say "  3  A disk, or another folder on this server"
  say ""
  if [ -n "$chosen" ]; then
    say "Now they go to: $now"
    printf 'Type 1, 2 or 3 and press Enter. Enter alone changes nothing: '
  else
    printf 'Type 1, 2 or 3 and press Enter. Enter alone means 1, this server: '
  fi
  read -r answer || answer=""
  say ""
  case "$answer" in
    "")
      if [ -n "$chosen" ]; then
        say "Nothing changed. The backups go to: $now"
        return 0
      fi
      place="$DEFAULT_PLACE"
      ;;
    1) place="$DEFAULT_PLACE" ;;
    2)
      printf 'The other computer, as user@address (like backup@192.168.1.20): '
      read -r who || who=""
      case "$who" in
        *[[:space:]:]* | *@ | @*) die "That is not user@address. Nothing changed." ;;
        *@*) ;;
        *) die "That is not user@address. Nothing changed." ;;
      esac
      printf 'The folder for the backups there. Enter alone means wren-backups: '
      read -r folder || folder=""
      say ""
      place="sftp:$who:${folder:-wren-backups}"
      ;;
    3)
      printf 'The full path of the folder (like /mnt/backup-disk/wren): '
      read -r path || path=""
      say ""
      case "$path" in
        / | /*:* | /*[[:space:]]*) die "That path cannot be used (no \":\" and no spaces). Nothing changed." ;;
        /*) place="$path" ;;
        *) die "A full path starts with \"/\". Nothing changed." ;;
      esac
      ;;
    *) die "Type 1, 2 or 3. Nothing changed." ;;
  esac

  use_place "$place" || rc=$?
  if [ "$rc" -ne 0 ]; then
    say "Until the other computer lets this server in, the backups go to: $now"
    if [ -n "$first" ]; then
      say "When that line is added there, run:  $0 to $place"
      return 0
    fi
    if [ "$rc" -eq 1 ]; then
      say "When that line is added there, run:  $0 to $place"
      exit 1
    fi
    die_with_log "When that line is added there, run:  $0 to $place"
  fi

  if [ "$place" = "$DEFAULT_PLACE" ]; then
    say "The backups go to this server: $place"
    say "Mind: if this server's disk dies, the backups die with it."
    say "To send them somewhere else later:  $0 choose"
  else
    say "From now on the backups go to $place"
  fi
  if [ -n "$first" ]; then return 0; fi
  cmd_backup
}

cmd_schedule() {
  local at="${1:-03:30}" hour minute here unit
  case "$at" in
    [01][0-9]:[0-5][0-9] | 2[0-3]:[0-5][0-9]) ;;
    *) die "usage: $0 schedule [HH:MM]   (the time of night, like 03:30)" ;;
  esac
  hour="${at%:*}"
  minute="${at#*:}"
  here="$(pwd -P)"
  [ -d config ] || die "There is no config/ folder here. Run ./setup.sh first."
  ensure_password

  if ! command -v systemctl >/dev/null 2>&1 || [ ! -d /run/systemd/system ]; then
    say "This computer has no systemd, so the nightly backup is not turned on by itself."
    say "Add this line to root's crontab (sudo crontab -e):"
    say ""
    say "  $((10#$minute)) $((10#$hour)) * * * \"$here/backup.sh\" >> /var/log/wren-backup.log 2>&1"
    say ""
    return 0
  fi

  if [ "$(id -u)" -ne 0 ]; then
    # With sudo that does not ask for a password, do it right away.
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo "$here/backup.sh" schedule "$at"
      return
    fi
    say "Turning on the nightly backup needs root. Run this once:"
    say ""
    say "  sudo \"$here/backup.sh\" schedule $at"
    say ""
    return 0
  fi

  case "$here" in
    *[\"\\%\$]* | *$'\n'*) die "The folder name $here has a character systemd cannot take. Move the server folder and try again." ;;
  esac
  need_docker
  find_project
  unit="$PROJECT-backup"
  cat > "/etc/systemd/system/$unit.service" <<UNIT
# Made by $here/backup.sh schedule. Run it again to change it.
[Unit]
Description=Wren backup ($here)
Wants=docker.service
After=docker.service

[Service]
Type=oneshot
Environment=HOME=/root
WorkingDirectory=$here
ExecStart="$here/backup.sh"
UNIT
  cat > "/etc/systemd/system/$unit.timer" <<UNIT
# Made by $here/backup.sh schedule. Run it again to change it.
[Unit]
Description=Wren backup, every night ($here)

[Timer]
OnCalendar=*-*-* $hour:$minute:00
# If the computer was off at that time, run when it is on again.
Persistent=true

[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload
  systemctl enable --now "$unit.timer" >/dev/null 2>&1 \
    || die "Could not turn on the timer. Look at: systemctl status $unit.timer"
  say "The nightly backup is on: every night at $at by this computer's clock."
  say "See how it went:  ./backup.sh status    or    journalctl -u $unit"
}

cmd_restic() {
  need_docker
  find_project
  load_settings
  [ -s "$PASSWORD_FILE" ] || die "No backup has been made yet. Make one now: ./backup.sh"
  read_password
  restic_do -- "$@"
}

start_up
case "${1:-backup}" in
  backup) cmd_backup ;;
  status) cmd_status ;;
  list) cmd_list ;;
  check) cmd_check ;;
  choose) shift; cmd_choose "$@" ;;
  to) shift; cmd_to "$@" ;;
  schedule) shift; cmd_schedule "$@" ;;
  restic) shift; cmd_restic "$@" ;;
  *)
    sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
