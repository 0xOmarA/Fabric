#!/usr/bin/env bash
# Type-checks every test target's function bodies with no code generation and no linking: the compile errors of the
# test code (a missing `try`, a switch missing a case) in minutes instead of a whole test build.
#
# Usage: scripts/typecheck-tests.sh [--scratch-path DIR] [--changed [--base REV]] [--only T1,T2] [--slots N] [--no-build]
#                                   [--sources TARGET=FOLDER]... [--flags-from-library] [--recheck] [--except T1,T2]
#   scripts/typecheck-tests.sh --scratch-path .build/b
#   scripts/typecheck-tests.sh --scratch-path .build/b --changed
#   scripts/typecheck-tests.sh --scratch-path .build/b --only FabricStoreTests,FabricSyncTests
#
# First it brings the build folder's libraries up to date the way scripts/test.sh does (the two agent-access index
# generators, then `swift build`, which builds every library and program of the package and none of the tests), and
# builds one small test target that reaches every C module of the package (chosen from the package description), so
# the folder's newest build description holds a test target's compile task planned from the current Package.swift.
# It also builds each test target that imports a program target (FabricBenchTests, FabricTestDriverTests): a program's
# module exists only in its testable form, which SwiftPM compiles only for a test target that imports it, so
# `swift build`, or `swift build --target FabricBench`, leaves no FabricBench module to type-check against. Those test
# targets are small and are compiled and linked whole. Nothing has to be built in the folder beforehand.
# Then scripts/lib/typecheck-tests.py takes the driver arguments of that compile task from the description, drops
# every output, and runs `swiftc -typecheck` for each test target over the sources `swift package describe` lists for
# it, against the modules the build made. SwiftPM keeps only its last four build descriptions; when none of them holds
# a test target's compile task (after `scripts/test.sh unit`, with --no-build), the flags are a library's compile task
# completed with every C module map, C include folder and framework folder of its description (see the Python file);
# --flags-from-library takes those even when a test target's task is kept. The pass prints whose flags it took. A target of 40 files or more is split into parallel batches of the
# compiler's batch mode (3 below 150 files, 8 from 150); the targets run largest first within a budget of N compiler
# processes (--slots, default twice FABRIC_BUILD_JOBS, the compilers the machine limiter gives one build job, else 12).
# The whole pass is about 455 processor-seconds (2026-11-13); at a load average of 140 it took 524 s with 6 processes
# and 351 s with 12, the processes mostly waiting for a core.
#
# It prints one line per target and the compiler's own error lines without colour codes, and exits 1 when any target
# has an error. It checks what a test build compiles and nothing it links: a missing symbol at link time, or an error
# only optimisation finds, is not its business.
#
# --changed checks only the test targets a change can break: the files that differ from the merge base of --base
# (default develop) and the untracked ones, as `scripts/lint.sh --changed` takes them. A test target is checked when
# it holds a changed file or depends, directly or not, on a target that does; a change near the bottom of the package
# (FabricCore) reaches every test target that way. A change to Package.swift or Package.resolved, or a Swift file in
# no target, checks every test target; a change no test target depends on checks none and builds nothing.
#
# A test target whose inputs are byte for byte those of its last passing check in this build folder (its sources, the
# flags, the compiler, the SDK and every module it can load) is not checked again, and the run says so for each one; a
# body-only change of a library leaves its module unchanged, so the targets above it are skipped on a second run.
# --recheck checks every selected target anyway. --except T1,T2 leaves out test targets the caller compiled in full in
# the same round (a full compile checks everything this pass would) and names each with that reason. See
# scripts/lib/typecheck-tests.py.
#
# --no-build runs no SwiftPM build and no generator: the folder's modules and newest build description are used as
# they are. --sources TARGET=FOLDER checks every Swift file under FOLDER as the sources of TARGET (with --no-build and
# no other target unless --only names more); FabricToolingTests' TypecheckToolTests plants breaks that way in a copy
# of a test target, since the outer `swift test` holds the build folder's lock and a child may run no SwiftPM there.
#
# Run it through the machine limiter as class build (`q submit --class build ...`). With the default slots it runs as
# many compiler processes as two build jobs.
set -uo pipefail

