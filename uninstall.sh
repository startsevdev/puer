#!/bin/bash
#
# Removes Puer completely.
# Run:  sudo ./uninstall.sh

if [ "$EUID" -ne 0 ]; then
  echo "Run with admin rights:  sudo ./uninstall.sh"
  exit 1
fi

USER_HOME=$(eval echo "~${SUDO_USER:-$USER}")
UID_NUM=$(id -u "${SUDO_USER:-$USER}")

# Daemon (root)
launchctl bootout system /Library/LaunchDaemons/com.puer.daemon.plist 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.puer.daemon.plist
rm -f /Library/Scripts/puer-daemon.sh
rm -f /var/log/puer.log

# Menu bar app (user)
launchctl bootout "gui/$UID_NUM" "$USER_HOME/Library/LaunchAgents/com.puer.app.plist" 2>/dev/null || true
rm -f "$USER_HOME/Library/LaunchAgents/com.puer.app.plist"
rm -rf "$USER_HOME/Applications/Puer.app"

# Control files (this user) and status (root), plus the pre-0.2 shared layout
rm -rf "$USER_HOME/Library/Application Support/Puer"
rm -rf "/Library/Application Support/Puer"
rm -f /Users/Shared/.puer-paused /Users/Shared/.puer-limit /Users/Shared/.puer-status

# Restore normal sleep
pmset -a disablesleep 0

echo "Puer removed. Sleep behaviour restored to default."
