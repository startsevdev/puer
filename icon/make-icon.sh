#!/bin/bash
#
# Renders the app icon and packs it into an .icns.
#
#   ./icon/make-icon.sh [output.icns]      (default: icon/AppIcon.icns)
#
# The background is code (PuerIcon.swift) and the glyph is icon/tea.png, drawn
# in cream through its own silhouette. Replace tea.png, re-run this, and every
# size in the iconset follows.

set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$DIR/AppIcon.icns}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

swiftc -O "$DIR/PuerIcon.swift" -o "$WORK/render" -framework AppKit
mkdir -p "$WORK/Puer.iconset"
"$WORK/render" "$WORK/Puer.iconset" "$DIR/tea.png" >/dev/null
iconutil -c icns "$WORK/Puer.iconset" -o "$OUT"

# A PNG for the README, from the same source.
cp "$WORK/Puer.iconset/icon_256x256@2x.png" "$DIR/../docs/icon.png" 2>/dev/null || true

echo "icon -> $OUT"