fail() { echo "typecheck-tests.sh: $*" >&2; exit 2; }

# Every build this script makes is the tests channel, the default of every build. Only scripts/bundle.sh names
# another channel, through FABRIC_BUILD_CHANNEL and FABRIC_BUILD_BENCHMARKS in the environment of its own `swift build`
# alone; with either set here, the tests would be compiled under a real app's names.
[[ -z "${FABRIC_BUILD_CHANNEL+set}${FABRIC_BUILD_BENCHMARKS+set}" ]] || fail "FABRIC_BUILD_CHANNEL or FABRIC_BUILD_BENCHMARKS is set in the environment; only scripts/bundle.sh sets them, for its own build of a bundle, and a test, check or lint build must be the tests channel: unset them and run again"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TOOLS="$REPO_ROOT/.tools"
# shellcheck source=lib/swift-flags.sh
source "$SCRIPT_DIR/lib/swift-flags.sh"

SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
BUILD=1
ONLY=""
JOBS="${FABRIC_BUILD_JOBS:-6}"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || JOBS=6
SLOTS=$((JOBS * 2))
SOURCES=()
FROM_LIBRARY=()
RECHECK=()
EXCEPT=()
CHANGED=0
BASE=develop
while [[ $# -gt 0 ]]; do
    case "$1" in
        --scratch-path) [[ $# -ge 2 ]] || fail "--scratch-path needs a folder"; SCRATCH_PATH="$2"; shift 2 ;;
        --scratch-path=*) SCRATCH_PATH="${1#--scratch-path=}"; shift ;;
        --only) [[ $# -ge 2 ]] || fail "--only needs target names"; ONLY="$2"; shift 2 ;;
        --slots) [[ $# -ge 2 && "$2" =~ ^[1-9][0-9]*$ ]] || fail "--slots needs a positive number"; SLOTS="$2"; shift 2 ;;
        --sources) [[ $# -ge 2 && "$2" == *=* ]] || fail "--sources needs TARGET=FOLDER"; SOURCES+=(--sources "$2"); shift 2 ;;
        --no-build) BUILD=0; shift ;;
        --flags-from-library) FROM_LIBRARY=(--flags-from-library); shift ;;
        --recheck) RECHECK=(--recheck); shift ;;
        --except) [[ $# -ge 2 ]] || fail "--except needs target names"; EXCEPT+=(--except "$2"); shift 2 ;;
        --changed) CHANGED=1; shift ;;
        --base) [[ $# -ge 2 ]] || fail "--base needs a revision"; BASE="$2"; shift 2 ;;
        *) fail "unknown argument $1" ;;
    esac
done
[[ ${#SOURCES[@]} -eq 0 || $BUILD -eq 0 ]] || fail "--sources checks a folder against a built folder as it is; add --no-build"
cd "$REPO_ROOT" || fail "cannot enter $REPO_ROOT"
[[ -n "$SCRATCH_PATH" ]] || SCRATCH_PATH="$REPO_ROOT/.build"
[[ "$SCRATCH_PATH" == /* ]] || SCRATCH_PATH="$REPO_ROOT/$SCRATCH_PATH"

fabric_debug_swift_flags "$TOOLS/swiftpm-cache" "$SCRATCH_PATH"
SWIFT_FLAGS=("${FABRIC_DEBUG_SWIFT_FLAGS[@]}")
RUN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/typecheck-tests.XXXXXXXX")" || fail "cannot create a temporary folder"
trap 'rm -rf "$RUN_TMP"' EXIT

DESCRIBE=()
if [[ ${#SOURCES[@]} -eq 0 || -n "$ONLY" ]]; then
    if [[ $BUILD -eq 1 ]]; then
        for generator in generate-catalog-index.sh generate-tool-case-index.sh; do
            /bin/bash "$SCRIPT_DIR/$generator" || fail "scripts/$generator failed"
        done
    fi
    swift package --scratch-path "$SCRATCH_PATH" describe --type json >"$RUN_TMP/package.json" 2>"$RUN_TMP/describe.log" \
        || { cat "$RUN_TMP/describe.log" >&2; fail "swift package describe failed"; }
    DESCRIBE=(--describe "$RUN_TMP/package.json")
fi

if [[ $CHANGED -eq 1 ]]; then
    [[ ${#DESCRIBE[@]} -gt 0 ]] || fail "--changed needs the package's own targets (it does not go with --sources alone)"
    merge_base="$(git merge-base "$BASE" HEAD)" || fail "no merge base of $BASE and HEAD"
    { git diff --name-only "$merge_base" && git ls-files --others --exclude-standard; } >"$RUN_TMP/changed.txt" \
        || fail "cannot list the files changed since $BASE"
    SELECT=(--scratch-path "$SCRATCH_PATH" "${DESCRIBE[@]}" --changed "$RUN_TMP/changed.txt" --select-to "$RUN_TMP/selected")
    [[ -n "$ONLY" ]] && SELECT+=(--only "$ONLY")
    /usr/bin/python3 -I "$SCRIPT_DIR/lib/typecheck-tests.py" "${SELECT[@]}" || fail "cannot select the changed test targets"
    selected="$(cat "$RUN_TMP/selected")"
    if [[ -z "$selected" ]]; then
        echo "typecheck-tests: no test target holds or depends on a changed file"
        exit 0
    fi
    ONLY="$selected"
fi

if [[ $BUILD -eq 1 ]]; then
    # The smallest test target whose dependencies reach every C module, so the compile task the type-check takes its
    # flags from names every module map a test target can need.
    probe="$(/usr/bin/python3 -I - "$RUN_TMP/package.json" <<'PY'
import json, sys
targets = {t["name"]: t for t in json.load(open(sys.argv[1]))["targets"]}
c_modules = {n for n, t in targets.items() if t.get("module_type") != "SwiftTarget"}
def reach(name, seen):
    for dependency in targets[name].get("target_dependencies", []):
        if dependency in targets and dependency not in seen:
            seen.add(dependency)
            reach(dependency, seen)
    return seen
tests = [t for t in targets.values() if t["type"] == "test" and c_modules <= reach(t["name"], set())]
programs = {n for n, t in targets.items() if t["type"] == "executable"}
importing = sorted(n for n, t in targets.items() if t["type"] == "test" and programs & set(t.get("target_dependencies", [])))
print(" ".join([min(tests, key=lambda t: len(t["sources"]))["name"]] + importing) if tests else "")
PY
)" || fail "cannot read the package description"
    [[ -n "$probe" ]] || fail "no test target reaches every C module of the package"
    swift build "${SWIFT_FLAGS[@]}" || fail "swift build failed"
    # The test targets that import a program, then the probe last, so its description is the newest.
    read -r -a probes <<<"$probe"
    for target in "${probes[@]:1}" "${probes[0]}"; do
        swift build "${SWIFT_FLAGS[@]}" --target "$target" || fail "swift build --target $target failed"
    done
    echo "typecheck-tests: generators and libraries up to date in $SECONDS s"
fi

ARGS=(--scratch-path "$SCRATCH_PATH" --slots "$SLOTS" --working-directory "$REPO_ROOT")
[[ -n "$ONLY" ]] && ARGS+=(--only "$ONLY")
/usr/bin/python3 -I "$SCRIPT_DIR/lib/typecheck-tests.py" "${ARGS[@]}" ${DESCRIBE[@]+"${DESCRIBE[@]}"} \
    ${SOURCES[@]+"${SOURCES[@]}"} ${FROM_LIBRARY[@]+"${FROM_LIBRARY[@]}"} ${RECHECK[@]+"${RECHECK[@]}"} ${EXCEPT[@]+"${EXCEPT[@]}"}
