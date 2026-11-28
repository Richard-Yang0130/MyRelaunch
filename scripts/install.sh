#!/bin/bash
# Builds and installs the current My Relaunch source tree.
# No release download is configured during native development.
#   scripts/install.sh
#   MYRELAUNCH_INSTALL_DIR="$HOME/Applications" scripts/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[31mError:\033[0m %s\n' "$*" >&2; exit 1; }

check_system() {
  [ "$(uname -s)" = "Darwin" ] || fail "My Relaunch only runs on macOS."
  local major
  major="$(sw_vers -productVersion | cut -d. -f1)"
  [ "$major" -ge 26 ] || fail "My Relaunch needs macOS 26 or later (you have $(sw_vers -productVersion))."
}

install() {
  check_system
  scripts/build.sh
  local dest
  if [ -n "${MYRELAUNCH_INSTALL_DIR:-}" ]; then
    dest="$MYRELAUNCH_INSTALL_DIR"
  elif [ -w /Applications ]; then
    dest=/Applications
  else
    dest="$HOME/Applications"
  fi
  mkdir -p "$dest"
  if [ -e "$dest/MyRelaunch.app" ] || [ -L "$dest/MyRelaunch.app" ]; then
    fail "$dest/MyRelaunch.app already exists. Move it aside before installing; no files were replaced."
  fi
  ditto build/MyRelaunch.app "$dest/MyRelaunch.app"
  say "Installed $dest/MyRelaunch.app"
  say "Drag My Relaunch into the Dock, then click it to open the launcher."
}

main() {
  case "${1:-}" in
    "" | --install) install ;;
    --uninstall)
      say "No files were removed. Move MyRelaunch.app to the Trash manually when needed."
      say "Layout data is preserved at $HOME/Library/Application Support/MyRelaunch."
      ;;
    -h | --help) echo "Usage: install.sh [--install | --uninstall]" ;;
    *) fail "Unknown option: $1" ;;
  esac
}

main "$@"
