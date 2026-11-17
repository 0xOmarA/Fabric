#!/usr/bin/env bash
# Fabric lint rules (BB 1.7). Any finding fails the run.
#
# Usage: scripts/lint.sh [--root DIR] [--rules L1,L5,...] [--skip-rules L6,...] [--changed] [--base REV]
#                        [--rule-dir DIR] [--symbol-graphs DIR] [--package-json FILE]
#        scripts/lint.sh --list-rules
#
#   --root DIR      repository root to check (default: the repository this script lives in); the tests of this
#                   script point it at one fixture per rule
#   --rules LIST    comma separated rule ids to run (default: all); an unknown id is a usage error
#   --skip-rules LIST
#                   comma separated rule ids not to run out of those selected; scripts/test.sh lints every rule but
#                   L6 before its build and `--rules L6 --symbol-graphs` after it
#   --symbol-graphs DIR
#                   L6 and L49 read the symbol graphs the debug build wrote into DIR (scripts/lib/swift-flags.sh) instead of
#                   building first; a Sources target without its graph is an internal error. Without this option a
#                   run that selects L6 first runs that incremental build (`swift build` with the options of
#                   scripts/lib/swift-flags.sh, in FABRIC_SCRATCH_PATH or the root's `.build`) and reads the graphs
#                   it writes into the root's `.build/symbolgraphs` (Package.swift)
#   --package-json FILE
#                   L1 judges imports against this package description (the output of `swift package dump-package`)
#                   instead of dumping the root's manifest; lint's own tests hand in checked-in descriptions
#   --changed       per-file rules examine only the files that differ from the merge base of --base (and untracked
#                   files); whole-tree rules still read what they need
#   --base REV      the revision of --changed (default: develop)
#   --rule-dir DIR  rule modules (L<n>.pm) besides scripts/lint/rules; lint's own tests use it
#   --list-rules    print the rule ids, one per line, and exit
#
# This script parses the arguments, takes the run folder's locks and execs scripts/lint/engine.pl, which reads every
# file once and runs every selected rule (one module per rule in scripts/lint/rules). Findings print as
# `L<n> <path>:<line>: <message>`. Old-style allowlists (scripts/*-allowlist.txt, task-roots.txt) list one
# repository-relative path per line; an entry ending in `/` allows a whole folder; `#` starts a comment. Rules
# that declare allowlists or debt read scripts/allow/<rule>.txt and scripts/debt/<rule>.txt, one
# `path[:symbol]  # reason` per line; an entry without a reason or that lifts no finding is itself a finding.
#
# Environment: FABRIC_SWIFTPM_CACHE (SwiftPM cache folder), FABRIC_SCRATCH_PATH (SwiftPM build folder, also of the
# standalone L6 build; for the script's own repository `.build/b` when unset), FABRIC_LINT_TMP_ROOT (the folder of the run folders instead of .build/lint-tmp; lint's own tests).
#
# Exit status: 0 clean, 1 findings, 64 bad arguments, 70 internal error. A tool that fails (swift, jq, git, a
# worker of the engine, an unreadable file) is an internal error and never reads as "nothing found". The engine
# prints `lint: read N files once, started K tools` on standard error; K never depends on the number of files.
set -uo pipefail

# Every build this script makes is the tests channel, the default of every build. Only scripts/bundle.sh names
# another channel, through FABRIC_BUILD_CHANNEL and FABRIC_BUILD_BENCHMARKS in the environment of its own `swift build`
# alone; with either set here, the tests would be compiled under a real app's names.
if [[ -n "${FABRIC_BUILD_CHANNEL+set}${FABRIC_BUILD_BENCHMARKS+set}" ]]; then
    echo "lint: FABRIC_BUILD_CHANNEL or FABRIC_BUILD_BENCHMARKS is set in the environment; only scripts/bundle.sh sets them, for its own build of a bundle, and a test, check or lint build must be the tests channel: unset them and run again" >&2
    exit 70
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 70
ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)" || exit 70
RULES="all"
# Options the engine takes as they are.
ENGINE_ARGS=()
SWIFTPM_CACHE="${FABRIC_SWIFTPM_CACHE:-$SCRIPT_DIR/../.tools/swiftpm-cache}"
# Build folder for the rules that run SwiftPM (L1 dumps the package, L6 without --symbol-graphs builds and reads the
# symbol graphs the build writes); FABRIC_SCRATCH_PATH keeps parallel checkouts and verifiers from colliding on
# `.build`. It belongs to this repository only: a --root elsewhere (a fixture, a copy) builds in its own `.build`,
# never in a folder another package or a running `swift test` holds the lock of.
SCRATCH_ARGS=()

