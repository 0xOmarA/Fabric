#!/usr/bin/env bash
# Builds the named test targets and what they depend on, nothing else, and runs their tests: the inner loop of work
# on a few modules.
#
# Usage: scripts/test-target.sh <TestTarget>... [--build-only] [--scratch-path DIR] [--configuration debug|release]
#                                [-- HELPER ARGUMENTS...]
#   scripts/test-target.sh FabricSyncTests --scratch-path .build/b
#   scripts/test-target.sh FabricCoreTests FabricJSONTests --scratch-path .build/b -- --filter 'AccountFolderTests'
#   scripts/test-target.sh FabricUITests --build-only --scratch-path .build/b
#   FABRIC_REPORT=1 scripts/test-target.sh FabricCapabilityTests --configuration release --scratch-path .build/b -- \
#       --filter SynapseFirstSyncReportTests     # the first-sync report on code compiled as the shipped app is
#
# scripts/test.sh builds the whole package with every test target (`swift build --build-tests`) before any suite,
# whatever its --filter. This runs `swift build --target <TestTarget>` for each target named, which builds that test
# bundle and the library targets it depends on, and then runs each bundle the way scripts/test.sh's unit suite runs a
# bundle: through SwiftPM's swiftpm-testing-helper, with the testing frameworks and the build's products on the
# loader's paths, and with TMPDIR and the test scratch root in a folder of .build/test-tmp that is deleted when the run
# ends. The executables a target's tests start from the build products are built with it (`RUNTIME_EXECUTABLES`). Arguments
# after `--` go to every bundle's helper as they are: --filter PATTERN, --skip PATTERN,
# --repetitions N. A bundle that the filter leaves without tests says so and does not fail the run, unless no bundle
# ran a test (exit 69, as Swift Testing exits). The opt-in suites stay off (their tests check FABRIC_OPT_IN_SUITE,
# which this never sets); the calls and wire-bytes suites are skipped as `unit` skips them. --build-only builds and
# runs nothing. --configuration release builds and runs everything optimised, as the app ships (SwiftPM keeps its
# products in a folder of their own beside the debug ones, so the two never mix); debug is the default.
#
# A bundle passes only when its process exits 0 and the run's own record says it ended: every test, case and suite
# that started ended, the event stream holds the run's end, and the final "Test run with N tests" line names as many
# tests as started or were skipped (scripts/lib/run-ended.py). A process that exits 0 before that (a test that calls exit(0), or runs
# AppKit's event loop until the application terminates) fails its bundle with "the test process ended before the run
# finished", naming the tests that started and did not end. A bundle whose process exits 69 (the arguments select no
# test in it) is no failure when its record shows that no test started, and fails by name when one did; so one filter
# over several targets passes when the suites it names ran in any of them, and a filter that selects nothing in any of
# them exits 69.
#
# A bundle in which no test ends for 300 s (FABRIC_TARGET_STALL_SECONDS) is stopped, as scripts/test.sh's watchdog
# stops one (scripts/lib/stall-stop.py). The test process's stall watch prints every thread's stack and a verdict four
# fifths into that bound, and the process is stopped on the verdict: busy, parked or slow fail the bundle, naming the
# tests that started and did not end; starved stops it too but says first "STARVED, NOT A TEST FAILURE ... run it
# again", and a run whose only stopped bundles starved exits 75 (EX_TEMPFAIL), not 1. The watch writes its verdict
# into the file stall-stop.py writes when it stops the process (FABRIC_STALL_VERDICT, <run>/stall-<target>.txt), in the
# form scripts/test.sh reads from its own calls' files: the verdict's word, its line, and the line of tests not ended.
#
# A test process whose memory footprint passes FABRIC_TEST_MEMORY_LIMIT_GB (8 unless set) is ended at once by the same
# stopper and fails its bundle with "test process ended by the memory guard at N GB (resident R GB) while <tests> ran"
# (scripts/lib/stall-stop.py says how the footprint is read; compressed memory counts).
#
# It is not a suite run: no run report, no history. Run it through the machine limiter, whose timeout
# ends a run that hangs. Each bundle writes its event stream into the run folder, so the in-process stall watch
# (FabricTestScratchTesting's `StallWatch`) follows it and, once no test ended for FABRIC_STALL_STACK_SECONDS (240
# unless set), writes the main thread's stack and the tests started and not ended into the output. A target whose tests start FabricHost or servers (integration, interop, system, design,
# capability) runs through scripts/test.sh, and the suites a brief names and lint always do.
set -uo pipefail

