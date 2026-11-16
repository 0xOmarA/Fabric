#!/usr/bin/env bash
# Renders the review screens of the assembled window through the design harness (DESIGN.md 5.2 to 5.6), light and dark,
# into a folder named for the commit that survives the run, writes its index and prints the folder.
#
# Usage: scripts/design-renders.sh [--run NAME] [--all] [--scratch-path DIR] [-- --filter PATTERN]
#
#   --run NAME          the run folder's name under .build/design-renders/ (default: the commit's short hash, with
#                       `-modified` when tracked files differ from it)
#   --all               every render suite of the design target (every suite whose name ends in Renders), not only the
#                       review suites
#   --scratch-path DIR  SwiftPM build folder, passed on to scripts/test.sh
#   -- --filter PATTERN narrows the run to the render tests PATTERN matches (default: the suites named on the
#                       `suite` lines of scripts/design-review-renders.txt, or every *Renders suite with --all)
#
# The review screens are the `screen` lines of scripts/design-review-renders.txt: the main window at the smallest, the
# default and a large size, a thread, search, the details panel and its tabs, a profile, Settings, the call window and
# the docked bar, the sheets and alerts, the hover bar and a message's menu, the emoji picker, the narrowest list pane
# and long names, each beside Slack where a side-by-side replica exists. The run takes the shards of
# scripts/design-shards.txt that hold those suites (`scripts/test.sh design --shard ...`), so their test processes run
# side by side. The renders come from `scripts/test.sh design`, so they run like every other design test: in process,
# over the corpus's MemoryHomeserver worlds and in-process peers on one manual clock (no tuwunel, nio or other
# process), offscreen, never showing a window, reading the screen or asking for a permission.
# FABRIC_DESIGN_RENDERS tells the render tests to write into the run folder instead of their scratch folders (which the
# run deletes at its end): `<run>/<surface>/<state>.<appearance>.<contrast>.<size>[.<variant>].png` with its sidecar
# JSON beside it, each replica's `<state>[.<appearance>].side-by-side.png`, and `<run>/critic/<surface>/packet.json`
# for each surface. Packets name the reference captures where they are (outside the repository) and never copy one
# (DESIGN.md 5.6). Then scripts/design-render-index.py writes `<run>/index.md` (each picture, its screen, its size and
# its appearance) and fails the run, naming it, when a review screen has no picture in light or in dark.
# `scripts/test.sh design --keep-renders` keeps the renders of a whole design run the same way.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"

fail() { echo "design-renders.sh: $*" >&2; exit 1; }

RUN_NAME=""
ALL=0
SCRATCH=()
EXTRA=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --run)
            [[ $# -ge 2 ]] || fail "--run needs a name"
            RUN_NAME="$2"; shift 2 ;;
        --all) ALL=1; shift ;;
        --scratch-path)
            [[ $# -ge 2 ]] || fail "--scratch-path needs a folder"
            SCRATCH=(--scratch-path "$2"); shift 2 ;;
        --) shift; EXTRA=("$@"); break ;;
        *) fail "unknown argument $1" ;;
    esac
done
if [[ -z "$RUN_NAME" ]]; then
    RUN_NAME="$(/usr/bin/python3 "$SCRIPT_DIR/design-render-index.py" --run-name "$REPO_ROOT")" || fail "cannot name the run for the commit"
fi
case "$RUN_NAME" in
    *[!A-Za-z0-9._-]* | "" | . | ..) fail "the run name may hold only letters, digits, dots, hyphens and underscores" ;;
esac

# The review suites, and the shards that hold them.
SUITES=()
while read -r kind name rest; do
    [[ "$kind" == suite ]] || continue
    [[ "$name" =~ ^[A-Za-z0-9]+$ && -z "$rest" ]] || fail "scripts/design-review-renders.txt: a suite line is \`suite <Suite>\`, not: suite $name $rest"
    SUITES+=("$name")
done < "$SCRIPT_DIR/design-review-renders.txt"
[[ ${#SUITES[@]} -gt 0 ]] || fail "scripts/design-review-renders.txt names no suite"
SHARDS=()
while read -r shard suites rest; do
    [[ -z "$shard" || "$shard" == \#* ]] && continue
    for suite in "${SUITES[@]}"; do
        if [[ ",$suites," == *",$suite,"* || $ALL -eq 1 ]]; then
            SHARDS+=(--shard "$shard")
            break
        fi
    done
done < "$SCRIPT_DIR/design-shards.txt"
for suite in "${SUITES[@]}"; do
    grep -qE "(^|[ ,])$suite(,|$)" "$SCRIPT_DIR/design-shards.txt" || fail "the review suite $suite is in no shard of scripts/design-shards.txt"
done
if [[ ${#EXTRA[@]} -eq 0 ]]; then
    if [[ $ALL -eq 1 ]]; then
        EXTRA=(--filter 'Renders(/|$)')
    else
        EXTRA=(--filter "FabricDesignTests\\.($(IFS='|'; echo "${SUITES[*]}"))(/|$)")
    fi
fi

RENDERS="$REPO_ROOT/.build/design-renders/$RUN_NAME"
mkdir -p "$RENDERS" || fail "cannot create $RENDERS"
export FABRIC_DESIGN_RENDERS="$RENDERS"

"$SCRIPT_DIR/test.sh" design "${SHARDS[@]}" ${SCRATCH[@]+"${SCRATCH[@]}"} -- "${EXTRA[@]}"
status=$?
/usr/bin/python3 "$SCRIPT_DIR/design-render-index.py" "$RENDERS" || status=1
count="$(find "$RENDERS" -name '*.png' | wc -l | tr -d ' ')"
echo "design-renders.sh: $count renders in $RENDERS, listed in $RENDERS/index.md"
exit $status
