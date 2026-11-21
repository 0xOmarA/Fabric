#!/usr/bin/env bash
# Builds and records the whole package with every test target (scripts/lib/prebuilt.sh), so the suites of one check
# can all run on the same build. With --with-bundle, also assembles and records the signed gui-suite bundle.
#
# Usage: scripts/prebuild.sh [--scratch-path DIR] [--with-bundle]
#
# It refuses a working tree that differs from HEAD, since the record names HEAD's tree. It runs the generators
# scripts/test.sh runs before its build, and refuses when they change a file (the checked-in indexes are stale; the
# lint's L38 names them). It removes any earlier record before it starts, so a build or an assembly that fails or is
# stopped leaves no record, and writes it only when the requested work succeeded and the tree is the one it started
# from. Run it through the machine limiter, as any build.
set -uo pipefail

fail() { echo "prebuild.sh: $*" >&2; exit 1; }

[[ -z "${FABRIC_BUILD_CHANNEL+set}${FABRIC_BUILD_BENCHMARKS+set}" ]] \
    || fail "FABRIC_BUILD_CHANNEL or FABRIC_BUILD_BENCHMARKS is set in the environment; only scripts/bundle.sh sets them, for its own build of a bundle; unset them and run again"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TOOLS="$REPO_ROOT/.tools"
SWIFTPM_CACHE="$TOOLS/swiftpm-cache"

SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
WITH_BUNDLE=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --scratch-path) [[ $# -ge 2 ]] || fail "--scratch-path needs a folder"; SCRATCH_PATH="$2"; shift 2 ;;
        --scratch-path=*) SCRATCH_PATH="${1#--scratch-path=}"; shift ;;
        --with-bundle) WITH_BUNDLE=1; shift ;;
        *) fail "unknown argument $1 (usage: scripts/prebuild.sh [--scratch-path DIR] [--with-bundle])" ;;
    esac
done
if [[ -n "$SCRATCH_PATH" ]]; then
    case "$SCRATCH_PATH" in /*) ;; *) SCRATCH_PATH="$PWD/$SCRATCH_PATH" ;; esac
fi

# shellcheck source=lib/prebuilt.sh
source "$SCRIPT_DIR/lib/prebuilt.sh" || fail "cannot read scripts/lib/prebuilt.sh"
# shellcheck source=lib/swift-flags.sh
source "$SCRIPT_DIR/lib/swift-flags.sh" || fail "cannot read scripts/lib/swift-flags.sh"

FOLDER="$(prebuilt_folder "$SCRATCH_PATH")"
rm -rf "$FOLDER" || fail "cannot remove the earlier record $FOLDER"

tree="$(prebuilt_tree)" || fail "nothing built: $tree"

# The generators scripts/test.sh runs before every build; a change they make means the checked-in indexes are stale.
for generator in generate-catalog-index.sh generate-tool-case-index.sh; do
    [[ -f "$SCRIPT_DIR/$generator" ]] || continue
    /bin/bash "$SCRIPT_DIR/$generator" || fail "scripts/$generator failed"
done
after="$(prebuilt_tree)" || fail "nothing built: the generators changed the tree: $after"

fabric_debug_swift_flags "$SWIFTPM_CACHE" "$SCRATCH_PATH"
(cd "$REPO_ROOT" && swift build --build-tests "${FABRIC_DEBUG_SWIFT_FLAGS[@]}") || fail "swift build --build-tests failed"
mkdir -p "$FOLDER" || fail "cannot create $FOLDER"
if [[ $WITH_BUNDLE -eq 1 ]]; then
    # shellcheck source=lib/gui-bundle.sh
    source "$SCRIPT_DIR/lib/gui-bundle.sh" || fail "cannot read scripts/lib/gui-bundle.sh"
    bundle="$(gui_bundle_assemble "$SCRATCH_PATH" "$FOLDER/gui-bundle" debug --skip-build)" \
        || fail "assembling the gui-suite bundle failed"
fi

now="$(prebuilt_tree)" || fail "no record written: $now"
[[ "$now" == "$tree" ]] || fail "no record written: HEAD's tree changed during the build ($tree, now $now)"
database="$(prebuilt_database "$SCRATCH_PATH")" || fail "no record written: $database"
printf 'tree %s\nbuild-database %s\n' "$tree" "$database" >"$FOLDER/record.new" || fail "cannot write $FOLDER/record.new"
if [[ $WITH_BUNDLE -eq 1 ]]; then
    printf 'gui-bundle %s\n' "$bundle" >>"$FOLDER/record.new" || fail "cannot write $FOLDER/record.new"
fi
mv "$FOLDER/record.new" "$FOLDER/record" || fail "cannot write $FOLDER/record"
echo "prebuild.sh: built tree ${tree:0:12} with every test target; recorded in $FOLDER/record" >&2
