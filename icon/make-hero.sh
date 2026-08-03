#!/bin/bash
#
# Renders the banners for the GitHub page:
#
#   docs/hero.png    1280x440 — the header of README.md
#   docs/social.png  1280x640 — the repo's social preview card
#
# Both come from the same bowl as the app icon, so the page can never drift out
# of step with the app. GitHub's social preview has to be uploaded by hand once
# (Settings → General → Social preview); the file here is what to upload.
#
#   ./icon/make-hero.sh

set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="$DIR/../docs"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

swiftc -O "$DIR/PuerHero.swift" -o "$WORK/render" -framework AppKit
"$WORK/render" "$OUT" "$DIR/tea.png" "$DIR/tea-off.png"
