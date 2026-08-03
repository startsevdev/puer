#!/bin/bash
#
# Installs the Puer daemon (the part that needs root).
# Run:  sudo ./install.sh

set -e
DIR="$(cd "$(dirname "$0")" && pwd)"

if [ "$EUID" -ne 0 ]; then
  echo "Run with admin rights:  sudo ./install.sh"
  exit 1
fi

# Clean up any previous version (old project name)
launchctl bootout system /Library/LaunchDaemons/com.user.lidsleepwatcher.plist 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.user.lidsleepwatcher.plist /Library/Scripts/lid-sleep-watcher.sh

echo "==> Installing daemon script..."
install -m 755 -o root -g wheel "$DIR/puer-daemon.sh" /Library/Scripts/puer-daemon.sh

# Status goes in a root-owned directory: the daemon writes it as root, and if an
# unprivileged process could swap the file for a symlink it would get root to
# truncate whatever it pointed at. 755 so the menu bar app can still read it.
echo "==> Preparing status directory..."
install -d -m 755 -o root -g wheel "/Library/Application Support/Puer"

# Older versions kept the control files in world-writable /Users/Shared, which
# is exactly the hole above. Carry the delay over, then take them out.
OLD_SHARED_LIMIT="/Users/Shared/.puer-limit"
if [ -f "$OLD_SHARED_LIMIT" ] && [ -n "${SUDO_USER:-}" ]; then
  OLD_HOME=$(eval echo "~$SUDO_USER")
  NEW_CMD_DIR="$OLD_HOME/Library/Application Support/Puer"
  install -d -m 700 -o "$SUDO_USER" "$NEW_CMD_DIR"
  if [ ! -f "$NEW_CMD_DIR/limit" ]; then
    install -m 600 -o "$SUDO_USER" "$OLD_SHARED_LIMIT" "$NEW_CMD_DIR/limit"
    echo "    carried the old delay over to $NEW_CMD_DIR/limit"
  fi
  # Plain `test && cmd` would abort the whole script under set -e whenever the
  # flag is absent, which is the common case.
  if [ -f "/Users/Shared/.puer-paused" ]; then
    install -m 600 -o "$SUDO_USER" /dev/null "$NEW_CMD_DIR/paused"
    echo "    Puer was off; kept it off"
  fi
fi
rm -f /Users/Shared/.puer-paused /Users/Shared/.puer-limit /Users/Shared/.puer-status

echo "==> Installing and starting daemon..."
install -m 644 -o root -g wheel "$DIR/com.puer.daemon.plist" /Library/LaunchDaemons/com.puer.daemon.plist
launchctl bootout system /Library/LaunchDaemons/com.puer.daemon.plist 2>/dev/null || true
launchctl bootstrap system /Library/LaunchDaemons/com.puer.daemon.plist

echo "==> Resetting any leftover disablesleep..."
pmset -a disablesleep 0

sleep 3
echo ""
echo "=== Done. Current status: ==="
pmset -g | grep SleepDisabled
echo "(with the lid open this becomes 'SleepDisabled 1' within ~15s)"
