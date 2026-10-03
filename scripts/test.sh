#!/usr/bin/env bash
# The one entry point for Fabric's test suites (ES 1.13.6, BB 1.5).
#
# Usage: scripts/test.sh <suite> [--coverage] [--opt-in] [--scratch-path DIR] [-- extra swift test arguments]
#
#   --scratch-path DIR  SwiftPM build folder for every `swift build` and `swift test` call of the run (and for
#                       lint.sh), so parallel verifiers and worktrees do not collide on `.build`; the
#                       FABRIC_SCRATCH_PATH environment value does the same, the option wins
#
# Suites that run under `swift test` (a test target or name filter each, see `run_suite`):
#   unit         every library's tests plus the tooling tests
#   integration  one runtime against tuwunel (FabricIntegrationTests)
#   interop      Fabric against nio, vodozemac, aiortc (FabricInteropTests, calls excluded)
#   calls        the call tests of FabricInteropTests (names containing Calls)
#   system       FabricHost processes (FabricSystemTests)
#   ui           FabricUITests
#   locale       the wire-bytes tests under tr_TR, ar_EG and fa_IR (names containing WireBytes)
#   long         soaks and 4 GB transfers (names containing Long); not part of `all`
#   all          every suite above plus bench, except long
# Opt-in suites (refused without --opt-in):
#   keychain     writes the login keychain from the signed bundle (EI 4.2); needs the owner at the machine
#   platform     the wave-0 probes and PN's platform tests on the scratch identifier, unattended: interface steps
#                go through build/Fabric Test Driver.app (scripts/bundle-test-driver.sh, PN 4.2), which needs a
#                one-time Accessibility grant; without it the run stops before any test with the exact step.
#                Settings it changes are restored; every recorded fact ends up in
#                <run>/platform-facts/summary.json and build/platform-facts-summary.json
#   gui          the bundled app and app benchmarks; needs the owner at the machine
# Dispatch-only subcommands (outside `swift test`, the scripts belong to later packages; `bench` also runs
# inside `all`):
#   bench          scripts/bench.sh
#   profile        scripts/profile.sh
#   gui-automation scripts/gui-automation.sh
#   gui-notify     scripts/gui-automation.sh gui-notify
#
# Environment overrides: FABRIC_TUWUNEL, FABRIC_PYTHON, FABRIC_MAX_SERVERS, FABRIC_KEEP_RUN_DIRS=1,
# FABRIC_SCRATCH_PATH.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TOOLS="$REPO_ROOT/.tools"
SWIFTPM_CACHE="$TOOLS/swiftpm-cache"
TESTING_MACROS="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"

fail() { echo "test.sh: $*" >&2; exit 1; }

SUITE="${1:-}"
[[ -n "$SUITE" ]] || fail "no suite given; see the header of scripts/test.sh"
shift
COVERAGE=0
OPT_IN=0
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
EXTRA=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --coverage) COVERAGE=1; shift ;;
        --opt-in) OPT_IN=1; shift ;;
        --scratch-path)
            [[ $# -ge 2 ]] || fail "--scratch-path needs a folder"
            SCRATCH_PATH="$2"; shift 2 ;;
        --) shift; EXTRA=("$@"); break ;;
        *) fail "unknown argument $1" ;;
    esac
done

# The build folder is an option of `swift build` and `swift test` alike, but `swift build` never sees EXTRA, so
# a copy there would split one run across two folders.
for argument in ${EXTRA[@]+"${EXTRA[@]}"}; do
    case "$argument" in
        --scratch-path | --scratch-path=*) fail "pass --scratch-path before the -- separator, not after it" ;;
    esac
