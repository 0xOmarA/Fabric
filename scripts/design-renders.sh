#!/usr/bin/env bash
# Renders wave 14's surfaces through the design harness (DESIGN.md 5.2 to 5.6, W14.2) into a run folder the vision
# critic reads, and prints that folder.
#
# Usage: scripts/design-renders.sh [--run NAME] [--scratch-path DIR] [-- --filter PATTERN]
#
#   --run NAME          the run folder's name under .build/design-renders/ (default: the date and time)
#   --scratch-path DIR  SwiftPM build folder, passed on to scripts/test.sh
#   -- --filter PATTERN narrows the design suite to the render tests PATTERN matches (default: every test whose
#                       suite name ends in Renders)
#
# The renders come from `scripts/test.sh design`, so they run like every other design test: in process, over the
# corpus's MemoryHomeserver worlds and in-process peers on one manual clock (no tuwunel, nio or other process),
# offscreen, never showing a window, reading the screen or asking for a permission.
# FABRIC_DESIGN_RENDERS tells the render tests to write into the run folder instead of their scratch folders:
# `<run>/<surface>/<state>.<appearance>.<contrast>.<size>[.<variant>].png` with its sidecar JSON beside it, and
# `<run>/critic/<surface>/packet.json` for each surface. Packets name the reference captures where they are (outside the
# repository) and never copy one (DESIGN.md 5.6). References are never read from or written to the run folder.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"

fail() { echo "design-renders.sh: $*" >&2; exit 1; }

RUN_NAME="$(date +%Y%m%d-%H%M%S)"
SCRATCH=()
EXTRA=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --run)
            [[ $# -ge 2 ]] || fail "--run needs a name"
            RUN_NAME="$2"; shift 2 ;;
        --scratch-path)
            [[ $# -ge 2 ]] || fail "--scratch-path needs a folder"
            SCRATCH=(--scratch-path "$2"); shift 2 ;;
        --) shift; EXTRA=("$@"); break ;;
        *) fail "unknown argument $1" ;;
    esac
done
case "$RUN_NAME" in
    *[!A-Za-z0-9._-]* | "" | . | ..) fail "the run name may hold only letters, digits, dots, hyphens and underscores" ;;
esac
[[ ${#EXTRA[@]} -gt 0 ]] || EXTRA=(--filter 'Renders(/|$)')

RENDERS="$REPO_ROOT/.build/design-renders/$RUN_NAME"
mkdir -p "$RENDERS" || fail "cannot create $RENDERS"
export FABRIC_DESIGN_RENDERS="$RENDERS"

"$SCRIPT_DIR/test.sh" design ${SCRATCH[@]+"${SCRATCH[@]}"} -- "${EXTRA[@]}"
status=$?
count="$(find "$RENDERS" -name '*.png' | wc -l | tr -d ' ')"
echo "design-renders.sh: $count renders in $RENDERS"
exit $status