fail() { echo "test-target.sh: $*" >&2; exit 1; }

# Every build this script makes is the tests channel, the default of every build. Only scripts/bundle.sh names
# another channel, through FABRIC_BUILD_CHANNEL and FABRIC_BUILD_BENCHMARKS in the environment of its own `swift build`
# alone; with either set here, the tests would be compiled under a real app's names.
[[ -z "${FABRIC_BUILD_CHANNEL+set}${FABRIC_BUILD_BENCHMARKS+set}" ]] || fail "FABRIC_BUILD_CHANNEL or FABRIC_BUILD_BENCHMARKS is set in the environment; only scripts/bundle.sh sets them, for its own build of a bundle, and a test, check or lint build must be the tests channel: unset them and run again"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TOOLS="$REPO_ROOT/.tools"
NO_TESTS=69

TARGETS=()
SCRATCH=()
BUILD_ONLY=0
CONFIGURATION=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --scratch-path) [[ $# -ge 2 ]] || fail "--scratch-path needs a folder"; SCRATCH=(--scratch-path "$2"); shift 2 ;;
        --scratch-path=*) SCRATCH=(--scratch-path "${1#--scratch-path=}"); shift ;;
        --build-only) BUILD_ONLY=1; shift ;;
        --configuration)
            [[ $# -ge 2 ]] || fail "--configuration needs debug or release"
            case "$2" in debug|release) CONFIGURATION=(--configuration "$2") ;; *) fail "--configuration is debug or release, not $2" ;; esac
            shift 2 ;;
        --) shift; break ;;
        -*) fail "unknown option $1 (helper arguments go after --)" ;;
        *) TARGETS+=("$1"); shift ;;
    esac
