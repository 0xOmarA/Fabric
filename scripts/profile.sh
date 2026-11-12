#!/usr/bin/env bash
# The optional Instruments layer (ES 1.10.1, BB 1.5; PLAN W12.1): `scripts/test.sh profile` dispatches here. It records
# Instruments traces with `xctrace` and never runs under `swift test`; no package's Done rule depends on it.
#
# Usage:
#   scripts/profile.sh [--dry-run] [--scratch-path DIR]
#       The default run: Leaks traces (the Leaks template records the Allocations instrument too) of
#         1. the ledger and reconciler benches: the Budget suites whose names contain Ledger or Reconciler
#            (none today: their budgets are counted work in `unit` and `integration`), in a release build with
#            testing enabled, as `scripts/test.sh report` builds the report suites; the trace attaches to the test
#            process;
#         2. PN-S28b's idle soak `bundledAgentIdleFootprintOverTwoHoursReport`: the bundled agent role started by launchd
#            in the gui report suite (`FABRIC_REPORT=1 scripts/test.sh gui --opt-in`, the owner at the Mac); the trace
#            attaches to the agent process.
#       Each trace is exported and the run fails when a leak is attributed to a Fabric image (the Fabric executable
#       of a bundle, FabricBench, the package's test bundle, or any image under this repository).
#   scripts/profile.sh <scenario> [--template NAME] [--dry-run] [--scratch-path DIR]
#       One FabricBench scenario (`FabricBench list` names them) launched under `xctrace record` with the template
#       (default "Time Profiler"; "Allocations", "Leaks", "os_signpost" and every other Instruments template work),
#       with its JSON report and the trace's os_signpost intervals exported beside the trace, so a figure the
#       report-only `scripts/bench.sh --report` (run by `scripts/test.sh report`) marks as a WORK ITEM can be traced
#       to where the time went (ES 1.10.1).
#
#   --template NAME      the Instruments template of a scenario trace
#   --dry-run            print every command and change nothing (no build, no xctrace)
#   --scratch-path DIR   SwiftPM build folder (the FABRIC_SCRATCH_PATH environment value does the same)
#
# Traces go to .tools/traces/<run>/ in the repository. Needs Xcode selected (`xcode-select -p` inside Xcode.app).
# Recording and attaching ask macOS for developer-tools access, which shows the owner an authorization prompt: this
# script is for the owner to run, never for an unattended run.
# Exit status: 0 recorded with no leak in a Fabric image, 1 a leak or a failed recording, 64 bad arguments, 69 a
# required tool is missing.
set -uo pipefail
# A trace exports its os_signpost intervals, so the profiled process signposts even when the machine queue's quiet
# setting (FABRIC_SIGNPOSTS=off, SignpostSwitch) reached this script.
unset FABRIC_SIGNPOSTS

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SWIFTPM_CACHE="$REPO_ROOT/.tools/swiftpm-cache"

usage() { echo "profile.sh: $*" >&2; exit 64; }
missing() { echo "profile.sh: $*" >&2; exit 69; }

SCENARIO=""
TEMPLATE="Time Profiler"
DRY_RUN=0
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --template) [[ $# -ge 2 ]] || usage "--template needs a name"; TEMPLATE="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --scratch-path) [[ $# -ge 2 ]] || usage "--scratch-path needs a folder"; SCRATCH_PATH="$2"; shift 2 ;;
        --*) usage "unknown argument $1" ;;
        *) [[ -z "$SCENARIO" ]] || usage "one scenario at a time"; SCENARIO="$1"; shift ;;
    esac
done
if [[ -n "$SCENARIO" && ! "$SCENARIO" =~ ^[a-z][a-zA-Z0-9]*(\.[a-zA-Z0-9]+)+$ ]]; then
    usage "$SCENARIO is not a scenario name (such as richtext.parse)"
fi

DEVELOPER="$(xcode-select -p 2>/dev/null)"
case "$DEVELOPER" in
    *.app/Contents/Developer) ;;
    *) missing "Xcode is not the selected developer directory (xcode-select -p); xctrace needs Xcode" ;;
esac
XCTRACE="$DEVELOPER/usr/bin/xctrace"
[[ -x "$XCTRACE" ]] || missing "xctrace is missing from $DEVELOPER"

RUN="$REPO_ROOT/.tools/traces/run-$(date +%Y%m%d-%H%M%S)"
BUILD="${SCRATCH_PATH:-$REPO_ROOT/.build}"
STATUS=0

# run CMD...: runs the command, or prints it under --dry-run.
run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf 'would run:'
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

# wait_for_process PATTERN SECONDS: prints the pid of the newest process whose command line matches PATTERN, waiting
# up to SECONDS for it to appear; fails when none does.
wait_for_process() {
    local pattern="$1" limit="$2" waited=0 pid
    while [[ $waited -lt $limit ]]; do
        pid="$(pgrep -n -f "$pattern" 2>/dev/null)"
        if [[ -n "$pid" ]]; then
            echo "$pid"
            return 0
        fi
        sleep 1
        waited=$((waited + 1))
    done
    return 1
}

# attach_leaks NAME PID: records a Leaks trace of PID until it exits.
attach_leaks() {
    run "$XCTRACE" record --template Leaks --attach "$2" --output "$RUN/$1.trace" --no-prompt
}

