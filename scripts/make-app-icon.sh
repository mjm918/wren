#!/usr/bin/env bash
# Draws the app icon pictures from the one source, packaging/icon/wren-icon.svg:
# the Mac icon set, then (through make-icons.py) the Windows icon. The Linux
# icons are made from the Mac set when the Linux app is packed.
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
  rsvg-convert -w "$size" -h "$size" "$SVG" -o "$SET/app_icon_$size.png"
done
python3 "$ROOT/scripts/make-icons.py" windows
echo "Icons made from $SVG"
