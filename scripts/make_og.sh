#!/bin/bash
# Renders scripts/og/og.html to a new Open Graph image. Needs Google Chrome.
# Existing images and the temporary render directory are preserved.
set -euo pipefail
cd "$(dirname "$0")/.."

CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
[ -x "$CHROME" ] || { echo "Google Chrome not found (set CHROME=/path/to/chrome)" >&2; exit 1; }
OUT="${1:-website/assets/og-new.png}"
[ ! -e "$OUT" ] && [ ! -L "$OUT" ] || { echo "Refusing to replace $OUT" >&2; exit 1; }

tmp="$(mktemp -d)"
"$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=2 \
  --window-size=1200,630 --screenshot="$tmp/og@2x.png" \
  "file://$PWD/scripts/og/og.html"

sips -z 630 1200 "$tmp/og@2x.png" --out "$OUT"
echo "Wrote $OUT"
