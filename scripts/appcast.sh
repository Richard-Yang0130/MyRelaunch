#!/bin/bash
# Appcast publishing is enabled only after My Relaunch has its own release
# repository, Sparkle signing key and notarized distribution flow.
set -euo pipefail

printf '%s\n' "Appcast generation is disabled during M0." >&2
printf '%s\n' "Configure the independent My Relaunch release repository and signing key in M5 before publishing updates." >&2
exit 1