done
if [[ -n "$SCRATCH_PATH" ]]; then
    case "$SCRATCH_PATH" in /*) ;; *) SCRATCH_PATH="$PWD/$SCRATCH_PATH" ;; esac
    export FABRIC_SCRATCH_PATH="$SCRATCH_PATH"
fi

case "$SUITE" in
    unit | integration | interop | calls | system | ui | locale | long | all | keychain | platform | gui) ;;
    bench | profile | gui-automation | gui-notify) ;;
    *) fail "unknown suite $SUITE" ;;
esac

# Dispatch-only subcommands never reach swift test.
dispatch() {
    local script="$SCRIPT_DIR/$1"; shift
    [[ -x "$script" ]] || fail "${script#$REPO_ROOT/} is not present yet (it is owned by a later package)"
    exec "$script" "$@" ${EXTRA[@]+"${EXTRA[@]}"}
}
case "$SUITE" in
    profile) dispatch profile.sh ;;
    gui-automation) dispatch gui-automation.sh ;;
    gui-notify) dispatch gui-automation.sh gui-notify ;;
esac

case "$SUITE" in
    keychain | gui)
        [[ $OPT_IN -eq 1 ]] || fail "the $SUITE suite is opt-in and needs the owner present; pass --opt-in" ;;
    platform)
        [[ $OPT_IN -eq 1 ]] || fail "the platform suite is opt-in: it changes settings of this Mac and restores them; pass --opt-in" ;;
esac

# 1. Preflight: a missing tool fails the run with its name, never a silent skip.
FABRIC_TUWUNEL="${FABRIC_TUWUNEL:-$TOOLS/bin/tuwunel}"
FABRIC_PYTHON="${FABRIC_PYTHON:-$TOOLS/venv/bin/python}"

for tool in swift jq curl shasum unzip awk sed find; do
    command -v "$tool" >/dev/null 2>&1 || fail "required tool $tool is missing from PATH"
done
"$FABRIC_TUWUNEL" --version >/dev/null 2>&1 || fail "tuwunel is missing or does not run: $FABRIC_TUWUNEL"
[[ -x "$FABRIC_PYTHON" ]] || fail "python is missing: $FABRIC_PYTHON"
for module in nio vodozemac aiortc av aiohttp jsonschema yaml; do
    "$FABRIC_PYTHON" -c "import $module" >/dev/null 2>&1 || fail "python module $module is missing in $FABRIC_PYTHON"
done
"$SCRIPT_DIR/fetch-webrtc.sh" || fail "WebRTC is not available"
"$SCRIPT_DIR/lint.sh" || fail "lint failed"

# 2. Environment of the run.
RUN_ROOT="$TOOLS/run"
FABRIC_RUN_DIR="$RUN_ROOT/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$FABRIC_RUN_DIR"
CPUS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
FABRIC_MAX_SERVERS="${FABRIC_MAX_SERVERS:-$(( CPUS / 2 > 4 ? 4 : (CPUS / 2 < 1 ? 1 : CPUS / 2) ))}"
export FABRIC_REPO_ROOT="$REPO_ROOT" FABRIC_TUWUNEL FABRIC_PYTHON FABRIC_RUN_DIR FABRIC_MAX_SERVERS

# The platform suite's interface driver (PN 4.2), reached over the JSON-lines files of its channel folder.
DRIVER_CHANNEL=""

# driver_await ID SECONDS: prints the driver's response line with ID once it appears; fails after SECONDS.
driver_await() {
    local id="$1" limit=$(( $2 * 10 )) waited=0 line
    while [[ $waited -lt $limit ]]; do
        line="$(jq -c --arg id "$id" 'select(.id == $id)' "$DRIVER_CHANNEL/responses.jsonl" 2>/dev/null | tail -n 1)"
        if [[ -n "$line" ]]; then
            printf '%s\n' "$line"
            return 0
        fi
        sleep 0.1
        waited=$((waited + 1))
    done
    return 1
}

# driver_request NAME COMMAND_JSON TIMEOUT_MS: sends one request and prints its response line.
driver_request() {
    local id="$1-$$-$RANDOM"
    printf '{"id":"%s","timeoutMilliseconds":%s,"command":%s}\n' "$id" "$3" "$2" >> "$DRIVER_CHANNEL/requests.jsonl" \
        || return 1
    driver_await "$id" $(( $3 / 1000 + 15 ))
}

# driver_start: assembles and starts the driver, refuses the run with the owner's one-time step when it is not
# trusted for Accessibility, restores whatever an earlier run left changed, and exports the channel for the tests.
driver_start() {
    local app hello trust restored
    app="$("$SCRIPT_DIR/bundle-test-driver.sh" --scratch-path "$REPO_ROOT/build/platform-swiftpm" | tail -n 1)" \
        || fail "the test driver could not be assembled (scripts/bundle-test-driver.sh)"
    DRIVER_CHANNEL="$FABRIC_RUN_DIR/driver"
    mkdir -p "$DRIVER_CHANNEL" && : > "$DRIVER_CHANNEL/requests.jsonl" && : > "$DRIVER_CHANNEL/responses.jsonl" \
        || fail "cannot create the driver channel $DRIVER_CHANNEL"
    open -g -n "$app" --args --channel "$DRIVER_CHANNEL" || fail "LaunchServices could not start $app"
    hello="$(driver_await hello 20)" || fail "the test driver did not answer in $DRIVER_CHANNEL/responses.jsonl"
    trust="$(jq -r '.result.status.report.accessibility' <<<"$hello")"
    if [[ "$trust" != granted ]]; then
        driver_request quit '{"quit":{}}' 5000 >/dev/null
        DRIVER_CHANNEL=""
        fail "Accessibility is not granted to the test driver, so the platform suite cannot run unattended. $(jq -r '.result.status.report.instruction' <<<"$hello") Then run scripts/test.sh platform --opt-in again."
    fi
    restored="$(driver_request restore '{"restoreAll":{}}' 120000)" || fail "the test driver did not answer restoreAll"
    jq -e '.result.restored' <<<"$restored" >/dev/null || fail "settings left by an earlier run could not be restored: $restored"
    export FABRIC_TEST_DRIVER_CHANNEL="$DRIVER_CHANNEL"
}

# driver_stop: restores every setting the tests changed and quits the driver (runs on every exit).
driver_stop() {
    [[ -n "$DRIVER_CHANNEL" ]] || return 0
    driver_request restore '{"restoreAll":{}}' 120000 | jq -e '.result.restored' >/dev/null \
        || echo "test.sh: WARNING the test driver could not restore every setting; see $DRIVER_CHANNEL/responses.jsonl" >&2
    driver_request quit '{"quit":{}}' 5000 >/dev/null || true
    DRIVER_CHANNEL=""
}

# platform_summary STATUS: merges every recorded platform fact into <run>/platform-facts/summary.json (one key
# per check, plus `_run`) and copies it to build/platform-facts-summary.json.
platform_summary() {
    local facts="$FABRIC_RUN_DIR/platform-facts" outcome=passed file
    [[ "$1" -eq 0 ]] || outcome=failed
    mkdir -p "$facts" || return 1
    {
        jq -n --arg outcome "$outcome" --arg run "$FABRIC_RUN_DIR" '{"_run": {"outcome": $outcome, "folder": $run}}'
        for file in "$facts"/*.json; do
            [[ -f "$file" && "${file##*/}" != summary.json ]] || continue
            jq --arg check "$(basename "$file" .json)" '{($check): .}' "$file"
        done
    } | jq -s 'add' > "$facts/summary.json.tmp" && mv "$facts/summary.json.tmp" "$facts/summary.json" || {
        echo "test.sh: cannot write $facts/summary.json" >&2
        return 1
    }
    mkdir -p "$REPO_ROOT/build" && cp "$facts/summary.json" "$REPO_ROOT/build/platform-facts-summary.json" || return 1
    echo "test.sh: platform facts of $(( $(jq 'length' "$facts/summary.json") - 1 )) checks in $facts/summary.json (copied to build/platform-facts-summary.json)"
}

