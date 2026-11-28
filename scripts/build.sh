#!/bin/bash
# Builds build/MyRelaunch.app without deleting an earlier app bundle.
#   scripts/build.sh            # native arch
#   scripts/build.sh --install  # install only when the destination does not exist
#
# Optional distribution signing:
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE=my-relaunch
# Optional independent Sparkle configuration (both values are required together):
#   MYRELAUNCH_FEED_URL="https://releases.example.com/my-relaunch/appcast.xml"
#   MYRELAUNCH_PUBLIC_ED_KEY="base64-encoded-public-key"
set -euo pipefail
cd "$(dirname "$0")/.."

SIGN_IDENTITY="${SIGN_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
FEED_URL="${MYRELAUNCH_FEED_URL:-}"
PUBLIC_ED_KEY="${MYRELAUNCH_PUBLIC_ED_KEY:-}"
if [ -n "$NOTARY_PROFILE" ] && [ -z "$SIGN_IDENTITY" ]; then
  echo "NOTARY_PROFILE needs SIGN_IDENTITY (a Developer ID Application certificate)" >&2
  exit 1
fi
if [ -n "$FEED_URL" ] && [ -z "$PUBLIC_ED_KEY" ] || [ -z "$FEED_URL" ] && [ -n "$PUBLIC_ED_KEY" ]; then
  echo "MYRELAUNCH_FEED_URL and MYRELAUNCH_PUBLIC_ED_KEY must be provided together." >&2
  exit 1
fi
if [ -n "$FEED_URL" ]; then
  if [[ ! "$FEED_URL" =~ ^https://[^[:space:]]+$ ]]; then
    echo "MYRELAUNCH_FEED_URL must be an HTTPS URL without whitespace." >&2
    exit 1
  fi
  if [[ ! "$PUBLIC_ED_KEY" =~ ^[A-Za-z0-9+/]+={0,2}$ ]]; then
    echo "MYRELAUNCH_PUBLIC_ED_KEY must be a base64-encoded Sparkle Ed25519 public key." >&2
    exit 1
  fi
fi

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
SPARKLE_LICENSE=.build/checkouts/Sparkle/LICENSE
for license_file in LICENSE Resources/Acknowledgements.txt "$SPARKLE_LICENSE"; do
  if [ ! -f "$license_file" ]; then
    echo "Required license file is missing: $license_file" >&2
    exit 1
  fi
done
mkdir -p build

APP=build/MyRelaunch.app
if [ -e "$APP" ]; then
  BACKUP="build/MyRelaunch.$(date +%Y%m%d-%H%M%S).previous.app"
  mv "$APP" "$BACKUP"
  echo "Previous build preserved at $BACKUP"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/MyRelaunch" "$APP/Contents/MacOS/MyRelaunch"
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp Resources/Info.plist "$APP/Contents/Info.plist"
ditto "$BIN_DIR/MyRelaunch_MyRelaunch.bundle" "$APP/Contents/Resources/MyRelaunch_MyRelaunch.bundle"
cp LICENSE "$APP/Contents/Resources/MyRelaunch-LICENSE.txt"
cp Resources/Acknowledgements.txt "$APP/Contents/Resources/Acknowledgements.txt"
cp "$SPARKLE_LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"

# Keep the source plist free of update credentials. Injection affects only this
# newly-created bundle, and never reuses Relaunch's feed or signing identity.
if [ -n "$FEED_URL" ]; then
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $FEED_URL" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $PUBLIC_ED_KEY" "$APP/Contents/Info.plist"
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null

ICON_WORK="$(mktemp -d build/AppIcon.XXXXXX)"
ICONSET="$ICON_WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" Resources/MyRelaunchIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  retina_size=$((size * 2))
  sips -z "$retina_size" "$retina_size" Resources/MyRelaunchIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Sign inside out: Sparkle's helpers, then the framework, then the app.
if [ -n "$SIGN_IDENTITY" ]; then
  sign() { codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$@"; }
else
  sign() { codesign --force --sign - "$@"; }
fi
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$SPARKLE/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
sign "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
sign "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Built $APP"

if [ -n "$NOTARY_PROFILE" ]; then
  ZIP=build/MyRelaunch.zip
  if [ -e "$ZIP" ]; then
    mv "$ZIP" "build/MyRelaunch.$(date +%Y%m%d-%H%M%S).previous.zip"
  fi
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  mv "$ZIP" "build/MyRelaunch.$(date +%Y%m%d-%H%M%S).unstapled.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  spctl --assess --type execute --verbose=2 "$APP"
  echo "Notarized $ZIP"
fi

if [ "${1:-}" = "--install" ]; then
  DEST=/Applications/MyRelaunch.app
  if [ -e "$DEST" ] || [ -L "$DEST" ]; then
    echo "Refusing to replace an existing $DEST; move it aside before installing." >&2
    exit 1
  fi
  ditto "$APP" "$DEST"
  echo "Installed $DEST"
fi
