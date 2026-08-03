#!/bin/bash
#
# Builds the Puer menu bar app and sets it to launch at login.
# Run WITHOUT sudo:  ./build-menubar.sh

set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/Puer.app"
AGENT="$HOME/Library/LaunchAgents/com.puer.app.plist"
BIN="$APP/Contents/MacOS/Puer"

# Clean up any previous version (old app name)
launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.user.lidsleep.menubar.plist" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/com.user.lidsleep.menubar.plist"
rm -rf "$HOME/Applications/LidSleep.app"

echo "==> Compiling app..."
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O "$DIR/menubar/main.swift" -o "$BIN" -framework AppKit

# The icon is drawn from source (icon/PuerIcon.swift), so it is regenerated only
# when that source is newer than the .icns we already have.
if [ ! -f "$DIR/icon/AppIcon.icns" ] || [ "$DIR/icon/PuerIcon.swift" -nt "$DIR/icon/AppIcon.icns" ]; then
  echo "==> Rendering app icon..."
  "$DIR/icon/make-icon.sh" "$DIR/icon/AppIcon.icns"
fi
cp "$DIR/icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# The same bowl serves as the menu-bar glyph, drawn as a template image.
cp "$DIR/icon/tea.png" "$APP/Contents/Resources/tea.png"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Puer</string>
  <key>CFBundleDisplayName</key><string>Puer</string>
  <key>CFBundleIdentifier</key><string>com.puer.app</string>
  <key>CFBundleVersion</key><string>0.1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>Puer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <!-- Deliberately NOT an LSUIElement. Puer needs a Dock icon so its window is
       always reachable: when the menu bar is full macOS has no slot for the cup
       and hides it, and a menu-bar-only app would then be unreachable. -->
  <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict>
</plist>
PLIST

echo "==> Setting up launch-at-login..."
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$AGENT" <<AGENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.puer.app</string>
  <key>ProgramArguments</key>
  <array><string>$BIN</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict><key>SuccessfulExit</key><false/></dict>
  <key>StandardErrorPath</key><string>/tmp/puer.err</string>
  <key>StandardOutPath</key><string>/tmp/puer.out</string>
</dict>
</plist>
AGENT

# Bump the bundle's date so Launch Services notices the new icon; without this
# the Dock can keep showing the old (or generic) one from its cache.
touch "$APP"

echo "==> Restarting app..."
launchctl bootout "gui/$(id -u)" "$AGENT" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT"

echo "Done. The Puer icon should appear in the menu bar."
