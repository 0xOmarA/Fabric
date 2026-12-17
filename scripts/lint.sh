#!/usr/bin/env bash
# scripts/lint.sh [--rules L5,L47,...] [--skip-rules L49] [--symbol-graphs DIR]
# --root selects a source fixture for the textual checks. L49 checks the actual build.
set -euo pipefail

if [[ -n "${FABRIC_BUILD_CHANNEL+set}${FABRIC_BUILD_BENCHMARKS+set}" ]]; then
    echo "lint: FABRIC_BUILD_CHANNEL or FABRIC_BUILD_BENCHMARKS is set in the environment; only scripts/bundle.sh sets them, for its own build of a bundle, and a test, check or lint build must be the tests channel: unset them and run again" >&2
    exit 70
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 70
ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)" || exit 70
RULES="all"
SKIPPED=""
GRAPHS=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --list-rules) exec perl "$SCRIPT_DIR/lint/engine.pl" --list-rules ;;
        --root) ROOT="$(cd "$2" && pwd -P)" ;;
        --rules) RULES="$2" ;;
        --skip-rules) SKIPPED="$2" ;;
        --symbol-graphs) GRAPHS="$2" ;;
        *) echo "lint: unknown option $1" >&2; exit 64 ;;
    esac
    shift 2
done

perl "$SCRIPT_DIR/lint/engine.pl" "$ROOT" "$RULES" "$SKIPPED"
if [[ ( "$RULES" == all || ",$RULES," == *,L49,* ) && ",$SKIPPED," != *,L49,* ]]; then
    cd "$SCRIPT_DIR/.."
    source "$SCRIPT_DIR/lib/swift-flags.sh"
    fabric_debug_swift_flags "${FABRIC_SWIFTPM_CACHE:-$PWD/.tools/swiftpm-cache}" "${FABRIC_SCRATCH_PATH:-}"
    if [[ -z "$GRAPHS" ]]; then
        "$SCRIPT_DIR/fetch-webrtc.sh"
        swift build "${FABRIC_DEBUG_SWIFT_FLAGS[@]}"
        GRAPHS="$(fabric_symbol_graph_folder "$PWD")"
    fi
    modules="$(swift build "${FABRIC_DEBUG_SWIFT_FLAGS[@]}" --show-bin-path)"
    exec "$SCRIPT_DIR/check-unloggable.sh" --symbol-graphs "$GRAPHS" --modules-dir "$modules"
fi
