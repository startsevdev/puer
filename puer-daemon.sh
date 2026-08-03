#!/bin/bash
#
# Puer daemon — keeps the Mac awake while the lid is open, and lets it
# sleep a set time after the lid is closed.
#
#   lid open            -> disablesleep 1 (never sleeps, display dims on its own)
#   lid closed < limit  -> disablesleep 1 (counting down)
#   lid closed = limit  -> disablesleep 0 + sleepnow, once (sleeps)
#   lid reopened        -> timer reset
#
# The control channel is split by direction, because this runs as root:
#
#   commands (user -> root)  ~/Library/Application Support/Puer/{paused,limit}
#       in the console user's own home, mode 0700. Another account on the Mac
#       cannot switch Puer off or change the delay behind the owner's back.
#
#   status   (root -> user)  /Library/Application Support/Puer/status
#       a root-owned directory, so nothing unprivileged can put a symlink in the
#       way and have root truncate — and chmod — an arbitrary file. Written
#       atomically via a temp file in the same directory.
#
# Both used to live in /Users/Shared, which is world-writable. Any process
# running as the user could replace .puer-status with a symlink to, say, this
# very script and get root to blank it and make it world-writable: a password-
# free path to root. Do not move the control files back there.

DEFAULT_LIMIT=3600   # seconds after lid close before sleeping (3600 = 1 hour)
INTERVAL=15          # poll period / countdown resolution, seconds

# Overridable so tests can point the daemon at a scratch directory.
STATUS_DIR="${PUER_STATUS_DIR:-/Library/Application Support/Puer}"
STATUS_FILE="$STATUS_DIR/status"

closed=0
slept=0

# Whoever is actually at the keyboard. At the login window this is root or
# _windowserver, and then there is nobody to take settings from.
console_user() {
  local u
  u=$(/usr/bin/stat -f%Su /dev/console 2>/dev/null)
  case "$u" in (''|root|_*) return 1 ;; esac
  printf '%s' "$u"
}

cmd_dir() {
  [ -n "$PUER_CMD_DIR" ] && { printf '%s' "$PUER_CMD_DIR"; return 0; }
  local u home
  u=$(console_user) || return 1
  home=$(/usr/bin/dscl . -read "/Users/$u" NFSHomeDirectory 2>/dev/null \
         | /usr/bin/awk '{print $2}')
  [ -n "$home" ] && [ -d "$home" ] || return 1
  printf '%s/Library/Application Support/Puer' "$home"
}

# The command files sit in a directory the user can write, so treat them as
# untrusted input: a symlink there would make root read through to a path it has
# no business opening.
safe_file() {
  [ -f "$1" ] && [ ! -L "$1" ]
}

read_ds() {
  /usr/bin/pmset -g 2>/dev/null | /usr/bin/awk '/SleepDisabled/{print $2; exit}'
}

# Read the flag back from the system instead of remembering what we last wrote.
# A cached value goes stale the moment anything else touches disablesleep, and a
# paused Puer — which writes 0 once and then only ever takes the pause branch —
# would never notice the Mac had been left unable to sleep.
set_ds() {
  if [ "$(read_ds)" != "$1" ]; then
    /usr/bin/pmset -a disablesleep "$1"
  fi
}

write_status() {
  [ -d "$STATUS_DIR" ] || /bin/mkdir -p "$STATUS_DIR" 2>/dev/null || return
  local tmp="$STATUS_DIR/.status.$$"
  printf '%s;%s;%s;%s\n' "$1" "$2" "$3" "$4" > "$tmp" 2>/dev/null || return
  /bin/chmod 644 "$tmp" 2>/dev/null
  /bin/mv -f "$tmp" "$STATUS_FILE" 2>/dev/null
}

while true; do
  LIMIT=$DEFAULT_LIMIT
  paused=0

  if dir=$(cmd_dir); then
    if safe_file "$dir/limit"; then
      v=$(/bin/cat "$dir/limit" 2>/dev/null)
      case "$v" in (''|*[!0-9]*) ;; (*) LIMIT=$v ;; esac
    fi
    # -e, not -f: an empty flag file is the normal case, but so is a broken
    # symlink left behind, and either way the user asked for off.
    [ -e "$dir/paused" ] && paused=1
  fi

  lid=$(/usr/sbin/ioreg -r -k AppleClamshellState -d 1 \
        | /usr/bin/awk -F'= ' '/AppleClamshellState/{gsub(/ /,"",$2);print $2; exit}')

  if [ "$paused" = 1 ]; then
    set_ds 0
    closed=0
    slept=0
    write_status "$lid" 0 "$LIMIT" "paused"
    sleep "$INTERVAL"
    continue
  fi

  if [ "$lid" = "Yes" ]; then
    closed=$((closed + INTERVAL))
    if [ "$closed" -ge "$LIMIT" ]; then
      write_status closed "$closed" "$LIMIT" "sleeping"
      set_ds 0
      # Ask once per lid-close episode. Firing every INTERVAL instead meant any
      # maintenance wake was cut short 15 s later, for as long as the lid stayed
      # shut — one log held 30k of these calls.
      if [ "$slept" = 0 ]; then
        slept=1
        /usr/bin/pmset sleepnow
      fi
    else
      set_ds 1
      write_status closed "$closed" "$LIMIT" "active"
    fi
  else
    closed=0
    slept=0
    set_ds 1
    write_status open 0 "$LIMIT" "active"
  fi

  sleep "$INTERVAL"
done
