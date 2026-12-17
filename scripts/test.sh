#!/usr/bin/env bash
# scripts/test.sh all|unit|integration|interop|calls|system|ui|locale|design|lint|report
#   [--scratch-path DIR] [--coverage] [--shard NAME ...] [--keep-renders] [-- --filter PATTERN ...]
# scripts/test.sh keychain|platform|gui --opt-in
# scripts/test-target.sh TARGET... [--configuration debug|release] [--build-only] [-- --filter PATTERN]
# Logs, Swift Testing events and xUnit results are in .tools/run/<run>. Set FABRIC_TEST_PROCESSES
# to limit concurrent bundles. Use --no-parallel after -- to serialize cases inside a bundle.
set -eo pipefail
fail() { echo "test.sh: $*" >&2; exit 1; }
[[ -z "${FABRIC_BUILD_CHANNEL+set}${FABRIC_BUILD_BENCHMARKS+set}" ]] || fail "unset FABRIC_BUILD_CHANNEL and FABRIC_BUILD_BENCHMARKS because only scripts/bundle.sh sets them and a test build must be the tests channel"
unset FABRIC_OPT_IN_SUITE FABRIC_GUI_BUNDLE FABRIC_TEST_DRIVER_CHANNEL SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TOOLS="$REPO_ROOT/.tools"
RUN_ROOT="$TOOLS/run"
SUITE=$1
[[ -n "$SUITE" ]] || fail "choose a suite or all"
shift
CONFIG=debug
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
TARGETS=()
SHARDS=()
OPT_IN=0
COVERAGE=0
BUILD_ONLY=0
KEEP=0
case "$SUITE" in
    profile|gui-automation|gui-notify)
        [[ "$1" != -- ]] || shift
        case "$SUITE" in
            profile) exec "$SCRIPT_DIR/profile.sh" "$@" ;;
            gui-automation) exec "$SCRIPT_DIR/gui-automation.sh" "$@" ;;
            gui-notify) exec "$SCRIPT_DIR/gui-automation.sh" gui-notify "$@" ;;
        esac ;;
    all|targets|unit|integration|interop|calls|system|ui|locale|design|keychain|gui|platform|lint|report) ;;
    *) fail "unknown suite $SUITE" ;;
esac
while (($#)); do
    case "$1" in
        --scratch-path) [[ -n "$2" ]] || fail "missing build folder"; SCRATCH_PATH="$2"; shift 2 ;;
        --scratch-path=*) SCRATCH_PATH="${1#*=}"; shift ;;
        --opt-in) OPT_IN=1; shift ;;
        --coverage) COVERAGE=1; shift ;;
        --shard) [[ "$SUITE" == design && -n "$2" ]] || fail "design --shard needs a name"; SHARDS+=("$2"); shift 2 ;;
        --keep-renders) [[ "$SUITE" == design ]] || fail "only design keeps renders"; KEEP=1; shift ;;
        --build-only) BUILD_ONLY=1; shift ;;
        --configuration) [[ "$2" == debug || "$2" == release ]] || fail "expected debug or release"; CONFIG=$2; shift 2 ;;
        --) shift; break ;;
        Fabric*Tests|FabricPlatformChecks)
            [[ "$SUITE" == targets && "$1" =~ ^Fabric[A-Za-z0-9_]+$ ]] || fail "unexpected target $1"
            [[ "$1" != FabricPlatformChecks ]] || platform_target=1
            TARGETS+=("$1"); shift ;;
        *) fail "unknown option $1" ;;
    esac
