#!/bin/bash
# Checks the menu the app would show, for each state, against a scratch copy of
# the shared files — the real /Users/Shared settings are never touched.
#
# What matters here is that there is exactly ONE control: the row that is ticked
# has to follow the state on its own, with no separate on/off switch to
# contradict it.

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SCRATCH="$(mktemp -d)"; trap 'rm -rf "$SCRATCH"' EXIT
BIN="$SCRATCH/Puer"
fails=0

swiftc -O "$REPO/menubar/main.swift" -o "$BIN" -framework AppKit || exit 1

dump() {   # $1 paused?  $2 limit
  [ "$1" = paused ] && touch "$SCRATCH/.puer-paused" || rm -f "$SCRATCH/.puer-paused"
  echo "$2" > "$SCRATCH/.puer-limit"
  PUER_SHARED="$SCRATCH" "$BIN" --dump-menu
}

check() {  # $1 label  $2 expected-ticked-row  $3 paused?  $4 limit
  local out ticked
  out="$(dump "$3" "$4")"
  ticked="$(echo "$out" | grep '^\[x\]' | sed 's/^\[x\] //')"
  if [ "$ticked" = "$2" ]; then
    echo "PASS  $1 — ticked: $ticked"
  else
    echo "FAIL  $1 — ticked: '${ticked:-nothing}' (want '$2')"; fails=$((fails + 1))
  fi
}

echo "one list, one tick"
check "off                -> Off is the ticked row" "Off — sleep as usual"  paused 7200
check "on, 2 h            -> the delay is ticked"   "2 hours"               active 7200
check "on, 15 m"                                    "15 minutes"            active 900
check "on, never"                                   "Never sleep"           active 315360000

echo
echo "the menu itself"
menu="$(dump active 3600)"

want() {   # $1 description  $2 grep pattern
  if echo "$menu" | grep -q "$2"; then echo "PASS  $1"
  else echo "FAIL  $1 — not in the menu"; fails=$((fails + 1)); fi
}
absent() {
  if echo "$menu" | grep -q "$2"; then echo "FAIL  $1 — still in the menu"; fails=$((fails + 1))
  else echo "PASS  $1"; fi
}

want   "Open Puer Window is offered"        'Open Puer Window'
want   "Quit is offered"                    'Quit Puer'
want   "Off is one of the choices"          'Off — sleep as usual'
absent "no separate Keep awake switch"      'Keep awake'
absent "no delay submenu to dig through"    'Sleep after lid closes'
# Both grey, unclickable rows are gone: the menu is the choices and nothing else.
absent "no status line above the choices"   'staying awake'
absent "no caption above the choices"       'Sleep after closing the lid'

# Exactly one row ticked — two would mean the switch/delay split is back.
n="$(echo "$menu" | grep -c '^\[x\]')"
if [ "$n" = 1 ]; then echo "PASS  exactly one row is ticked"
else echo "FAIL  $n rows ticked (want 1)"; fails=$((fails + 1)); fi

echo
[ "$fails" = 0 ] && echo "all passed" || echo "$fails failed"
exit $((fails > 0))