# 5. Afterwards (runs on every exit): restore and quit the driver, kill what still holds this run directory,
# prune old run directories.
cleanup() {
    local pids pid
    driver_stop
    pids="$(lsof -t +D "$FABRIC_RUN_DIR" 2>/dev/null | sort -u | grep -vx "$$" || true)"
    for pid in $pids; do kill -TERM "$pid" 2>/dev/null || true; done
    if [[ -n "$pids" ]]; then
        sleep 2
        for pid in $pids; do kill -KILL "$pid" 2>/dev/null || true; done
    fi
    if [[ "${FABRIC_KEEP_RUN_DIRS:-0}" != "1" ]]; then
        find "$RUN_ROOT" -mindepth 1 -maxdepth 1 -type d -mtime +0 ! -path "$FABRIC_RUN_DIR" -exec rm -rf {} + 2>/dev/null || true
    fi
}
trap cleanup EXIT

# 3. Build. The Testing macros plugin flag is only needed with the Command Line Tools selected (BB F16).
SWIFT_FLAGS=(--cache-path "$SWIFTPM_CACHE")
case "$(xcode-select -p 2>/dev/null)" in
    */CommandLineTools*) SWIFT_FLAGS+=(-Xswiftc -load-plugin-library -Xswiftc "$TESTING_MACROS") ;;
