#!/bin/bash
# Drives puer-daemon.sh through its states with stubbed pmset/ioreg, so nothing
# here touches the real machine's power settings or the installed control files.
# The daemon takes both directories from the environment, so no path rewriting
# is needed — only the poll interval is sped up.
#
# The two cases worth keeping honest:
#   "flag tampered with"  — set_ds used to cache the last value it wrote, so a
#                           paused Puer wrote disablesleep=0 once and never
#                           looked again.
#   "sleeps once"         — past the limit the loop used to call sleepnow every
#                           poll for as long as the lid stayed shut, cutting
#                           short every maintenance wake.

REPO="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON="${1:-$REPO/puer-daemon.sh}"
SCRATCH="$(mktemp -d)"; trap 'rm -rf "$SCRATCH"' EXIT
BIN="$SCRATCH/bin"; STATE="$SCRATCH/state"
CMD="$STATE/cmd"; STATUS="$STATE/status"
mkdir -p "$BIN" "$STATE" "$CMD" "$STATUS"
fails=0

cat > "$BIN/pmset" <<'EOF'
#!/bin/bash
[ "$1" = "-g" ] && { echo " SleepDisabled		$(cat "$STATE/ds")"; exit 0; }
[ "$1" = "sleepnow" ] && { echo SLEEPNOW >> "$STATE/calls"; exit 0; }
[ "$1" = "-a" ] && { echo "$3" > "$STATE/ds"; exit 0; }
EOF

cat > "$BIN/ioreg" <<'EOF'
#!/bin/bash
echo "    \"AppleClamshellState\" = $(cat "$STATE/lid")"
EOF
chmod +x "$BIN"/*

sed -e 's#/usr/bin/##g; s#/usr/sbin/##g' -e 's/^INTERVAL=15/INTERVAL=1/' \
    "$DAEMON" > "$SCRATCH/daemon.sh"
chmod +x "$SCRATCH/daemon.sh"

start_daemon() {
  PATH="$BIN:$PATH" STATE="$STATE" \
  PUER_CMD_DIR="$CMD" PUER_STATUS_DIR="$STATUS" \
  "$SCRATCH/daemon.sh" >/dev/null 2>&1 &
}

# Wait for the expected state rather than for a fixed number of seconds: this box
# can be busy enough that a poll takes seconds, and a wall-clock timeout then
# reports a failure that is really just the daemon not having been scheduled yet.
#
# $1 paused  $2 lid  $3 limit  $4 starting disablesleep  $5 settle secs
# $6 label   $7 want_ds  $8 want_sleepnow
run() {
  echo "$2" > "$STATE/lid"; echo "$4" > "$STATE/ds"; : > "$STATE/calls"
  echo "$3" > "$CMD/limit"
  [ "$1" = paused ] && touch "$CMD/paused" || rm -f "$CMD/paused"
  start_daemon
  local pid=$! deadline=$((SECONDS + 30))
  while [ "$SECONDS" -lt "$deadline" ]; do
    [ "$(cat "$STATE/ds")" = "$7" ] && break
    sleep 0.2
  done
  sleep "$5"          # let any further (unwanted) sleepnow calls show up
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  ds=$(cat "$STATE/ds"); sn=$(grep -c SLEEPNOW "$STATE/calls" 2>/dev/null; true); sn=${sn:-0}
  if [ "$ds" = "$7" ] && [ "$sn" = "$8" ]; then
    echo "PASS  $6 — disablesleep=$ds, sleepnow x$sn"
  else
    echo "FAIL  $6 — disablesleep=$ds (want $7), sleepnow x$sn (want $8)"; fails=$((fails + 1))
  fi
}

echo "daemon under test: $DAEMON"
echo
echo "active"
run active No  3600 0 2 "lid open              -> holds the Mac awake"      1 0
run active Yes 3600 0 2 "lid shut, under limit -> still awake, counting"    1 0
run active Yes 2    0 6 "lid shut, limit passed-> sleeps once, not once/15s" 0 1
echo
echo "paused"
run paused No  3600 1 2 "clears a flag left set by active mode"             0 0
run paused Yes 3600 0 3 "lid shut -> leaves it to macOS, never sleeps it"   0 0

# Tamper mid-run: the daemon is already paused and settled when something else
# sets disablesleep back to 1. It has to read the flag back to catch this.
echo No > "$STATE/lid"; echo 0 > "$STATE/ds"; : > "$STATE/calls"
echo 3600 > "$CMD/limit"; touch "$CMD/paused"
start_daemon
daemon_pid=$!
sleep 2; echo 1 > "$STATE/ds"
deadline=$((SECONDS + 30))
while [ "$SECONDS" -lt "$deadline" ]; do
  [ "$(cat "$STATE/ds")" = 0 ] && break
  sleep 0.2
done
kill "$daemon_pid" 2>/dev/null; wait "$daemon_pid" 2>/dev/null
ds=$(cat "$STATE/ds")
if [ "$ds" = 0 ]; then echo "PASS  flag set to 1 behind its back -> put back to 0 — disablesleep=$ds"
else echo "FAIL  flag set to 1 behind its back -> put back to 0 — disablesleep=$ds (want 0)"; fails=$((fails + 1)); fi

# A symlink in the command directory is untrusted input: root must not read
# through it. Point "limit" at a file holding a different number and check the
# daemon ignores it and falls back to the 3600 default.
echo "99" > "$STATE/planted"
rm -f "$CMD/limit" "$CMD/paused"; ln -s "$STATE/planted" "$CMD/limit"
echo Yes > "$STATE/lid"; echo 0 > "$STATE/ds"; : > "$STATE/calls"
start_daemon
daemon_pid=$!
sleep 4
kill "$daemon_pid" 2>/dev/null; wait "$daemon_pid" 2>/dev/null
limit_seen=$(cut -d';' -f3 "$STATUS/status" 2>/dev/null)
rm -f "$CMD/limit"
if [ "$limit_seen" = 3600 ]; then echo "PASS  symlinked limit ignored — limit=$limit_seen"
else echo "FAIL  symlinked limit followed — limit=$limit_seen (want 3600)"; fails=$((fails + 1)); fi

# Status must land in the root-owned directory, not somewhere the user can swap.
if [ -f "$STATUS/status" ] && [ ! -L "$STATUS/status" ]; then
  echo "PASS  status written to its own directory — $(cat "$STATUS/status")"
else
  echo "FAIL  status file missing or a symlink"; fails=$((fails + 1))
fi

echo
[ "$fails" = 0 ] && echo "all passed" || echo "$fails failed"
exit $((fails > 0))