# fabric_leaks NAME: exports the leaks table of the trace NAME and counts the leaks whose responsible image is
# Fabric's; prints the count.
fabric_leaks() {
    local trace="$RUN/$1.trace" xml="$RUN/$1-leaks.xml" pattern
    if [[ $DRY_RUN -eq 1 ]]; then
        run "$XCTRACE" export --input "$trace" --xpath '/trace-toc/run[@number="1"]/data/table[@schema="leaks"]' --output "$xml"  >&2
        echo 0
        return 0
    fi
    "$XCTRACE" export --input "$trace" --xpath '/trace-toc/run[@number="1"]/data/table[@schema="leaks"]' --output "$xml" >/dev/null 2>&1 \
        || { echo "profile.sh: the leaks of $trace could not be exported" >&2; echo 1; return 0; }
    pattern="Fabric\\.app/Contents/MacOS/Fabric|/FabricBench([^A-Za-z]|$)|FabricPackageTests|${REPO_ROOT//\//\\/}"
    grep -E "library|image" "$xml" | grep -cE "$pattern"
}

mkdir_run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "would create $RUN"
    else
        mkdir -p "$RUN" || { echo "profile.sh: cannot create $RUN" >&2; exit 1; }
    fi
}

if [[ -n "$SCENARIO" ]]; then
    # One FabricBench scenario under the chosen template.
    mkdir_run
    run swift build -c release --product FabricBench --cache-path "$SWIFTPM_CACHE" --scratch-path "$BUILD" || exit 1
    BENCH="$BUILD/release/FabricBench"
    run "$XCTRACE" record --template "$TEMPLATE" --output "$RUN/$SCENARIO.trace" --no-prompt --launch -- "$BENCH" run "$SCENARIO" --out "$RUN/$SCENARIO.json" \
        || exit 1
    run "$XCTRACE" export --input "$RUN/$SCENARIO.trace" --xpath '/trace-toc/run[@number="1"]/data/table[@schema="os-signpost"]' \
        --output "$RUN/$SCENARIO-signposts.xml" || exit 1
    echo "profile.sh: $RUN/$SCENARIO.trace, its report and its signpost intervals"
    exit 0
fi

mkdir_run

# 1. The ledger and reconciler benches, attached through their test process.
BUDGET="$BUILD/budget-release"
TESTING_FLAGS=()
case "$DEVELOPER" in
    */CommandLineTools*) TESTING_FLAGS+=(-Xswiftc -load-plugin-library -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib) ;;
esac
run swift build --build-tests -c release -Xswiftc -enable-testing --cache-path "$SWIFTPM_CACHE" --scratch-path "$BUDGET" ${TESTING_FLAGS[@]+"${TESTING_FLAGS[@]}"} \
    || exit 1
if [[ $DRY_RUN -eq 1 ]]; then
    run swift test --skip-build -c release -Xswiftc -enable-testing --cache-path "$SWIFTPM_CACHE" --scratch-path "$BUDGET" --no-parallel \
        --filter 'Ledger.*Budget|Reconciler.*Budget'
    attach_leaks benches "<test process>"
else
    (cd "$REPO_ROOT" && swift test --skip-build -c release -Xswiftc -enable-testing --cache-path "$SWIFTPM_CACHE" --scratch-path "$BUDGET" \
        --no-parallel --filter 'Ledger.*Budget|Reconciler.*Budget' > "$RUN/benches.log" 2>&1) &
    TESTS=$!
    if PID="$(wait_for_process "$BUDGET/.*PackageTests" 120)"; then
        attach_leaks benches "$PID" || STATUS=1
    else
        echo "profile.sh: the bench test process did not start" >&2
        STATUS=1
    fi
    wait "$TESTS" || { echo "profile.sh: the benches failed (see $RUN/benches.log)" >&2; STATUS=1; }
fi
LEAKS="$(fabric_leaks benches)"
[[ "$LEAKS" == 0 ]] || { echo "profile.sh: $LEAKS leak(s) attributed to Fabric in the ledger and reconciler benches" >&2; STATUS=1; }

# 2. PN-S28b: the bundled agent role's idle soak in the gui suite, attached through the agent process.
if [[ $DRY_RUN -eq 1 ]]; then
    run env FABRIC_REPORT=1 "$SCRIPT_DIR/test.sh" gui --opt-in -- --filter bundledAgentIdleFootprintOverTwoHoursReport
    attach_leaks agent-soak "<agent process>"
else
    (FABRIC_REPORT=1 "$SCRIPT_DIR/test.sh" gui --opt-in -- --filter bundledAgentIdleFootprintOverTwoHoursReport > "$RUN/agent-soak.log" 2>&1) &
    SOAK=$!
    if PID="$(wait_for_process "Fabric\\.app/Contents/MacOS/Fabric --fabric-role=agent" 1800)"; then
        attach_leaks agent-soak "$PID" || STATUS=1
    else
        echo "profile.sh: the bundled agent did not start" >&2
        STATUS=1
    fi
    wait "$SOAK" || { echo "profile.sh: the soak failed (see $RUN/agent-soak.log)" >&2; STATUS=1; }
fi
LEAKS="$(fabric_leaks agent-soak)"
[[ "$LEAKS" == 0 ]] || { echo "profile.sh: $LEAKS leak(s) attributed to Fabric in the agent's idle soak" >&2; STATUS=1; }

echo "profile.sh: traces in $RUN"
exit $STATUS
