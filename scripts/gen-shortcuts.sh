#!/bin/bash
# Generate and verify the shortcut table through the same Swift registry the app uses.
# Run this command inside the repository's test limiter.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1-}" in
    --check) export FABRIC_WRITE_SHORTCUTS=0 ;;
    "") export FABRIC_WRITE_SHORTCUTS=1 ;;
    *) printf '%s\n' 'Usage: scripts/gen-shortcuts.sh [--check]' >&2; exit 2 ;;
esac

exec scripts/test-target.sh FabricUITests --scratch-path .build/b -- --filter ShortcutDocumentationTests