OWN_ROOT="$ROOT"
GRAPHS_GIVEN=0
SKIPPED=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --root) ROOT="$(cd "$2" 2>/dev/null && pwd -P)" || { echo "lint: --root $2 is not a folder" >&2; exit 64; }; shift 2 ;;
        --rules) [[ $# -ge 2 ]] || { echo "lint: --rules needs a list" >&2; exit 64; }; RULES="$2"; shift 2 ;;
        --base | --rule-dir | --skip-rules)
            [[ $# -ge 2 ]] || { echo "lint: $1 needs a value" >&2; exit 64; }
            [[ "$1" == --skip-rules ]] && SKIPPED="$2"
            ENGINE_ARGS+=("$1" "$2"); shift 2 ;;
        --changed) ENGINE_ARGS+=("$1"); shift ;;
        --symbol-graphs | --package-json)
            [[ $# -ge 2 ]] || { echo "lint: $1 needs a value" >&2; exit 64; }
            INPUT="$(cd "$(dirname "$2")" 2>/dev/null && pwd -P)/$(basename "$2")" \
                || { echo "lint: $1 $2 is not in an existing folder" >&2; exit 64; }
            ENGINE_ARGS+=("$1" "$INPUT"); [[ "$1" == --symbol-graphs ]] && GRAPHS_GIVEN=1; shift 2 ;;
        --list-rules) exec perl "$SCRIPT_DIR/lint/engine.pl" --list-rules ;;
        *) echo "lint: unknown argument $1" >&2; exit 64 ;;
    esac
done

[[ -n "${FABRIC_SCRATCH_PATH:-}" && "$ROOT" == "$OWN_ROOT" ]] && SCRATCH_ARGS=(--scratch-path "$FABRIC_SCRATCH_PATH")
# Checking its own repository with no folder named, the build is the repository's one build folder, `.build/b`
# (docs/WORKING.md), never SwiftPM's default `.build`: a lint run from a job that does not set FABRIC_SCRATCH_PATH
# (the hand-in script's, which runs in the test class) otherwise built the whole package a second time from nothing
# beside the tests' build, 2.2 GB in each of 47 folders on 2026-11-17. Exported, so check-unloggable.sh builds there too.
if [[ ${#SCRATCH_ARGS[@]} -eq 0 && "$ROOT" == "$OWN_ROOT" ]]; then
    export FABRIC_SCRATCH_PATH="$OWN_ROOT/.build/b"
    SCRATCH_ARGS=(--scratch-path "$FABRIC_SCRATCH_PATH")
fi

# L6 or L49 selected without --symbol-graphs: the engine runs the debug build of scripts/test.sh (same options, same
# build folder, so neither invalidates the other) and reads the graphs it writes. Only the root's own build folder is
# used, as above. L49 also needs that build's options with --symbol-graphs, to ask SwiftPM where the modules are.
graph_rule_selected() {
    [[ ( "$RULES" == all || ",$RULES," == *,$1,* ) && ",$SKIPPED," != *,$1,* ]]
}
if graph_rule_selected L6 || graph_rule_selected L49; then
    # shellcheck source=lib/swift-flags.sh
    source "$SCRIPT_DIR/lib/swift-flags.sh" || { echo "lint: internal error: cannot read scripts/lib/swift-flags.sh" >&2; exit 70; }
    BUILD_FOLDER=""
    [[ ${#SCRATCH_ARGS[@]} -gt 0 ]] && BUILD_FOLDER="$FABRIC_SCRATCH_PATH"
    fabric_debug_swift_flags "$SWIFTPM_CACHE" "$BUILD_FOLDER"
    [[ $GRAPHS_GIVEN -eq 0 ]] && ENGINE_ARGS+=(--graph-build "$(fabric_symbol_graph_folder "$ROOT")")
    for flag in "${FABRIC_DEBUG_SWIFT_FLAGS[@]}"; do ENGINE_ARGS+=(--build-arg "$flag"); done
fi

# Scratch files of the run stay in the repository this script belongs to, never in the per-user temporary folder
# (which nothing empties): $WORK is a folder run-XXXXXXXX of .build/lint-tmp, deleted when the run ends, and TMPDIR
# points into it for every tool the run starts, so the TemporaryDirectory.* folder and lock files that each
# `swift package` call makes go with it. A run killed with SIGKILL leaves its folder behind; the next run deletes
# it. Whether a folder is in use is decided by a lock, never by a pid: the run opens run.lock in its folder on
# descriptor 7 and flocks it, every tool it starts inherits that descriptor, and a folder goes only when its
# run.lock can be taken. Sweeping and creating happen under .build/lint-tmp/.runs.lock (descriptor 6, released
# once this run's folder is locked), so a sweep never sees a folder whose run.lock is not locked yet.
# Descriptors 8 and 9 are left alone: scripts/test.sh holds its own locks there and every lint run inherits them.
# FABRIC_LINT_TMP_ROOT replaces .build/lint-tmp (lint's own tests give each run a folder of its test, so no two of them
# queue on one .runs.lock or sweep each other's folders).
LINT_TMP_ROOT="${FABRIC_LINT_TMP_ROOT:-$OWN_ROOT/.build/lint-tmp}"
command -v perl >/dev/null 2>&1 || { echo "lint: internal error: required tool perl is missing from PATH (it takes the run folder's locks)" >&2; exit 70; }

# lint_lock_descriptor FD wait|now: an exclusive flock on the open file of descriptor FD, which this shell and
# every process it starts share; `wait` blocks until it is free, `now` fails at once when another file holds it.
lint_lock_descriptor() {
    perl -MFcntl=:flock -e '
        open(my $fh, ">>&=", $ARGV[0]) or exit 2;
        flock($fh, $ARGV[1] eq "wait" ? LOCK_EX : LOCK_EX | LOCK_NB) or exit 1;
        exit 0' "$1" "$2"
}

# lint_sweep_run_folders ROOT: deletes every run-* folder of ROOT whose run.lock can be taken; a folder without
# run.lock is half made by a run that was killed, and no run can be making one during the sweep.
lint_sweep_run_folders() {
    perl -I"$SCRIPT_DIR/lint/lib" -MLint::RunFolder -e 'Lint::RunFolder::sweep($ARGV[0])' "$1"
}

lint_scratch_failure() { echo "lint: internal error: $*" >&2; exit 70; }
mkdir -p "$LINT_TMP_ROOT" || lint_scratch_failure "cannot create $LINT_TMP_ROOT"
exec 6>>"$LINT_TMP_ROOT/.runs.lock" || lint_scratch_failure "cannot open $LINT_TMP_ROOT/.runs.lock"
lint_lock_descriptor 6 wait || lint_scratch_failure "cannot lock $LINT_TMP_ROOT/.runs.lock"
lint_sweep_run_folders "$LINT_TMP_ROOT"
WORK="$(mktemp -d "$LINT_TMP_ROOT/run-XXXXXXXX")" || lint_scratch_failure "cannot create a scratch folder in $LINT_TMP_ROOT"
trap 'rm -rf "$WORK"' EXIT
exec 7>"$WORK/run.lock" || lint_scratch_failure "cannot open $WORK/run.lock"
lint_lock_descriptor 7 now || lint_scratch_failure "cannot lock $WORK/run.lock"
exec 6>&-
mkdir "$WORK/tmp" || lint_scratch_failure "cannot create $WORK/tmp"
export TMPDIR="$WORK/tmp"
# The engine itself holds a handful of descriptors (one file at a time per worker, the tool output files of the run
# folder, the shard files). A lower limit would make opening them fail, so it is refused up front instead of being
# allowed to produce a hollow "clean".
MIN_DESCRIPTORS=24

# descriptor_error MESSAGE: the run cannot be trusted under this descriptor limit; nothing is scanned.
descriptor_error() {
    echo "lint: internal error: $*" >&2
    echo "lint: 1 internal error(s); the run proves nothing" >&2
    rm -rf "$WORK"
    exit 70
}
DESCRIPTOR_LIMIT="$(ulimit -n)" || descriptor_error "cannot read the descriptor limit"
case "$DESCRIPTOR_LIMIT" in
    unlimited) ;;
    *[!0-9]* | "") descriptor_error "unreadable descriptor limit: $DESCRIPTOR_LIMIT" ;;
    *) [[ $DESCRIPTOR_LIMIT -ge $MIN_DESCRIPTORS ]] || descriptor_error "ulimit -n is $DESCRIPTOR_LIMIT, lint needs at least $MIN_DESCRIPTORS" ;;
esac

# The engine removes $WORK when it ends (the EXIT trap does not survive exec); descriptor 7 keeps the run's lock.
trap - EXIT
exec perl "$SCRIPT_DIR/lint/engine.pl" --root "$ROOT" --own-root "$OWN_ROOT" --work "$WORK" --rules "$RULES" \
    --cache-path "$SWIFTPM_CACHE" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} ${ENGINE_ARGS[@]+"${ENGINE_ARGS[@]}"}
