#!/bin/bash
#
# Puer daemon — keeps the Mac awake while the lid is open, and lets it
# sleep a set time after the lid is closed.
#
#   lid open            -> disablesleep 1 (never sleeps, display dims on its own)
#   lid closed < limit  -> disablesleep 1 (counting down)
#   lid closed = limit  -> disablesleep 0 + sleepnow (sleeps)
#   lid reopened        -> timer reset
#
# Controlled by the menu bar app via files in /Users/Shared:
#   .puer-paused  — if present, Puer is OFF (normal sleep behaviour)
#   .puer-limit   — seconds to wait after the lid closes (overrides default)
#   .puer-status  — daemon writes state here for the menu (state;closed;limit;mode)

DEFAULT_LIMIT=3600   # seconds after lid close before sleeping (3600 = 1 hour)
INTERVAL=15          # poll period / countdown resolution, seconds

PAUSE_FLAG="/Users/Shared/.puer-paused"
LIMIT_FILE="/Users/Shared/.puer-limit"
STATUS_FILE="/Users/Shared/.puer-status"

closed=0

# Read the flag back from the system instead of remembering what we last wrote.
# A cached value goes stale the moment anything else touches disablesleep, and a
# paused Puer — which writes 0 once and then only ever takes the pause branch —
# would never notice the Mac had been left unable to sleep.
read_ds() {
  /usr/bin/pmset -g 2>/dev/null | /usr/bin/awk '/SleepDisabled/{print $2; exit}'
}

set_ds() {
  if [ "$(read_ds)" != "$1" ]; then
    /usr/bin/pmset -a disablesleep "$1"
  fi
}

write_status() {
  echo "$1;$2;$3;$4" > "$STATUS_FILE" 2>/dev/null
  chmod 666 "$STATUS_FILE" 2>/dev/null
}

while true; do
  LIMIT=$DEFAULT_LIMIT
  if [ -f "$LIMIT_FILE" ]; then
    v=$(cat "$LIMIT_FILE" 2>/dev/null)
    case "$v" in (''|*[!0-9]*) ;; (*) LIMIT=$v ;; esac
  fi

  lid=$(/usr/sbin/ioreg -r -k AppleClamshellState -d 1 \
        | /usr/bin/awk -F'= ' '/AppleClamshellState/{gsub(/ /,"",$2);print $2; exit}')

  if [ -f "$PAUSE_FLAG" ]; then
    set_ds 0
    closed=0
    write_status "$lid" 0 "$LIMIT" "paused"
    sleep "$INTERVAL"
    continue
  fi

  if [ "$lid" = "Yes" ]; then
    closed=$((closed + INTERVAL))
    if [ "$closed" -ge "$LIMIT" ]; then
      write_status closed "$closed" "$LIMIT" "sleeping"
      set_ds 0
      /usr/bin/pmset sleepnow
    else
      set_ds 1
      write_status closed "$closed" "$LIMIT" "active"
    fi
  else
    closed=0
    set_ds 1
    write_status open 0 "$LIMIT" "active"
  fi

  sleep "$INTERVAL"
done