done
case "$SUITE" in
    keychain|platform|gui)
        (( OPT_IN )) || fail "the $SUITE suite is opt-in; pass --opt-in"
        export FABRIC_OPT_IN_SUITE="$SUITE" ;;
    targets)
        (( ${#TARGETS[@]} > 0 )) || fail "name at least one test target"
        [[ -z "$platform_target" || $BUILD_ONLY == 1 ]] || fail "FabricPlatformChecks needs the test driver and assembles real bundles; run it with scripts/test.sh platform --opt-in" ;;
    report)
        CONFIG=release
        SCRATCH_PATH="${SCRATCH_PATH:-$REPO_ROOT/.build}/report-release"
        if (( OPT_IN )); then export FABRIC_OPT_IN_SUITE=gui; fi ;;
esac
[[ "$SCRATCH_PATH" == /* || -z "$SCRATCH_PATH" ]] || SCRATCH_PATH="$PWD/$SCRATCH_PATH"
export FABRIC_SCRATCH_PATH="$SCRATCH_PATH"
cd "$REPO_ROOT"
SDKROOT="$(env -u SDKROOT xcrun --sdk macosx --show-sdk-path)"
export SDKROOT
if [[ "$SUITE" == lint ]]; then exec "$SCRIPT_DIR/lint.sh" "$@"; fi

# Keep temporary stores, keychain namespaces and every process's files isolated. A child
# inherits the run lock so even an interruption cannot make a later run sweep its folder.
TEST_TMP_ROOT="$REPO_ROOT/.build/test-tmp"
MOUNT_TOOL=/sbin/mount
HDIUTIL_TOOL=/usr/bin/hdiutil
command -v perl >/dev/null 2>&1 || fail "required tool perl is missing from PATH (it takes the run folder's locks)"

# lock_descriptor FD wait|now: an exclusive flock on the open file of descriptor FD, which this shell and every
# process it starts share; `wait` blocks until it is free, `now` fails at once when another open file holds it.
lock_descriptor() {
    perl -MFcntl=:flock -e '
        open(my $fh, ">>&=", $ARGV[0]) or exit 2;
        flock($fh, $ARGV[1] eq "wait" ? LOCK_EX : LOCK_EX | LOCK_NB) or exit 1;
        exit 0' "$1" "$2"
}

# detach_volumes_under DIR: force-unmounts every volume mounted below DIR, deepest first: a disk-full test's image
# (DiskImage, ES 1.13.5) stays attached when its test process is killed, and a folder holding a mount point cannot
# be deleted, so a killed run would keep its folder for good.
detach_volumes_under() {
    local point
    "$MOUNT_TOOL" | DIR="$1" perl -ne 'print "$1\n" if m{ on (\Q$ENV{DIR}\E/.*) \([^()]*\)$}' | sort -r | while IFS= read -r point; do
        "$HDIUTIL_TOOL" detach -force -quiet "$point" >/dev/null 2>&1 || true
    done
}

# sweep_run_folders ROOT: deletes every run-* folder of ROOT that no live process uses (see above), after detaching
# the volumes a killed test left mounted in it (detach_volumes_under); a folder without run.lock is half made or
# from an older runner, and no run can be making one during the sweep.
sweep_run_folders() {
    MOUNT_TOOL="$MOUNT_TOOL" HDIUTIL_TOOL="$HDIUTIL_TOOL" perl -MFcntl=:flock -e '
        my $root = $ARGV[0];
        opendir(my $listing, $root) or exit 0;
        my @runs = grep { /^run-/ && -d "$root/$_" } readdir($listing);
        closedir($listing);
        for my $run (@runs) {
            my $folder = "$root/$run";
            my (@held, $busy, @locks);
            if (opendir(my $scratch, "$folder/test-scratch")) {
                @locks = map { "$folder/test-scratch/$_" } grep { /\.lock(-new)?$/ } readdir($scratch);
                closedir($scratch);
            }
            for my $lock ("$folder/run.lock", @locks) {
                open(my $fh, "<", $lock) or next;
                if (flock($fh, LOCK_EX | LOCK_NB)) { push @held, $fh } else { $busy = 1; last }
            }
            next if $busy;
            my @mounts;
            if (open(my $listing, "-|", $ENV{MOUNT_TOOL})) { @mounts = <$listing>; close($listing); }
            my @points = reverse sort map { m{ on (\Q$folder\E/.*) \([^()]*\)$} ? $1 : () } @mounts;
            system($ENV{HDIUTIL_TOOL}, "detach", "-force", "-quiet", $_) for @points;
            system("rm", "-rf", $folder) == 0 or print STDERR "test.sh: cannot delete the abandoned run folder $folder\n";
        }' "$1"
}

mkdir -p "$TEST_TMP_ROOT" || fail "cannot create $TEST_TMP_ROOT"
exec 8>>"$TEST_TMP_ROOT/.runs.lock" || fail "cannot open $TEST_TMP_ROOT/.runs.lock"
lock_descriptor 8 wait || fail "cannot lock $TEST_TMP_ROOT/.runs.lock"
sweep_run_folders "$TEST_TMP_ROOT"
RUN_TMP="$(mktemp -d "$TEST_TMP_ROOT/run-XXXXXXXX")" || fail "cannot create the run's temporary folder in $TEST_TMP_ROOT"
trap 'detach_volumes_under "$RUN_TMP"; rm -rf "$RUN_TMP"' EXIT
exec 9>"$RUN_TMP/run.lock" || fail "cannot open $RUN_TMP/run.lock"
lock_descriptor 9 now || fail "cannot lock $RUN_TMP/run.lock"
exec 8>&-
mkdir -p "$RUN_TMP/tmp" "$RUN_TMP/test-scratch" || fail "cannot create the run's temporary folder $RUN_TMP"
export TMPDIR="$RUN_TMP/tmp" FABRIC_TEST_SCRATCH_ROOT="$RUN_TMP/test-scratch"

export FABRIC_REPO_ROOT="$REPO_ROOT" FABRIC_TUWUNEL="${FABRIC_TUWUNEL:-$TOOLS/bin/tuwunel}"
export FABRIC_PYTHON="${FABRIC_PYTHON:-$TOOLS/venv/bin/python}"
export FABRIC_RUN_DIR="$RUN_ROOT/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$FABRIC_RUN_DIR"
echo "test.sh: $FABRIC_RUN_DIR" >&2
source "$SCRIPT_DIR/lib/swift-flags.sh"
source "$SCRIPT_DIR/lib/gui-bundle.sh"
source "$SCRIPT_DIR/lib/platform-driver.sh"
cleanup() {
    local status=$?
    set +e
    driver_stop || status=1
    if [[ "$SUITE" == platform ]]; then scratch_sweep_run || status=1; fi
    gui_bundle_jobs_sweep "$RUN_TMP"
    detach_volumes_under "$RUN_TMP"
    rm -rf "$RUN_TMP"
    exit "$status"
}
trap cleanup EXIT

case "$SUITE" in
    integration) TARGETS=(FabricIntegrationTests FabricCapabilityTests) ;;
    interop) TARGETS=(FabricInteropTests) ;;
    system) TARGETS=(FabricSystemTests) ;;
    calls) TARGETS=(FabricCallMediaTests) ;;
    ui) TARGETS=(FabricUITests FabricAppRoleTests) ;;
    locale) TARGETS=(FabricAPITests) ;;
    design) TARGETS=(FabricDesignTests) ;;
    platform) TARGETS=(FabricPlatformChecks) ;;
esac
if (( ! BUILD_ONLY )); then
    case "$SUITE ${TARGETS[*]}" in
        all*|unit*|report*|*FabricProtocolTests*|*FabricAppRoleTests*|*FabricIntegrationTests*|*FabricCapabilityTests*|*FabricInteropTests*|*FabricSystemTests*)
            if [[ ! -e "$TOOLS/matrix-spec" ]]; then
                git clone -q --depth 1 --branch v1.19 https://github.com/matrix-org/matrix-spec.git "$RUN_TMP/spec"
                [[ "$(git -C "$RUN_TMP/spec" rev-parse HEAD)" == b9c3d5ed3b0b46b2b025b4a427119036bc9ed71a ]] || fail "unexpected Matrix spec revision"
                mkdir -p "$TOOLS"
                mv -n "$RUN_TMP/spec" "$TOOLS/matrix-spec"
            fi
            [[ -d "$TOOLS/matrix-spec/data/api/client-server" ]] || fail "missing .tools/matrix-spec/data/api/client-server" ;;
    esac
    case "$SUITE ${TARGETS[*]}" in
        all*|report*|unit*|*FabricToolingTests*|*FabricIntegrationTests*|*FabricCapabilityTests*|*FabricInteropTests*|*FabricSystemTests*)
            "$FABRIC_TUWUNEL" --version >/dev/null || fail "missing tuwunel at $FABRIC_TUWUNEL"
            "$FABRIC_PYTHON" -I -c 'import nio, vodozemac, aiortc, av, aiohttp, jsonschema, yaml, importlib.metadata as m; raise SystemExit(m.version("mcp") != "2.3.0")' \
                || fail "test peers are missing or out of date; run scripts/install-peers.sh"
            "$FABRIC_PYTHON" -I "$SCRIPT_DIR/mcp-spec.py" "$TOOLS/mcp-spec" ;;
    esac
fi
"$SCRIPT_DIR/fetch-webrtc.sh"
fabric_debug_swift_flags "$TOOLS/swiftpm-cache" "$SCRATCH_PATH"
FLAGS=("${FABRIC_DEBUG_SWIFT_FLAGS[@]}" --configuration "$CONFIG")
if [[ "$CONFIG" == release ]]; then FLAGS+=(-Xswiftc -enable-testing); fi
if (( COVERAGE )); then FLAGS+=(--enable-code-coverage); fi
if [[ "$SUITE" == platform ]]; then driver_start; fi
if (( ${#TARGETS[@]} )); then
    for target in "${TARGETS[@]}"; do
        swift build --target "$target" "${FLAGS[@]}"
        fabric_runtime_products "$target"
        for product in "${FABRIC_RUNTIME_PRODUCTS[@]}"; do swift build --product "$product" "${FLAGS[@]}"; done
    done
else
    swift build --build-tests "${FLAGS[@]}"
fi
(( ! BUILD_ONLY )) || exit 0
BIN_PATH="$(swift build "${FLAGS[@]}" --show-bin-path)"
export FABRIC_HOST_BIN="$BIN_PATH/FabricHost"
if [[ "$SUITE" == all ]]; then
    "$SCRIPT_DIR/lint.sh" --symbol-graphs "$(fabric_symbol_graph_folder "$REPO_ROOT")"
fi
case "$SUITE ${TARGETS[*]}" in
    all*|gui*|*FabricSystemTests*)
        FABRIC_GUI_BUNDLE="$(gui_bundle_assemble "$SCRATCH_PATH" "$RUN_TMP/gui-bundle" "$CONFIG")"
        export FABRIC_GUI_BUNDLE ;;
esac

if (( KEEP )); then
    export FABRIC_DESIGN_RENDERS="${FABRIC_DESIGN_RENDERS:-$REPO_ROOT/.build/design-renders/$(/usr/bin/python3 "$SCRIPT_DIR/design-render-index.py" --run-name "$REPO_ROOT")}"
    mkdir -p "$FABRIC_DESIGN_RENDERS"
fi
if [[ "$SUITE" == report ]]; then
    export FABRIC_REPORT=1 FABRIC_REPORT_DIR="$FABRIC_RUN_DIR/report-figures"
    mkdir -p "$FABRIC_REPORT_DIR"
fi
status=0
/usr/bin/python3 -I "$SCRIPT_DIR/test-bundles.py" "$SUITE" "$BIN_PATH" "$COVERAGE" "${TARGETS[@]}" --shards "${SHARDS[@]}" -- "$@" || status=$?
if [[ "$SUITE" == platform ]]; then
    restore=complete
    driver_stop || { status=1; restore=incomplete; }
    scratch_sweep_run || status=1
    platform_summary "$status" "$restore" || status=1
fi
if (( KEEP )); then /usr/bin/python3 "$SCRIPT_DIR/design-render-index.py" "$FABRIC_DESIGN_RENDERS" || status=1; fi
if [[ "$SUITE" == report ]]; then "$SCRIPT_DIR/bench.sh" --report --include "$FABRIC_REPORT_DIR" "$@" || status=1; fi
exit "$status"
