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
