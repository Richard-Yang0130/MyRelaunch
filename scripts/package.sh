#!/bin/bash
# Builds MyRelaunch.app and creates release artifacts without replacing files.
set -euo pipefail
set -o noclobber
cd "$(dirname "$0")/.."

mkdir -p dist
ZIP=dist/MyRelaunch.zip
DMG=dist/MyRelaunch.dmg
for artifact in "$ZIP" "$DMG" "$ZIP.sha256" "$DMG.sha256"; do
  if [ -e "$artifact" ] || [ -L "$artifact" ]; then
    echo "Refusing to replace $artifact; move it aside before packaging." >&2
    exit 1
  fi
done

scripts/build.sh

# Recheck after building so a pre-existing artifact is never replaced.
for artifact in "$ZIP" "$DMG" "$ZIP.sha256" "$DMG.sha256"; do
  if [ -e "$artifact" ] || [ -L "$artifact" ]; then
    echo "Refusing to replace $artifact; move it aside before packaging." >&2
    exit 1
  fi
done

ditto -c -k --keepParent build/MyRelaunch.app "$ZIP"
STAGE="$(mktemp -d dist/dmg.XXXXXX)"
ditto build/MyRelaunch.app "$STAGE/MyRelaunch.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "My Relaunch" -srcfolder "$STAGE" -format UDZO -quiet "$DMG"

if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG"
fi

shasum -a 256 "$ZIP" > "$ZIP.sha256"
shasum -a 256 "$DMG" > "$DMG.sha256"
printf 'Created %s\nCreated %s\n' "$ZIP" "$DMG"