done
[[ ${#TARGETS[@]} -gt 0 ]] \
    || fail "usage: scripts/test-target.sh <TestTarget>... [--build-only] [--scratch-path DIR] [-- HELPER ARGUMENTS...]"
for target in "${TARGETS[@]}"; do
    [[ -d "$REPO_ROOT/Tests/$target" || "$target" == FabricPlatformChecks ]] || fail "$target is not a test target (no Tests/$target)"
done
# FabricPlatformChecks needs the platform driver that scripts/test.sh starts and assembles real bundles with
# scripts/bundle.sh; run alone, its checks stall until the stall watch stops them (2026-11-15). Building it is harmless.
if [[ $BUILD_ONLY -eq 0 ]]; then
    for target in "${TARGETS[@]}"; do
        [[ "$target" != FabricPlatformChecks ]] \
            || fail "FabricPlatformChecks does not run here: it needs the test driver and assembles real bundles, and run alone its checks stall; run it with scripts/test.sh platform --opt-in"
    done
fi

# The executables a test target's tests start, `<Target>:<Executable>[ <Executable>...]`, as scripts/test.sh's table of
# the same name: FabricHost (through `HostExecutable` and FABRIC_HOST_BIN), the app beside it, and the programs a test
# finds beside its own test bundle (the bridge; the app the platform checks' role dispatch checks start, which run
# without the platform suite's opt-in). `swift build --target` builds none of them, so each is built with its target,
# and a test never runs a program older than the code it checks or fails for one this folder never built;
# FabricToolingTests' TestTargetProductsTests checks both tables against the targets' sources.
RUNTIME_EXECUTABLES=(
    "FabricSystemTests:FabricHost Fabric" "FabricInteropTests:FabricHost" "FabricCapabilityTests:FabricHost" "FabricMCPRelayTests:FabricMCPBridge"
    "FabricPlatformChecks:Fabric"
)

cd "$REPO_ROOT" || fail "cannot enter $REPO_ROOT"
# swiftpm COMMAND...: runs a `swift build` command without the variables that differ from one job of the machine
# limiter to the next. SwiftPM keeps the evaluated Package.swift in a cache whose key holds the whole environment, so
# the job's own id (TESTQ_JOB, read only by test processes) and the limiter's compiler count (FABRIC_BUILD_JOBS, which
# the limiter's `swift` launcher turns into `--jobs N`; it is passed here as that option instead) made every job compile
# and run the manifest again, about a second before the build starts. The test processes still get both variables.
swiftpm() {
    (
        unset TESTQ_JOB
        if [[ -n "${FABRIC_BUILD_JOBS:-}" && "$1 $2" == "swift build" ]]; then
            jobs="$FABRIC_BUILD_JOBS"
            unset FABRIC_BUILD_JOBS
            exec "$1" "$2" --jobs "$jobs" "${@:3}"
        fi
        exec "$@"
    )
}
# The folder of the products: SwiftPM points `<build folder>/<configuration>` at it on every build. The link is taken
# only when the last build of this run wrote it (its own time is not older than that build's start), so a link left by
# another build system or an older layout is never read; otherwise `swift build --show-bin-path` names the folder, as
# before. That call starts the package manager once more, 0.7 to 0.8 s of a run whose build has nothing to do.
BUILD_FOLDER="${SCRATCH[1]:-.build}"
[[ "$BUILD_FOLDER" == /* ]] || BUILD_FOLDER="$REPO_ROOT/$BUILD_FOLDER"
LINK="$BUILD_FOLDER/${CONFIGURATION[1]:-debug}"
last_build_start=0
for target in "${TARGETS[@]}"; do
    last_build_start="$(date +%s)"
    swiftpm swift build --target "$target" ${SCRATCH[@]+"${SCRATCH[@]}"} ${CONFIGURATION[@]+"${CONFIGURATION[@]}"} || fail "swift build --target $target failed"
    for entry in "${RUNTIME_EXECUTABLES[@]}"; do
        [[ "${entry%%:*}" == "$target" ]] || continue
        for product in ${entry#*:}; do
            last_build_start="$(date +%s)"
            swiftpm swift build --product "$product" ${SCRATCH[@]+"${SCRATCH[@]}"} ${CONFIGURATION[@]+"${CONFIGURATION[@]}"} || fail "swift build --product $product failed"
        done
    done
done
[[ $BUILD_ONLY -eq 0 ]] || exit 0
if [[ -L "$LINK" && "$(stat -f %m "$LINK")" -ge "$last_build_start" ]] && BIN_PATH="$(cd -P "$LINK" 2>/dev/null && pwd -P)"; then
    :
else
    BIN_PATH="$(swiftpm swift build ${SCRATCH[@]+"${SCRATCH[@]}"} ${CONFIGURATION[@]+"${CONFIGURATION[@]}"} --show-bin-path)" || fail "swift build --show-bin-path failed"
fi

HELPER="${FABRIC_TESTING_HELPER:-$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper}"
[[ -x "$HELPER" ]] || fail "no swiftpm-testing-helper at $HELPER"
PLATFORM="$(xcrun --show-sdk-platform-path)" && SDK="$(xcrun --show-sdk-path)" || fail "xcrun names no macOS platform"

mkdir -p "$REPO_ROOT/.build/test-tmp" || fail "cannot create .build/test-tmp"
RUN_TMP="$(mktemp -d "$REPO_ROOT/.build/test-tmp/target-XXXXXXXX")" || fail "cannot create a run folder in .build/test-tmp"
# On exit: the bundle checks' agent jobs a stopped test left loaded (scripts/lib/gui-bundle.sh), then the folder.
trap 'declare -F gui_bundle_jobs_sweep >/dev/null && gui_bundle_jobs_sweep "$RUN_TMP"; rm -rf "$RUN_TMP"' EXIT
# A stop sent to this run's process group (the machine limiter cancelling or timing out the job) reaches stall-stop.py
# too, which passes it on to the test process's own session and returns once that process ended. Bash runs a trap only
# after its foreground command returns, so with these the run folder above is deleted after the test process ended,
# never under it; without them bash would end at once, and on 2026-11-15 a cancelled run's test process went on alone
# without its folder, its stores failing, until it aborted with a crash report.
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP
mkdir -p "$RUN_TMP/tmp" "$RUN_TMP/test-scratch" || fail "cannot create the run folder $RUN_TMP"

# A run that holds FabricSystemTests holds its bundle checks, which copy the gui-suite bundle (scripts/lib/gui-bundle.sh):
# assembled once from this run's build, before the tests start, and named to them in FABRIC_GUI_BUNDLE.
GUI_BUNDLE=()
for target in "${TARGETS[@]}"; do
    [[ "$target" == FabricSystemTests ]] || continue
    # shellcheck source=lib/gui-bundle.sh
    source "$SCRIPT_DIR/lib/gui-bundle.sh" || fail "cannot read scripts/lib/gui-bundle.sh"
    bundle="$(gui_bundle_assemble "${SCRATCH[1]:-}" "$RUN_TMP/gui-bundle" "${CONFIGURATION[1]:-debug}")" \
        || fail "assembling the gui-suite bundle the bundle checks copy failed"
    GUI_BUNDLE=("FABRIC_GUI_BUNDLE=$bundle")
done

failed=()
starved=()
tested=0
# The stall bound: no test ended for this long stops the process (scripts/lib/stall-stop.py); the process's own stall
# watch reports four fifths into it, as under scripts/test.sh's watchdog.
STALL_SECONDS="${FABRIC_TARGET_STALL_SECONDS:-300}"
[[ "$STALL_SECONDS" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_TARGET_STALL_SECONDS must be a whole number of seconds"
STALL_STACK_SECONDS=$((STALL_SECONDS - STALL_SECONDS / 5))
[[ $STALL_STACK_SECONDS -ge 1 ]] || STALL_STACK_SECONDS=1
for target in "${TARGETS[@]}"; do
    executable="$BIN_PATH/$target.xctest/Contents/MacOS/$target"
    [[ -x "$executable" ]] || fail "no test bundle at $executable"
    echo "test-target.sh: running $target" >&2
    /usr/bin/env TMPDIR="$RUN_TMP/tmp" FABRIC_TEST_SCRATCH_ROOT="$RUN_TMP/test-scratch" FABRIC_REPO_ROOT="$REPO_ROOT" \
        FABRIC_RUN_DIR="$RUN_TMP" FABRIC_HOST_BIN="$BIN_PATH/FabricHost" ${GUI_BUNDLE[@]+"${GUI_BUNDLE[@]}"} \
        FABRIC_TUWUNEL="${FABRIC_TUWUNEL:-$TOOLS/bin/tuwunel}" FABRIC_PYTHON="${FABRIC_PYTHON:-$TOOLS/venv/bin/python}" \
        SDKROOT="$SDK" FABRIC_STALL_STACK_SECONDS="$STALL_STACK_SECONDS" FABRIC_TARGET_STALL_SECONDS="$STALL_SECONDS" \
        FABRIC_STALL_VERDICT="$RUN_TMP/stall-$target.txt" \
        /usr/bin/python3 -I "$SCRIPT_DIR/lib/stall-stop.py" "$RUN_TMP/events-$target.jsonl" "$RUN_TMP/console-$target.txt" \
        "$RUN_TMP/stall-$target.txt" -- \
        `# The loader paths are set here, after the stopper: /usr/bin/python3 is a system binary, and macOS drops every` \
        `# DYLD_ variable when it starts one, so set before it they never reach the test helper.` \
        /usr/bin/env DYLD_FRAMEWORK_PATH="$PLATFORM/Developer/Library/Frameworks:$PLATFORM/Developer/Library/PrivateFrameworks" \
        DYLD_LIBRARY_PATH="$BIN_PATH:$PLATFORM/Developer/usr/lib" \
        "$HELPER" --test-bundle-path "$executable" --skip Keychain --skip Gui --skip 'CallsTests(/|$)' --skip WireBytes "$@" \
        --event-stream-output-path "$RUN_TMP/events-$target.jsonl" "$executable" --testing-library swift-testing
    status=$?
    if [[ $status -eq 124 && -f "$RUN_TMP/stall-$target.txt" ]]; then
        # Stopped on a stall: the verdict decides whether the tests failed or the Mac starved them.
        { read -r verdict; read -r verdict_line; read -r running_line; } <"$RUN_TMP/stall-$target.txt"
        if [[ -z "$running_line" ]]; then
            running_line="$(/usr/bin/python3 -I "$SCRIPT_DIR/lib/run-ended.py" "$RUN_TMP/events-$target.jsonl")"
        fi
        if [[ "$verdict" == starved ]]; then
            echo "test-target.sh: $target: STARVED, NOT A TEST FAILURE: stopped on the test process's stall report, the Mac had no processor to give it; run it again. $verdict_line; $running_line" >&2
            tested=1
            starved+=("$target")
            continue
        fi
        if [[ "$verdict" == memory ]]; then
            echo "test-target.sh: $target: $verdict_line" >&2
        elif [[ -n "$verdict_line" ]]; then
            echo "test-target.sh: $target: stopped on the test process's stall report ($verdict_line); $running_line" >&2
        else
            echo "test-target.sh: $target: stopped: no test ended for $STALL_SECONDS s and the process printed no stall report; $running_line" >&2
        fi
        tested=1
        failed+=("$target")
        continue
    fi
    # An exit status of 0 vouches for nothing by itself: a test that calls exit(0), or runs AppKit's event loop until
    # the application is told to terminate, ends the process with 0 partway through the run. The run's own record has
    # to say it ended (scripts/lib/run-ended.py). Status 69 says the arguments selected no test in this bundle, which
    # the record has to show too: no test or test case started (a process that exits 69 after starting tests fails by
    # name). Such a bundle prints no final "Test run with N tests" line, and is no failure when another bundle ran.
    if [[ $status -eq $NO_TESTS ]]; then
        if ! started="$(/usr/bin/python3 -I "$SCRIPT_DIR/lib/run-ended.py" --none-started "$RUN_TMP/events-$target.jsonl")"; then
            echo "test-target.sh: $target: the test process exited $NO_TESTS (no test selected), but $started" >&2
            status=1
        fi
    elif [[ $status -eq 0 ]] \
        && ! ended="$(/usr/bin/python3 -I "$SCRIPT_DIR/lib/run-ended.py" "$RUN_TMP/events-$target.jsonl" "$RUN_TMP/console-$target.txt")"; then
        echo "test-target.sh: $target: $ended" >&2
        status=1
    fi
    case $status in
        0) tested=1 ;;
        "$NO_TESTS") echo "test-target.sh: $target has no test that the arguments select" >&2 ;;
        *) tested=1; failed+=("$target") ;;
    esac
done
starved_note=""
[[ ${#starved[@]} -eq 0 ]] || starved_note="; starved, run again: ${starved[*]}"
[[ ${#failed[@]} -eq 0 ]] || fail "failed: ${failed[*]}$starved_note"
if [[ ${#starved[@]} -gt 0 ]]; then
    echo "test-target.sh: STARVED, NOT A TEST FAILURE: ${starved[*]}: stopped while the Mac had no processor to give; run again" >&2
    exit 75
fi
[[ $tested -eq 1 ]] || { echo "test-target.sh: no bundle ran a test" >&2; exit "$NO_TESTS"; }
