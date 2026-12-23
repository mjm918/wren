#!/usr/bin/env bash
# Draws the app icon pictures from packaging/icon/wren-icon.svg (and
# wren-icon-small.svg for the two smallest): the Mac icon set, then (through
# make-icons.py) the Windows icon. The Linux icons are made from the Mac set
# when the Linux app is packed. The server's web pages get a copy of their own.
#
#   scripts/make-app-icon.sh
#
# Needs rsvg-convert (macOS: brew install librsvg; Ubuntu: apt install librsvg2-bin).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SVG="$ROOT/packaging/icon/wren-icon.svg"
SET="$ROOT/app/macos/Runner/Assets.xcassets/AppIcon.appiconset"

command -v rsvg-convert >/dev/null || { echo "error: rsvg-convert is missing (brew install librsvg)" >&2; exit 1; }

for size in 16 32 64 128 256 512 1024; do
  svg="$SVG"
  (( size <= 32 )) && svg="${SVG%.svg}-small.svg"
  rsvg-convert -w "$size" -h "$size" "$svg" -o "$SET/app_icon_$size.png"
done
cp "$SVG" "$ROOT/server/guests/web/public/signin/logo.svg"
python3 "$ROOT/scripts/make-icons.py" windows
echo "Icons made from $SVG"
