#!/bin/bash
# Generates a new My Relaunch appcast without modifying release inputs or
# replacing an existing output file.
#
# Required environment:
#   MYRELAUNCH_REPO=owner/repository
#   MYRELAUNCH_GENERATE_APPCAST=/path/to/Sparkle/generate_appcast
#   MYRELAUNCH_SPARKLE_PRIVATE_KEY_FILE=/path/to/independent/ed25519-private-key
# Optional:
#   MYRELAUNCH_DOWNLOAD_URL_PREFIX=https://.../  # defaults to this repo's latest release
#   MYRELAUNCH_RELEASE_NOTES_URL_PREFIX=https://.../
#
#   scripts/appcast.sh RELEASE_ARCHIVE_DIR OUTPUT_APPCAST
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
usage() {
  printf '%s\n' "Usage: scripts/appcast.sh RELEASE_ARCHIVE_DIR OUTPUT_APPCAST" \
    "Requires MYRELAUNCH_REPO, MYRELAUNCH_GENERATE_APPCAST, and MYRELAUNCH_SPARKLE_PRIVATE_KEY_FILE."
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  usage
  exit 0
fi
[ "$#" -eq 2 ] || { usage >&2; exit 2; }

ARCHIVES=$1
OUTPUT=$2
[[ "$ARCHIVES" = /* ]] || ARCHIVES="$PWD/$ARCHIVES"
[[ "$OUTPUT" = /* ]] || OUTPUT="$PWD/$OUTPUT"
[ -d "$ARCHIVES" ] || fail "Release archive directory does not exist: $ARCHIVES"
if [ -e "$OUTPUT" ] || [ -L "$OUTPUT" ]; then
  fail "Refusing to replace existing appcast: $OUTPUT"
fi

: "${MYRELAUNCH_REPO:?Set MYRELAUNCH_REPO to the independent owner/repository explicitly.}"
: "${MYRELAUNCH_GENERATE_APPCAST:?Set MYRELAUNCH_GENERATE_APPCAST to Sparkle's generate_appcast executable.}"
: "${MYRELAUNCH_SPARKLE_PRIVATE_KEY_FILE:?Set MYRELAUNCH_SPARKLE_PRIVATE_KEY_FILE to My Relaunch's independent Ed25519 private key file.}"

if [[ ! "$MYRELAUNCH_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  fail "MYRELAUNCH_REPO must use owner/repository form; no repository is assumed."
fi

TOOL=$MYRELAUNCH_GENERATE_APPCAST
PRIVATE_KEY=$MYRELAUNCH_SPARKLE_PRIVATE_KEY_FILE
[[ "$TOOL" = /* ]] || TOOL="$PWD/$TOOL"
[[ "$PRIVATE_KEY" = /* ]] || PRIVATE_KEY="$PWD/$PRIVATE_KEY"
[ -x "$TOOL" ] || fail "generate_appcast is not executable: $TOOL"
[ -f "$PRIVATE_KEY" ] && [ -r "$PRIVATE_KEY" ] || fail "Sparkle private key is not a readable file: $PRIVATE_KEY"

DOWNLOAD_URL_PREFIX="${MYRELAUNCH_DOWNLOAD_URL_PREFIX:-https://github.com/$MYRELAUNCH_REPO/releases/latest/download/}"
if [[ ! "$DOWNLOAD_URL_PREFIX" =~ ^https://[^[:space:]]+/$ ]]; then
  fail "MYRELAUNCH_DOWNLOAD_URL_PREFIX must be an HTTPS URL ending in '/'."
fi
RELEASE_NOTES_URL_PREFIX="${MYRELAUNCH_RELEASE_NOTES_URL_PREFIX:-}"
if [ -n "$RELEASE_NOTES_URL_PREFIX" ] && [[ ! "$RELEASE_NOTES_URL_PREFIX" =~ ^https://[^[:space:]]+/$ ]]; then
  fail "MYRELAUNCH_RELEASE_NOTES_URL_PREFIX must be an HTTPS URL ending in '/'."
fi

ARCHIVES="$(cd "$ARCHIVES" && pwd -P)"
OUTPUT_NAME="$(basename "$OUTPUT")"
OUTPUT_DIR="$(dirname "$OUTPUT")"
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd -P)"
OUTPUT="$OUTPUT_DIR/$OUTPUT_NAME"
if [ -e "$OUTPUT" ] || [ -L "$OUTPUT" ]; then
  fail "Refusing to replace existing appcast: $OUTPUT"
fi
# The staging directory must not be nested inside the directory being copied.
if [[ "$OUTPUT_DIR" == "$ARCHIVES" || "$OUTPUT_DIR" == "$ARCHIVES"/* ]]; then
  fail "Place OUTPUT_APPCAST outside RELEASE_ARCHIVE_DIR so release inputs remain untouched."
fi

WORK="$(mktemp -d "$OUTPUT_DIR/.myrelaunch-appcast.XXXXXX")"
# Preserve the fresh staging directory for audit and recovery. It contains only
# this invocation's copied archives and generated feed, never the sole original.

# Sparkle can update feeds, release notes and old-update locations in its input
# directory. Give it a disposable copy so those operations never touch originals.
ditto "$ARCHIVES" "$WORK/archives"
GENERATED="$WORK/appcast.xml"
ARGS=(
  --ed-key-file "$PRIVATE_KEY"
  --download-url-prefix "$DOWNLOAD_URL_PREFIX"
  -o "$GENERATED"
)
if [ -n "$RELEASE_NOTES_URL_PREFIX" ]; then
  ARGS+=(--release-notes-url-prefix "$RELEASE_NOTES_URL_PREFIX")
fi
"$TOOL" "${ARGS[@]}" "$WORK/archives"
[ -f "$GENERATED" ] || fail "Sparkle did not create an appcast."
chmod 0644 "$GENERATED"

# A hard link publishes atomically on the output filesystem and fails if another
# process created the destination after the preflight checks. There is no rm/mv
# or shell redirection path that can replace an existing appcast.
if ! ln "$GENERATED" "$OUTPUT"; then
  fail "Refusing to replace existing appcast: $OUTPUT"
fi
printf 'Created %s\n' "$OUTPUT"