esac
[[ -n "$SCRATCH_PATH" ]] && SWIFT_FLAGS+=(--scratch-path "$SCRATCH_PATH")
[[ $COVERAGE -eq 1 ]] && SWIFT_FLAGS+=(--enable-code-coverage)

# The platform suite needs its interface driver before anything is built for the tests, so a missing
# Accessibility grant stops the run at once with the owner's one-time step.
[[ "$SUITE" == platform ]] && driver_start

(cd "$REPO_ROOT" && swift build --build-tests "${SWIFT_FLAGS[@]}") || fail "swift build failed"
BIN_PATH="$(cd "$REPO_ROOT" && swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"
export FABRIC_HOST_BIN="$BIN_PATH/FabricHost"

case "$SUITE" in
    keychain | platform | gui) export FABRIC_OPT_IN_SUITE="$SUITE" ;;
esac

# swift_test LABEL ARGS...: one `swift test` run; a filter that matches nothing is announced, not hidden.
swift_test() {
    local label="$1"; shift
    local log="$FABRIC_RUN_DIR/swift-test-$label.log" status
    (cd "$REPO_ROOT" && swift test --skip-build "${SWIFT_FLAGS[@]}" "$@" ${EXTRA[@]+"${EXTRA[@]}"}) 2>&1 | tee "$log"
    status="${PIPESTATUS[0]}"
    if grep -q "No matching test cases were run" "$log"; then
        echo "test.sh: NOTICE suite $label matched no tests" >&2
    fi
    return "$status"
}

# Everything `unit` leaves to another suite: the four integration-style targets, the opt-in and long suites that
# are selected by name (an opt-in test in a library test target must not run without the owner present) and the
# suites that run on their own (Calls, WireBytes) so no test runs twice.
UNIT_SKIPS=(
    --skip FabricIntegrationTests --skip FabricInteropTests --skip FabricSystemTests --skip FabricUITests
    --skip Keychain --skip Platform --skip Gui --skip Long --skip Calls --skip WireBytes
)

run_suite() {
    case "$1" in
        unit) swift_test unit "${UNIT_SKIPS[@]}" ;;
        integration) swift_test integration --filter FabricIntegrationTests ;;
        interop) swift_test interop --filter FabricInteropTests --skip Calls ;;
        calls) swift_test calls --filter Calls ;;
        system) swift_test system --filter FabricSystemTests ;;
        ui) swift_test ui --filter FabricUITests ;;
        long) swift_test long --filter Long ;;
        keychain) swift_test keychain --filter Keychain ;;
        platform)
            local status=0
            swift_test platform --filter Platform || status=1
            platform_summary "$status" || status=1
            return $status ;;
        gui) swift_test gui --filter Gui ;;
        locale)
            local locale status=0
            for locale in tr_TR ar_EG fa_IR; do
                LANG="$locale.UTF-8" LC_ALL="$locale.UTF-8" FABRIC_LOCALE="$locale" swift_test "locale-$locale" --filter WireBytes || status=1
            done
            return $status ;;
        bench)
            [[ -x "$SCRIPT_DIR/bench.sh" ]] || { echo "test.sh: scripts/bench.sh is not present yet (owned by W0.6)" >&2; return 1; }
            "$SCRIPT_DIR/bench.sh" ${EXTRA[@]+"${EXTRA[@]}"} ;;
    esac
}

# 4. Suites.
OVERALL=0
case "$SUITE" in
    all)
        for suite in unit integration interop calls system ui locale bench; do
            run_suite "$suite" || { echo "test.sh: suite $suite failed" >&2; OVERALL=1; }
        done ;;
    *) run_suite "$SUITE" || OVERALL=1 ;;
esac
exit $OVERALL
