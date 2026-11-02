#!/usr/bin/env bash
# The one entry point for Fabric's test suites (ES 1.13.6, BB 1.5).
#
# Usage: scripts/test.sh <suite> [--coverage] [--opt-in] [--scratch-path DIR] [-- extra swift test arguments]
#        scripts/test.sh cost [unit|integration|interop|calls|system|ui|locale] [options as above]
#        scripts/test.sh admit|gate [--base REF] [--scratch-path DIR]
#
#   --scratch-path DIR  SwiftPM build folder for every `swift build` and `swift test` call of the run (and for
#                       lint.sh), so parallel verifiers and worktrees do not collide on `.build`; the
#                       FABRIC_SCRATCH_PATH environment value does the same, the option wins
#
# A `--filter PATTERN` after `--` narrows the suite: it runs the tests of the suite that PATTERN also matches, never
# tests of another suite (`scripts/test.sh integration -- --filter TuwunelInstanceTests` runs that one integration
# suite, `-- --filter 'TuwunelInstanceTests/registeredUser'` one test of it). PATTERN is a Swift regex matched, like
# Swift Testing's own --filter, against a test's ID (`Module.Suite/test()/File.swift:line:column`), which holds the
# IDs of its suites; several --filter options select the tests any of them matches. `swift test` itself ORs its
# --filter options, so the runner ANDs each of the suite's own patterns with each of these into one lookahead pattern
# (`^(?=.*(?:SUITE))(?=.*(?:PATTERN))`) instead of passing PATTERN on beside them. A --skip after `--` passes on as it
# is and narrows as well. `bench` narrows its Budget run this way and hands the other extra arguments to bench.sh.
#
# Suites that run under `swift test` (a test target or name filter each, see `run_suite`):
#   unit         every library's tests but the app role's (`ui` runs those) plus the tooling tests
#   integration  one runtime against tuwunel (FabricIntegrationTests)
#   interop      Fabric against nio, vodozemac, aiortc (FabricInteropTests, calls suites excluded)
#   calls        the media call tests against aiortc: the suites whose type name ends in CallsTests (CALLS_SUITES,
#                `AiortcMediaCallsTests` of FabricCallMediaTests)
#   system       FabricHost processes (FabricSystemTests)
#   ui           the interface tests: FabricUITests and FabricAppRoleTests (the app role's composition, scenes and
#                settings panes), which `unit` leaves to it
#   locale       the wire-bytes tests under tr_TR, ar_EG and fa_IR (names containing WireBytes)
#   design       the design harness and renders of wave 14 (FabricDesignTests) against tuwunel and the nio venv,
#                offscreen: no window is shown, nothing reads the screen, nothing asks for a permission and no
#                logged-in GUI session is needed beyond the one every AppKit test uses; not part of `all`, since
#                its renders take minutes (DESIGN.md 4.4, 5.1; CR-W14-14)
#   all          every suite above except design, after `scripts/lint.sh` (every rule but L6 before the build, L6
#                on the symbol graphs of the build right after it); bench is not part of it
#   affected [--base REF]
#                the tests the change affects (docs/TESTING.md section 6, run-17 package E-AFFECTED): scripts/affected.py
#                maps every path that differs from the merge base of HEAD and REF (default develop; uncommitted and
#                untracked files included) through Package.swift's target graph, scripts/test-runtime-edges.txt and
#                scripts/area-map.json, and each suite above that holds a selected test target runs once, narrowed by
#                the one --filter pattern it printed for that suite (the big targets to the areas the change concerns,
#                calls and locale for the selected targets that hold such suites); suites with nothing selected are
#                skipped. A docs-only diff runs lint only; lint also runs when lint's own inputs changed (scripts/lint/,
#                scripts/allow/, scripts/debt/, scripts/*.txt); a path no rule maps runs `all`. Wide paths (Package.swift,
#                Package.resolved, scripts/test.sh, scripts/lint.sh, scripts/lib/swift-flags.sh, Sources/FabricTest*,
#                Sources/FabricCore) run only their own tests and are listed as wide: the caller applies the tier rule. Targets that only opt-in runs
#                use are listed as not run. Takes no --filter: it selects its own tests
#   admit [--base REF]
#                admission of the change's new and changed tests (docs/TESTING.md section 5, run-17 package
#                E-ADMIT-GATE): scripts/affected.py --admit selects the enclosing suites of the tests whose own files
#                differ from the merge base of HEAD and REF (default develop; uncommitted and untracked files included)
#                and, for a changed test-support module, its self-tests as scripts/support-self-tests.txt declares them
#                (never its importers). Three passes per suite, each narrowed like `affected`: a repetition pass of
#                ADMIT_REPETITIONS iterations (`--repeat-until fail`) of every selected suite and self-test at the
#                default width; a contention pass of ADMIT_CONTENTION_REPETITIONS iterations of the enclosing suites
#                at 4x the CPU count (SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH), judged on outcomes only; and a
#                serial pass (COST_SERIAL) of ADMIT_SERIAL_REPETITIONS iterations whose own durations judge each new
#                test's median against its class target and every test against its class ceiling
#                (scripts/test-classes.txt). A later pass of a suite runs only when its earlier passes passed. Any
#                failed or unfinished iteration, an outcome that differs between passes, a test of a changed file that
#                a pass did not run fully, or a refused suite (Budget, LongTests) refuses admission, and exit 1 says
#                so; every iteration goes to the history like any run's. The report is scripts/test-report.py --mode
#                admit: build/admission-report.md, build/admission-work-items.json, <run>/admission-report.json.
#                Takes no --filter: it selects its own tests. Nothing to admit exits 0 without building
#   gate [--base REF]
#                the merge gate, one exit status: `scripts/lint.sh --gate --base REF` (full lint, and no debt list
#                grown against REF; L6 runs after the build, as in `all`), then `admit`, then every suite of `all`
#                (without a second lint); a failed step ends the run before the next
#   cost        each test's own duration (docs/TESTING.md rule 6): the named suite, or every suite of `all` but
#                lint, each run serially (`--no-parallel`, so SwiftPM runs one bundle after another and one test at a
#                time). Every test's (every parameterized case's) own duration is checked against its class in
#                scripts/test-classes.txt: over the target it is a slow work item, over the ceiling it also fails the
#                run. Never part of `all`, and it never calls a test flaky
#
# Outcomes come from Swift Testing's event stream, never from the console (run-17 package E-REPORT): every `swift
# test` call writes <run>/events-<label>.jsonl and an xUnit report, and scripts/test-report.py pairs each test's and
# each case's started and ended events. The run fails on a failed test; on an issue recorded outside any test; on a
# missing stream, a stream without a run or with fewer ended than started events (a crash or a kill); on a discovered
# test that scripts/test-verdicts.txt lists as deleted; on a call that exited non-zero or whose xUnit report names more
# failures than its stream; and, for `cost` only, on a test (each case of a parameterized one) over its class ceiling
# or that no class row covers. Durations of the ordinary, parallel runs include the time a test waited for the others:
# the report shows them as queue-inclusive and never fails on them, and shows each suite's total beside
# scripts/test-budgets.txt. Reports: build/test-report.md, build/test-work-items.json (slow and unfinished tests) and
# <run>/test-report.json (which also lists the still-present deleted tests).
#
# History (run-17 package E-HISTORY, docs/TESTING.md section 4): before it builds, the runner names the code under test
# by its tree hash (`tree_hash`: HEAD^{tree} for a clean work tree, otherwise the tree a temporary index writes after
# `git add -A`, so the real index and every tracked file stay as they were), and scripts/test-report.py records every
# test's passed and failed outcomes under it in .tools/test-history/history.sqlite, which every worktree shares through
# its .tools link; unfinished tests and a cost run's slow ones are recorded apart, as hang and slow items. A test that
# this run recorded and whose history on the tree holds both a pass and a failure prints FLAKY and fails the run, and
# a verdict row is written: attributed to `develop` when a first-parent commit of develop has the tree or the history
# of the merge base's tree shows the same flip, to `branch` otherwise. A run never writes a tracked file; the flake
# intake copies develop verdicts into scripts/test-verdicts.txt in the change that deletes the test.
#   report flaky|slow|hang [--json]  reads the history, never writes it: the verdicts with their attribution (and,
#                  for develop's, the verdict line), the slow items of cost runs, the hang items
#   tree           prints the tree hash a run of this work tree records its outcomes under
# Opt-in suites (refused without --opt-in):
#   keychain     writes the login keychain from the signed bundle (EI 4.2); needs the owner at the machine
#   platform     the wave-0 probes and PN's platform tests on the scratch identifier, unattended: interface steps
#                go through build/Fabric Test Driver.app (scripts/bundle-test-driver.sh, PN 4.2), which needs a
#                one-time Accessibility grant; without it the run stops before any test with the exact step.
#                Settings it changes are restored; a setting that cannot be restored fails the run, naming it.
#                Those settings belong to the whole Mac, so the settings journal, PN-M8's once-per-machine record
#                and a run lock live in ~/Library/Application Support/Fabric Test Driver/, and a second platform
#                run (any worktree or clone) is refused while the lock's run is alive.
#                Scratch bundles are unregistered from LaunchServices (lsregister -u) and deleted after each check
#                and at the end of the run, and copies earlier runs left are unregistered before anything is
#                assembled, so LaunchServices never launches a stale copy.
#                Every recorded fact and each check's pass, fail or skip end up in
#                <run>/platform-facts/summary.json and build/platform-facts-summary.json
#                The glass checks (Tests/Platform/Glass, DESIGN.md 2.9.11) show W14.16's probe shell on the real
#                screen and capture it through the driver, which also needs the one-time Screen Recording grant; the
#                check reads the driver's status first and stops with the exact step when a grant is missing or the
#                screen is locked. A run that includes them (`-- --filter GlassShell`) is a screen check: submit it to
#                the machine queue as class quiet, so nothing else draws on the screen while it captures.
#   gui          the bundled app and app benchmarks; needs the owner at the machine
# Dispatch-only subcommands (outside `swift test` and outside `all`, the scripts belong to later packages;
# profile, gui-automation and gui-notify refuse a --filter after `--`, which only narrows a `swift test` run):
#   lint           `scripts/lint.sh` alone, with the run's temporary folder and build folder; the runner builds
#                  nothing (lint.sh's L6 runs the incremental debug build it reads the symbol graphs of); extra
#                  arguments after `--` go to lint.sh (`-- --rules L15`). `all`, `lint`, `gate` and `affected` (when
#                  its selection asks for lint) are the only runs that lint: a suite run (a one-test --filter run above
#                  all) checks tests, not the sources' rules
#   bench          the wall-clock Budget suites (names containing Budget, which unit and the target suites
#                  integration, interop, system and ui skip) in a release build with testing enabled, since their
#                  budgets are release budgets, in the build folder's budget-release subfolder so bench.sh's own
#                  release build stays untouched; then scripts/bench.sh. Never part of `all`: a wall-clock figure
#                  must not fail the run (docs/TESTING.md rule 4); the daily health run calls it on its own. Its
#                  `swift test` call is the one that does not run under the hang guard below: it measures wall-clock
#                  time, writes no event stream for the report and is judged by bench.sh alone
#   profile        scripts/profile.sh
#   gui-automation scripts/gui-automation.sh
#   gui-notify     scripts/gui-automation.sh gui-notify
#
# Hang guard (run-17 package E-WATCHDOG, docs/TESTING.md section 2, Waiting): no test has a time limit; every `swift
# test` call of a suite (`swift_test`; all but bench's Budget call above) runs under a no-progress watchdog instead
# (`WATCHDOG`). It fires when no test (no parameterized case) ends for FABRIC_WATCHDOG_SECONDS (300; 900 for the
# design suite, whose renders take minutes), counted from the events the test processes write into their own streams,
# so a long run that keeps finishing tests never trips it and its total time is never limited. When it fires it saves
# those streams into the call's stream (SwiftPM writes the call's stream only when every test process ended), sends
# SIGTERM to swift test and every process under it, SIGKILL to what is left after FABRIC_WATCHDOG_GRACE_SECONDS (10),
# and writes <run>/hang-<label>.json. The harness journals what each test awaits (FabricTestHarness `PendingWaits`) to
# <run>/waits-<label>.jsonl, named in FABRIC_PENDING_WAITS, so the report lists every unfinished test with its pending
# waits as hang work items. The run fails; a hang is never an outcome, so it gets no FLAKY verdict, and nothing
# retries. SIGUSR1 to the watchdog (the parent of `swift test`) fires it at once: someone looking at a stuck run ends
# it with its report, and the runner's own tests fire it the moment their stand-in has written its stream, so they
# wait on no clock.
#
# Environment overrides: FABRIC_TUWUNEL, FABRIC_PYTHON, FABRIC_MAX_SERVERS, FABRIC_KEEP_RUN_DIRS=1, FABRIC_SCRATCH_PATH,
# FABRIC_WATCHDOG_SECONDS and FABRIC_WATCHDOG_GRACE_SECONDS (whole seconds, the interval at least 1),
# FABRIC_LSREGISTER (LaunchServices' lsregister, replaced only by the runner's own tests), FABRIC_WATCHDOG_TICKS (the
# watchdog's tick FIFO, set only by the runner's own tests; see `WATCHDOG`).
# Refused: FABRIC_PROXY_PROFILE. A whole suite never runs under one fault-proxy profile; a test whose behaviour depends
# on a server quirk names its profiles as cases of its own (docs/TESTING.md, PLAN section 0), so a run with the
# variable set is refused before anything starts rather than run under a profile its tests no longer expect.
# Exported to every tool the run starts: TMPDIR and FABRIC_TEST_SCRATCH_ROOT, both inside a folder
# .build/test-tmp/run-XXXXXXXX of this run, which is deleted when the run ends (lint, swift build, swift test and
# bench never write the per-user temporary folder). Every tool inherits descriptor 9, the run folder's lock, so a
# later run keeps the folder while any of them lives, even after this runner was killed.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TOOLS="$REPO_ROOT/.tools"
SWIFTPM_CACHE="$TOOLS/swiftpm-cache"

fail() { echo "test.sh: $*" >&2; exit 1; }

[[ -z "${FABRIC_PROXY_PROFILE+set}" ]] \
    || fail "FABRIC_PROXY_PROFILE is set; whole-suite profile runs no longer exist (profiles are cases of the tests that need them), so unset it"

# Every run but admission's contention pass runs at Swift Testing's default width: a width the caller's environment
# names (an outer admission's contention pass, inherited by a test that starts this runner) never changes it.
unset SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH

SUITE="${1:-}"
[[ -n "$SUITE" ]] || fail "no suite given; see the header of scripts/test.sh"
shift

# The outcome history every worktree shares (see the header).
HISTORY_DB="$TOOLS/test-history/history.sqlite"

# `report` only reads the history: no build, no run folder, no lock.
if [[ "$SUITE" == report ]]; then
    case "${1:-}" in
        flaky | slow | hang) ;;
        *) fail "report needs one of flaky, slow or hang" ;;
    esac
    QUERY=("$1"); shift
    case "$*" in
        "") ;;
        --json) QUERY+=(--json) ;;
        *) fail "report $QUERY takes only --json" ;;
    esac
    exec "${FABRIC_PYTHON:-$TOOLS/venv/bin/python}" -I "$SCRIPT_DIR/test-report.py" query "${QUERY[@]}" --history "$HISTORY_DB"
fi
COVERAGE=0
OPT_IN=0
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
EXTRA=()
# The suites a `cost` run measures, in order: the one named after `cost`, or every suite of `all` but lint.
COST_SUITES=()
# The ref whose merge base with HEAD an `affected` run maps the change from.
AFFECTED_BASE=develop
while [[ $# -gt 0 ]]; do
    case "$1" in
        unit | integration | interop | calls | system | ui | locale)
            [[ "$SUITE" == cost && ${#COST_SUITES[@]} -eq 0 ]] || fail "unknown argument $1"
            COST_SUITES=("$1"); shift ;;
        --base)
            [[ "$SUITE" == affected || "$SUITE" == admit || "$SUITE" == gate ]] \
                || fail "--base is an option of the affected, admit and gate suites"
            [[ $# -ge 2 ]] || fail "--base needs a ref"
            AFFECTED_BASE="$2"; shift 2 ;;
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
# The caller's --filter patterns, taken out of EXTRA: `narrow` ANDs them with each suite's own (see the header).
USER_FILTERS=()
PASSED_ON=()
set -- ${EXTRA[@]+"${EXTRA[@]}"}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --filter)
            [[ $# -ge 2 ]] || fail "--filter needs a pattern"
            USER_FILTERS+=("$2"); shift 2 ;;
        --filter=*) USER_FILTERS+=("${1#--filter=}"); shift ;;
        *) PASSED_ON+=("$1"); shift ;;
    esac
done
EXTRA=(${PASSED_ON[@]+"${PASSED_ON[@]}"})

if [[ -n "$SCRATCH_PATH" ]]; then
    case "$SCRATCH_PATH" in /*) ;; *) SCRATCH_PATH="$PWD/$SCRATCH_PATH" ;; esac
    export FABRIC_SCRATCH_PATH="$SCRATCH_PATH"
fi

case "$SUITE" in
    unit | integration | interop | calls | system | ui | locale | design | all | affected | admit | gate | cost | keychain | platform | gui) ;;
    lint | bench | profile | gui-automation | gui-notify | tree) ;;
    *) fail "unknown suite $SUITE" ;;
esac

# Dispatch-only subcommands never reach swift test. A --filter narrows a swift test suite; these scripts select
# their own runs, so a filter given to one of them is refused rather than dropped (the run it would have narrowed
# would run everything).
dispatch() {
    local script="$SCRIPT_DIR/$1"; shift
    [[ ${#USER_FILTERS[@]} -eq 0 ]] || fail "--filter narrows a swift test suite; the dispatch-only subcommand $SUITE takes none"
    [[ -x "$script" ]] || fail "${script#$REPO_ROOT/} is not present yet (it is owned by a later package)"
    exec "$script" "$@" ${EXTRA[@]+"${EXTRA[@]}"}
}
case "$SUITE" in
    lint) [[ ${#USER_FILTERS[@]} -eq 0 ]] || fail "--filter narrows a swift test suite; the lint run takes none" ;;
    affected) [[ ${#USER_FILTERS[@]} -eq 0 ]] || fail "the affected suite selects its own tests and takes no --filter" ;;
    admit | gate)
        [[ ${#USER_FILTERS[@]} -eq 0 && ${#EXTRA[@]} -eq 0 ]] \
            || fail "$SUITE selects its own tests and passes; it takes no arguments after --" ;;
    tree) [[ ${#EXTRA[@]} -eq 0 && ${#USER_FILTERS[@]} -eq 0 ]] || fail "tree takes no arguments" ;;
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

# 0. Temporary files of the run stay in the repository. SwiftPM creates TemporaryDirectory.* folders in $TMPDIR on
# every call (even a `swift test` that matches nothing), and the per-user temporary folder is never emptied, so
# TMPDIR points into a folder of this run under .build/test-tmp, and the scratch facility of the tests
# (FabricTestScratch, lint L16) roots its process folders there too. The folder goes when the run ends, and the
# folder of a run that was killed goes when a later run starts.
#
# Whether a run folder is still in use is decided by locks, never by the runner's pid: a runner killed with
# SIGKILL leaves its `swift build`, `swift test` or bench children running with TMPDIR in its folder, and a pid
# can be reused. The runner opens run.lock in its folder on descriptor 9 and flocks it; every process it starts
# inherits that descriptor, and with it the lock, so the lock is held for as long as any of them lives. A folder
# is deleted only when its run.lock and every process lock of its test-scratch folder (each held by a live test
# process, CR-W0-11) can be taken. Sweeping and creating happen under .build/test-tmp/.runs.lock (descriptor 8,
# released once this run's folder is locked), so a sweep never sees a folder whose run.lock is not locked yet.
TEST_TMP_ROOT="$REPO_ROOT/.build/test-tmp"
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
    /sbin/mount | DIR="$1" perl -ne 'print "$1\n" if m{ on (\Q$ENV{DIR}\E/.*) \([^()]*\)$}' | sort -r | while IFS= read -r point; do
        /usr/bin/hdiutil detach -force -quiet "$point" >/dev/null 2>&1 || true
    done
}

# sweep_run_folders ROOT: deletes every run-* folder of ROOT that no live process uses (see above), after detaching
# the volumes a killed test left mounted in it (detach_volumes_under); a folder without run.lock is half made or
# from an older runner, and no run can be making one during the sweep.
sweep_run_folders() {
    perl -MFcntl=:flock -e '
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
            my @points = reverse sort map { m{ on (\Q$folder\E/.*) \([^()]*\)$} ? $1 : () } `/sbin/mount`;
            system("/usr/bin/hdiutil", "detach", "-force", "-quiet", $_) for @points;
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

# repo_git ARGS...: git on this work tree alone, whatever GIT_DIR, GIT_WORK_TREE or GIT_INDEX_FILE the caller set
# (a hook's), and without the optional index refresh `git status` would write.
repo_git() {
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git --no-optional-locks -C "$REPO_ROOT" "$@"
}

# tree_hash: prints the tree hash of the code under test. A clean work tree's is HEAD^{tree}. A dirty one's is the
# tree a temporary index (a copy of the real one, so unchanged files are not hashed again) writes after `git add -A`:
# the content of every tracked and every untracked, unignored file, so equal content in two worktrees hashes equal and
# a merge that reproduces a tree shares its history. Only unreferenced objects are written; the real index, HEAD and
# every tracked file stay as they were. The copy keeps the real index's modification time: git compares a file's
# times in whole seconds and re-reads the content of every entry not older than the index file, so a same-size
# rewrite in the second the index was refreshed (a mutation right after a restore) is still hashed, where a copy
# stamped later would take its unchanged stat data for unchanged content. Fails, saying why, when REPO_ROOT is not
# the top of a git work tree with a commit checked out, or when git fails.
tree_hash() {
    local top index real changes
    top="$(repo_git rev-parse --show-toplevel 2>/dev/null)" || { echo "test.sh: $REPO_ROOT is not in a git work tree" >&2; return 1; }
    [[ "$(cd "$top" && pwd -P)" == "$REPO_ROOT" ]] \
        || { echo "test.sh: $REPO_ROOT is not the top of its git work tree ($top is)" >&2; return 1; }
    repo_git rev-parse -q --verify 'HEAD^{commit}' >/dev/null || { echo "test.sh: $REPO_ROOT has no commit checked out" >&2; return 1; }
    changes="$(repo_git status --porcelain=v1 --untracked-files=normal)" \
        || { echo "test.sh: git status failed in $REPO_ROOT" >&2; return 1; }
    if [[ -z "$changes" ]]; then
        repo_git rev-parse 'HEAD^{tree}'
        return
    fi
    index="$RUN_TMP/tree-index"
    real="$(repo_git rev-parse --path-format=absolute --git-path index)" || return 1
    if [[ -f "$real" ]]; then
        cp -p "$real" "$index" || return 1
    else
        env -u GIT_DIR -u GIT_WORK_TREE GIT_INDEX_FILE="$index" git -C "$REPO_ROOT" read-tree HEAD || return 1
    fi
    env -u GIT_DIR -u GIT_WORK_TREE GIT_INDEX_FILE="$index" git -C "$REPO_ROOT" add -A -- . || return 1
    env -u GIT_DIR -u GIT_WORK_TREE GIT_INDEX_FILE="$index" git -C "$REPO_ROOT" write-tree
    local status=$?
    rm -f "$index"
    return $status
}

if [[ "$SUITE" == tree ]]; then
    tree_hash || fail "cannot name the code under test by its tree hash"
    exit 0
fi

# 1. Preflight: a missing tool fails the run with its name, never a silent skip. Lint runs only for `all`, `lint`,
# `gate` and `affected` when its selection asks for it: it checks every source file, so a suite run (a one-test
# --filter run above all) never waits for it.
FABRIC_TUWUNEL="${FABRIC_TUWUNEL:-$TOOLS/bin/tuwunel}"
FABRIC_PYTHON="${FABRIC_PYTHON:-$TOOLS/venv/bin/python}"

for tool in swift git jq curl shasum unzip awk sed find; do
    command -v "$tool" >/dev/null 2>&1 || fail "required tool $tool is missing from PATH"
done
"$FABRIC_TUWUNEL" --version >/dev/null 2>&1 || fail "tuwunel is missing or does not run: $FABRIC_TUWUNEL"
[[ -x "$FABRIC_PYTHON" ]] || fail "python is missing: $FABRIC_PYTHON"
for module in nio vodozemac aiortc av aiohttp jsonschema yaml; do
    "$FABRIC_PYTHON" -c "import $module" >/dev/null 2>&1 || fail "python module $module is missing in $FABRIC_PYTHON"
done
# Agent access is tested with the official MCP Python SDK at its pinned version and against the pinned schemas of
# the three revisions Fabric serves (AA 17, CR-W12-56); scripts/mcp-spec.py fetches a missing schema and checks
# every file's SHA-256.
MCP_SDK_VERSION="$("$FABRIC_PYTHON" -c 'import importlib.metadata as m; print(m.version("mcp"))' 2>/dev/null)"
[[ "$MCP_SDK_VERSION" == 2.3.0 ]] \
    || fail "the MCP Python SDK in $FABRIC_PYTHON is ${MCP_SDK_VERSION:-missing}, not the pinned mcp 2.3.0"
"$FABRIC_PYTHON" -I "$SCRIPT_DIR/mcp-spec.py" "$TOOLS/mcp-spec" || fail "the pinned MCP schemas are not available in $TOOLS/mcp-spec"
"$SCRIPT_DIR/fetch-webrtc.sh" || fail "WebRTC is not available"

# The affected run's selection (see the header): scripts/affected.py's shell lines, one fact each. AFFECTED_SUITES
# holds "suite<TAB>pattern" lines in the order `all` runs the suites; AFFECTED_EVERYTHING turns the run into `all`.
AFFECTED_SUITES=()
AFFECTED_EVERYTHING=0
AFFECTED_LINT=0
if [[ "$SUITE" == affected ]]; then
    SELECTION="$("$FABRIC_PYTHON" -I "$SCRIPT_DIR/affected.py" --repo "$REPO_ROOT" --base "$AFFECTED_BASE" --format shell)" \
        || fail "scripts/affected.py could not map the change against $AFFECTED_BASE"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        echo "test.sh: affected: $line" >&2
        case "$line" in
            "everything yes") AFFECTED_EVERYTHING=1 ;;
            "lint yes") AFFECTED_LINT=1 ;;
            "suite "*)
                rest="${line#suite }"
                AFFECTED_SUITES+=("${rest%% *}"$'\t'"${rest#* }") ;;
        esac
    done <<< "$SELECTION"
fi

# A run that lints and then builds lints in two halves: every rule but L6 before the build (seconds, so a finding
# stops the run before minutes of compiling), and L6 right after the build, on the symbol graphs that build wrote
# (section 3). LINT_AFTER_BUILD says the second half is due.
LINT_AFTER_BUILD=0

# The gate lints first (see the header): the whole tree, and no debt list grown against the base.
LINT_SECONDS=""
if [[ "$SUITE" == gate ]]; then
    lint_started=$SECONDS
    "$SCRIPT_DIR/lint.sh" --gate --base "$AFFECTED_BASE" --skip-rules L6 || fail "lint --gate failed"
    LINT_SECONDS=$((SECONDS - lint_started))
    LINT_AFTER_BUILD=1
fi

# The admission's selection (see the header): scripts/affected.py --admit's shell lines. ADMIT_RUNS holds the
# "suite<TAB>pattern" lines of the repetition pass, ADMIT_JUDGED those of the contention and serial passes, in the order
# `all` runs the suites; the JSON plan, which scripts/test-report.py judges the passes with, is ADMIT_PLAN.
ADMIT_RUNS=()
ADMIT_JUDGED=()
ADMIT_REFUSED=0
ADMIT_PLAN="$RUN_TMP/admission.json"
if [[ "$SUITE" == admit || "$SUITE" == gate ]]; then
    SELECTION="$("$FABRIC_PYTHON" -I "$SCRIPT_DIR/affected.py" --repo "$REPO_ROOT" --base "$AFFECTED_BASE" --admit \
        --format shell --json-output "$ADMIT_PLAN")" || fail "scripts/affected.py could not plan the admission against $AFFECTED_BASE"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        echo "test.sh: admit: $line" >&2
        case "$line" in
            "admit-run "*) rest="${line#admit-run }"; ADMIT_RUNS+=("${rest%% *}"$'\t'"${rest#* }") ;;
            "admit-judged "*) rest="${line#admit-judged }"; ADMIT_JUDGED+=("${rest%% *}"$'\t'"${rest#* }") ;;
            "admit-refused "*) ADMIT_REFUSED=1 ;;
        esac
    done <<< "$SELECTION"
    # A refused suite refuses the change before anything is built; the plan names it above.
    [[ $ADMIT_REFUSED -eq 0 ]] || fail "admit: REFUSED: the change holds tests that cannot be admitted (listed above)"
    if [[ "$SUITE" == admit && ${#ADMIT_RUNS[@]} -eq 0 ]]; then
        echo "test.sh: admit: nothing to admit: no test file or test-support module changed" >&2
        exit 0
    fi
fi

case "$SUITE" in
    all)
        lint_started=$SECONDS
        "$SCRIPT_DIR/lint.sh" --skip-rules L6 || fail "lint failed"
        LINT_SECONDS=$((SECONDS - lint_started))
        LINT_AFTER_BUILD=1 ;;
    affected)
        # Without a suite to build for, lint is the whole run: one lint.sh call, which builds for L6 itself.
        if [[ $AFFECTED_EVERYTHING -eq 0 && ${#AFFECTED_SUITES[@]} -eq 0 ]]; then
            if [[ $AFFECTED_LINT -eq 1 ]]; then
                "$SCRIPT_DIR/lint.sh" || fail "lint failed"
            fi
            echo "test.sh: affected: no suite holds a selected test target; nothing more to run" >&2
            exit 0
        fi
        if [[ $AFFECTED_LINT -eq 1 ]]; then
            lint_started=$SECONDS
            "$SCRIPT_DIR/lint.sh" --skip-rules L6 || fail "lint failed"
            LINT_SECONDS=$((SECONDS - lint_started))
            LINT_AFTER_BUILD=1
        fi ;;
    lint)
        "$SCRIPT_DIR/lint.sh" ${EXTRA[@]+"${EXTRA[@]}"} || fail "lint failed"
        exit 0 ;;
esac

# 2. Environment of the run.
RUN_ROOT="$TOOLS/run"
FABRIC_RUN_DIR="$RUN_ROOT/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$FABRIC_RUN_DIR"
CPUS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
FABRIC_MAX_SERVERS="${FABRIC_MAX_SERVERS:-$(( CPUS / 2 > 4 ? 4 : (CPUS / 2 < 1 ? 1 : CPUS / 2) ))}"
export FABRIC_REPO_ROOT="$REPO_ROOT" FABRIC_TUWUNEL FABRIC_PYTHON FABRIC_RUN_DIR FABRIC_MAX_SERVERS
if [[ -f "$ADMIT_PLAN" ]]; then
    cp "$ADMIT_PLAN" "$FABRIC_RUN_DIR/admission.json" || fail "cannot keep the admission plan in $FABRIC_RUN_DIR"
    ADMIT_PLAN="$FABRIC_RUN_DIR/admission.json"
fi

# The code under test, named before anything is built (see the header): its tree hash, the commit checked out, whether
# the work tree differed from it, the first-parent commit of develop that has the tree (the newest, if any), and the
# merge base with develop and its tree (none without a local develop branch or a common ancestor). `bench` records no
# outcomes.
IDENTITY=()
if [[ "$SUITE" != bench ]]; then
    TREE="$(tree_hash)" || fail "cannot name the code under test by its tree hash"
    HEAD_COMMIT="$(repo_git rev-parse HEAD)" || fail "cannot read HEAD"
    DIRTY=no
    [[ "$TREE" == "$(repo_git rev-parse 'HEAD^{tree}')" ]] || DIRTY=yes
    IDENTITY=(--tree "$TREE" --head "$HEAD_COMMIT" --dirty "$DIRTY" --worktree "$REPO_ROOT" --run-label "${FABRIC_RUN_DIR##*/}")
    if repo_git rev-parse -q --verify 'refs/heads/develop^{commit}' >/dev/null; then
        DEVELOP_COMMIT="$(repo_git log --first-parent --format='%H %T' refs/heads/develop \
            | awk -v tree="$TREE" '!found && $2 == tree { print $1; found = 1 }')" || fail "cannot read develop's history"
        [[ -n "$DEVELOP_COMMIT" ]] && IDENTITY+=(--develop-commit "$DEVELOP_COMMIT")
        if BASE_COMMIT="$(repo_git merge-base HEAD refs/heads/develop 2>/dev/null)"; then
            IDENTITY+=(--base-commit "$BASE_COMMIT" --base-tree "$(repo_git rev-parse "$BASE_COMMIT^{tree}")")
        fi
    fi
fi

# The platform suite's interface driver (PN 4.2), reached over the JSON-lines files of its channel folder. A check
# whose driver died starts a replacement on the same folder (Tests/Platform/Support/TestDriver.swift), which says
# hello there too, so the runner always asks the folder which drivers are alive instead of remembering one pid.
DRIVER_CHANNEL=""

# The platform suite's machine-wide state (Tests/Platform/Support/PlatformState.swift): the driver's settings
# journal, PN-M8's record and the run lock, a symbolic link whose target is the pid of the runner that holds it.
# Focus, Login Items and notification settings belong to the Mac, not to a checkout, so none of these may live
# under build/, which every worktree and clone has its own copy of.
PLATFORM_STATE="$HOME/Library/Application Support/Fabric Test Driver"
DRIVER_JOURNAL="$PLATFORM_STATE/settings-journal.jsonl"
PLATFORM_LOCK="$PLATFORM_STATE/platform-run.lock"
PLATFORM_RECORD="$PLATFORM_STATE/platform-facts-PN-M8.json"
PLATFORM_LOCKED=0

# platform_lock: takes the machine-wide run lock for this runner ($$) or refuses the run, naming the live run that
# holds it. A lock whose runner is dead (a crashed or killed run) is moved aside and taken over; the move is checked,
# so a lock another run took in the meantime is put back instead of removed.
platform_lock() {
    local attempt holder aside="$PLATFORM_LOCK.stale-$$"
    mkdir -p "$PLATFORM_STATE" || fail "cannot create $PLATFORM_STATE"
    for attempt in 1 2 3; do
        if ln -s "$$" "$PLATFORM_LOCK" 2>/dev/null; then
            PLATFORM_LOCKED=1
            export FABRIC_PLATFORM_LOCK_HOLDER="$$"
            return 0
        fi
        holder="$(readlink "$PLATFORM_LOCK" 2>/dev/null)" || continue
        if [[ "$holder" =~ ^[0-9]+$ ]] && kill -0 "$holder" 2>/dev/null; then
            fail "another platform run holds $PLATFORM_LOCK (pid $holder: $(ps -o command= -p "$holder" 2>/dev/null))." \
                "The settings it changes belong to the whole Mac, so only one platform run at a time; wait for it to end," \
                "or delete the lock if that process is no platform run"
        fi
        if mv "$PLATFORM_LOCK" "$aside" 2>/dev/null; then
            if [[ "$(readlink "$aside" 2>/dev/null)" == "$holder" ]]; then
                rm -f "$aside"
                echo "test.sh: NOTICE took over the platform run lock of pid $holder, which is no longer running" >&2
            else
                mv -n "$aside" "$PLATFORM_LOCK" 2>/dev/null || rm -f "$aside"
            fi
        fi
    done
    fail "cannot take the platform run lock $PLATFORM_LOCK"
}

# platform_unlock: releases the run lock if this runner holds it; fails, loudly, when the lock no longer names it.
platform_unlock() {
    [[ $PLATFORM_LOCKED -eq 1 ]] || return 0
    PLATFORM_LOCKED=0
    if [[ "$(readlink "$PLATFORM_LOCK" 2>/dev/null)" == "$$" ]]; then
        rm -f "$PLATFORM_LOCK"
        return 0
    fi
    echo "test.sh: FAILURE the platform run lock $PLATFORM_LOCK no longer names this run (pid $$)" >&2
    return 1
}

# The platform suite's scratch bundles (Tests/Platform/Support/ScratchBundle.swift) carry PN's scratch identifier or one
# of its suffixed variants (PN-M8's `.permission`) and are assembled in <run>/platform/. LaunchServices registers each
# copy it sees, and an open by identifier, a notification click or a login item may start any registered copy, so every
# check's teardown unregisters and deletes its bundle, the end of a platform run sweeps whatever of this run is left,
# and the start of one unregisters every copy earlier runs left, before anything is assembled.
LSREGISTER_DEFAULT="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework"
LSREGISTER="${FABRIC_LSREGISTER:-$LSREGISTER_DEFAULT/Versions/A/Support/lsregister}"
SCRATCH_IDENTIFIER="app.fabric.mac.platformtest"

# scratch_registered: prints, one per line, the path of every existing bundle LaunchServices has registered under the
# scratch identifier or one of its suffixed variants. A registered path that no longer exists has nothing to launch.
scratch_registered() {
    local registered
    "$LSREGISTER" -dump 2>/dev/null | awk -v id="$SCRATCH_IDENTIFIER" '
        /^-+$/ { path = "" }
        /^path:/ { path = $0; sub(/^path:[[:space:]]+/, "", path); sub(/ \(0x[0-9a-f]+\)$/, "", path) }
        /^identifier:/ { if (($2 == id || index($2, id ".") == 1) && path != "") print path; path = "" }' \
        | sort -u | while IFS= read -r registered; do
            [[ -e "$registered" ]] && printf '%s\n' "$registered"
        done
}

# scratch_remove APP: unregisters APP from LaunchServices and deletes it; fails, naming it, when it stays on disk.
# `lsregister -u` exits non-zero for a bundle that was never registered, so only the deletion is checked here and the
# start of the next run (`scratch_sweep_earlier`) checks LaunchServices itself.
scratch_remove() {
    "$LSREGISTER" -u "$1" >/dev/null 2>&1 || true
    rm -rf "$1" 2>/dev/null
    [[ ! -e "$1" ]] && return 0
    echo "test.sh: FAILURE cannot delete the scratch bundle $1" >&2
    return 1
}

# scratch_sweep_earlier: unregisters every scratch bundle LaunchServices still knows (left by an earlier run of any
# worktree or clone, or by a run that ended before its teardown) and deletes the copies left in the run folders of
# .tools/run; fails, naming each one, when a copy stays registered or cannot be deleted. Runs under the run lock, so no
# other platform run's bundle is touched.
scratch_sweep_earlier() {
    local app status=0
    while IFS= read -r app; do
        "$LSREGISTER" -u "$app" >/dev/null 2>&1 || true
    done < <(scratch_registered)
    for app in "$RUN_ROOT"/*/platform/*.app; do
        [[ -e "$app" ]] || continue
        scratch_remove "$app" || status=1
    done
    while IFS= read -r app; do
        echo "test.sh: FAILURE LaunchServices still lists the scratch bundle $app after lsregister -u" >&2
        status=1
    done < <(scratch_registered)
    return $status
}

# scratch_sweep_run: unregisters and deletes every scratch bundle of this run that a check's teardown left (none,
# normally); fails, naming it, when one cannot be deleted.
scratch_sweep_run() {
    local app status=0
    for app in "$FABRIC_RUN_DIR"/platform/*.app; do
        [[ -e "$app" ]] || continue
        echo "test.sh: NOTICE a check left the scratch bundle $app; unregistering and deleting it" >&2
        scratch_remove "$app" || status=1
    done
    return $status
}

# driver_pids: prints every live driver of this run's channel, one pid per line: the pid of the latest hello in the
# response file (the driver a check started last, if the first one died) and every process whose command line names
# the channel (a driver that has not said hello yet, or an earlier one still running).
driver_pids() {
    local hello
    hello="$(jq -r 'select(.id == "hello") | .result.status.report.pid' "$DRIVER_CHANNEL/responses.jsonl" 2>/dev/null \
        | tail -n 1)"
    {
        [[ "$hello" =~ ^[0-9]+$ ]] && kill -0 "$hello" 2>/dev/null && echo "$hello"
        pgrep -f -- "--channel $DRIVER_CHANNEL"
    } | sort -u
}

# driver_await ID SECONDS: prints the driver's response line with ID once it appears; fails after SECONDS, or at
# once when a driver has said hello on the channel and none of its drivers is alive any more. Liveness is looked at
# before the response file, so an answer the last driver wrote just before exiting (as `quit` does) is still read.
driver_await() {
    local id="$1" limit=$(( $2 * 10 )) waited=0 line gone
    while [[ $waited -lt $limit ]]; do
        gone=0
        if jq -e 'select(.id == "hello")' "$DRIVER_CHANNEL/responses.jsonl" >/dev/null 2>&1 \
            && [[ -z "$(driver_pids)" ]]; then
            gone=1
        fi
        line="$(jq -c --arg id "$id" 'select(.id == $id)' "$DRIVER_CHANNEL/responses.jsonl" 2>/dev/null | tail -n 1)"
        if [[ -n "$line" ]]; then
            printf '%s\n' "$line"
            return 0
        fi
        [[ $gone -eq 0 ]] || return 1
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

# driver_kill: ends every live driver of this run's channel (`driver_pids`) whether or not it answers, so neither a
# driver that hangs or never said hello nor a replacement a check started ever outlives the run.
driver_kill() {
    local pids
    pids="$(driver_pids)"
    [[ -n "$pids" ]] || return 0
    kill -TERM $pids 2>/dev/null || true
    sleep 1
    kill -KILL $(driver_pids) 2>/dev/null || true
}

# driver_quit: asks the driver to quit, gives every driver of the channel 5 s to exit, kills whichever is still
# running, and forgets the channel; so when it returns no driver of this run is working any more.
driver_quit() {
    local waited=0
    driver_request quit '{"quit":{}}' 5000 >/dev/null
    while [[ -n "$(driver_pids)" && $waited -lt 50 ]]; do
        sleep 0.1
        waited=$((waited + 1))
    done
    driver_kill
    DRIVER_CHANNEL=""
}

# driver_restore: sends restoreAll; succeeds only on a `restored` answer with nothing remaining (each setting dropped
# because its target is gone is named), otherwise (settings remaining, or any other answer, such as `failed`,
# `accessibilityNotGranted` or `timedOut`, or none) names every setting that stays changed and how to settle it, and
# fails.
driver_restore() {
    local answer
    if answer="$(driver_request restore '{"restoreAll":{}}' 120000)" \
        && jq -e '.result.restored.report.remaining | type == "array" and length == 0' <<<"$answer" >/dev/null; then
        jq -r '.result.restored.report.dropped // [] | .[] | "test.sh: NOTICE dropped a journaled setting whose target is gone: \(tojson)"' \
            <<<"$answer" >&2
        return 0
    fi
    echo "test.sh: FAILURE these settings changed by the test driver could not be restored:" >&2
    if jq -e '.result.restored.report.remaining' <<<"$answer" >/dev/null 2>&1; then
        jq -r '.result.restored.report.remaining[] | "  - \(.setting | tojson): \(.reason)"' <<<"$answer" >&2
    else
        echo "  the driver answered: ${answer:-nothing within the deadline}" >&2
        [[ -s "$DRIVER_JOURNAL" ]] && sed 's/^/  - /' "$DRIVER_JOURNAL" >&2
    fi
    echo "test.sh: they stay journaled in $DRIVER_JOURNAL and every run restores them before any check;" \
        "to settle one by hand, put it back in System Settings or Control Center and delete its line there" >&2
    return 1
}

# driver_journal_failures HELLO: names, as failures, every setting the hello status still lists in the journal (or
# why the journal cannot be read); used when the driver cannot restore them, so they are never passed over silently.
driver_journal_failures() {
    jq -r --arg file "$DRIVER_JOURNAL" '.result.status.report.journal
        | if has("entries") then
            .entries.settings[]
            | "test.sh: FAILURE a setting an earlier run changed stays changed and cannot be restored without the grant: \(tojson)"
          else
            "test.sh: FAILURE the settings journal \($file) cannot be read: \(.unreadable.reason)"
          end' <<<"$1" >&2
    if ! jq -e '.result.status.report.journal.entries.settings | length == 0' <<<"$1" >/dev/null 2>&1; then
        echo "test.sh: they stay journaled in $DRIVER_JOURNAL; the first run with the grant restores them before any check," \
            "or put each back in System Settings or Control Center and delete its line there" >&2
    fi
}

# driver_start: takes the machine-wide run lock (before the bundle is replaced, so a second run of the same checkout
# never deletes the running driver), unregisters the scratch bundles earlier runs left, assembles and starts the driver,
# refuses a driver that journals anywhere but beside the lock, refuses the run with the owner's one-time step (and every
# setting an earlier run left changed) when it is not trusted for Accessibility, restores whatever an earlier run left
# changed (refusing the run, with every setting named, when that is impossible), and exports the channel for the tests.
driver_start() {
    local app hello trust journal
    platform_lock
    scratch_sweep_earlier \
        || fail "scratch bundles left by an earlier run could not be unregistered and deleted, so no check starts"
    app="$("$SCRIPT_DIR/bundle-test-driver.sh" --scratch-path "$REPO_ROOT/build/platform-swiftpm" | tail -n 1)" \
        || fail "the test driver could not be assembled (scripts/bundle-test-driver.sh)"
    DRIVER_CHANNEL="$FABRIC_RUN_DIR/driver"
    mkdir -p "$DRIVER_CHANNEL" && : > "$DRIVER_CHANNEL/requests.jsonl" && : > "$DRIVER_CHANNEL/responses.jsonl" \
        || fail "cannot create the driver channel $DRIVER_CHANNEL"
    open -g -n "$app" --args --channel "$DRIVER_CHANNEL" || fail "LaunchServices could not start $app"
    if ! hello="$(driver_await hello 20)"; then
        driver_kill
        DRIVER_CHANNEL=""
        fail "the test driver did not answer in $FABRIC_RUN_DIR/driver/responses.jsonl"
    fi
    trust="$(jq -r '.result.status.report.accessibility' <<<"$hello")"
    journal="$(jq -r '.result.status.report.journalPath' <<<"$hello")"
    if [[ "$(jq -r '.result.status.report.screen' <<<"$hello")" == locked ]]; then
        driver_quit
        fail "screen locked: no interface step or screen capture can run while the Mac's screen is locked. Unlock it, then run scripts/test.sh platform --opt-in again."
    fi
    if [[ "$journal" != "$DRIVER_JOURNAL" ]]; then
        driver_quit
        fail "the test driver journals settings in $journal, not in $DRIVER_JOURNAL beside the run lock"
    fi
    if [[ "$trust" != granted ]]; then
        driver_journal_failures "$hello"
        driver_quit
        fail "Accessibility is not granted to the test driver, so the platform suite cannot run unattended. $(jq -r '.result.status.report.instruction' <<<"$hello") Then run scripts/test.sh platform --opt-in again."
    fi
    if ! driver_restore; then
        driver_quit
        fail "settings left changed by an earlier run could not be restored, so no check starts"
    fi
    export FABRIC_TEST_DRIVER_CHANNEL="$DRIVER_CHANNEL"
    # Keep the display awake for the run (a locked or sleeping screen fails every interface step); caffeinate ends by
    # itself when this runner exits.
    /usr/bin/caffeinate -d -i -w $$ &
}

# driver_stop: restores every setting the tests changed, quits the driver and only then releases the run lock (runs
# after the suite and on every exit); fails when a setting stays changed.
driver_stop() {
    local status=0
    if [[ -n "$DRIVER_CHANNEL" ]]; then
        driver_restore || status=1
        driver_quit
    fi
    platform_unlock || status=1
    return $status
}

# platform_check_results XML: prints one JSON object mapping every test case of a Swift Testing xunit report
# (`<suite class>/<test name>`) to passed, failed or skipped.
platform_check_results() {
    "$FABRIC_PYTHON" - "$1" <<'PYTHON'
import json
import sys
import xml.etree.ElementTree as tree

def outcome(case):
    if case.find("failure") is not None or case.find("error") is not None:
        return "failed"
    if case.find("skipped") is not None:
        return "skipped"
    return "passed"

cases = tree.parse(sys.argv[1]).iter("testcase")
print(json.dumps({f'{case.get("classname", "")}/{case.get("name", "")}': outcome(case) for case in cases}, sort_keys=True))
PYTHON
}

# platform_summary STATUS RESTORE: merges every recorded platform fact into <run>/platform-facts/summary.json
# (one key per check; `_run` with the outcome and whether the final restore was complete; `_checks` with each
# test's pass, fail or skip from the xunit report) and copies it to build/platform-facts-summary.json. PN-M8 runs
# once per machine, so its machine-wide record stands in for it when this run skipped it.
platform_summary() {
    local facts="$FABRIC_RUN_DIR/platform-facts" outcome=passed file checks
    local xunit="$FABRIC_RUN_DIR/xunit-platform-swift-testing.xml" once="$PLATFORM_RECORD"
    [[ "$1" -eq 0 ]] || outcome=failed
    mkdir -p "$facts" || return 1
    if [[ -f "$xunit" ]]; then
        checks="$(platform_check_results "$xunit")" || { echo "test.sh: cannot read $xunit" >&2; return 1; }
    else
        checks='{"_missing": "swift test wrote no xunit report"}'
    fi
    {
        jq -n --arg outcome "$outcome" --arg restore "$2" --arg run "$FABRIC_RUN_DIR" --argjson checks "$checks" \
            '{"_run": {"outcome": $outcome, "settingsRestore": $restore, "folder": $run}, "_checks": $checks}'
        for file in "$facts"/*.json; do
            [[ -f "$file" && "${file##*/}" != summary.json ]] || continue
            jq --arg check "$(basename "$file" .json)" '{($check): .}' "$file"
        done
        if [[ ! -f "$facts/PN-M8.json" && -f "$once" ]]; then
            jq '{"PN-M8": .}' "$once"
        fi
    } | jq -s 'add' > "$facts/summary.json.tmp" && mv "$facts/summary.json.tmp" "$facts/summary.json" || {
        echo "test.sh: cannot write $facts/summary.json" >&2
        return 1
    }
    mkdir -p "$REPO_ROOT/build" && cp "$facts/summary.json" "$REPO_ROOT/build/platform-facts-summary.json" || return 1
    echo "test.sh: platform facts of $(( $(jq 'length' "$facts/summary.json") - 2 )) checks in $facts/summary.json (copied to build/platform-facts-summary.json)"
}

# 5. Afterwards (runs on every exit): restore and quit the driver (a setting that stays changed fails the run), kill
# what still holds this run directory or its temporary folder, unregister and delete the platform run's scratch
# bundles, delete the run's temporary folder, prune old run directories.
cleanup() {
    local status=$? pids pid
    driver_stop || status=1
    # The runner lets go of the run lock first: a process that still holds it is one this run started and left
    # behind, and the lookup's own subshell must not hold it (lsof would name that subshell).
    exec 9>&-
    pids="$({ lsof -t +D "$FABRIC_RUN_DIR"; lsof -t +D "$RUN_TMP"; } 2>/dev/null | sort -u | grep -vx "$$" || true)"
    for pid in $pids; do kill -TERM "$pid" 2>/dev/null || true; done
    if [[ -n "$pids" ]]; then
        sleep 2
        for pid in $pids; do kill -KILL "$pid" 2>/dev/null || true; done
    fi
    if [[ "$SUITE" == platform ]]; then
        scratch_sweep_run || status=1
    fi
    detach_volumes_under "$RUN_TMP"
    rm -rf "$RUN_TMP"
    if [[ "${FABRIC_KEEP_RUN_DIRS:-0}" != "1" ]]; then
        find "$RUN_ROOT" -mindepth 1 -maxdepth 1 -type d -mtime +0 ! -path "$FABRIC_RUN_DIR" -exec rm -rf {} + 2>/dev/null || true
    fi
    exit "$status"
}
trap cleanup EXIT

# 3. Build, with the flags of scripts/lib/swift-flags.sh: the Testing macros plugin with the Command Line Tools
# selected (BB F16) and the build folder. The build writes the symbol graph of every Sources module into
# SYMBOL_GRAPHS (Package.swift), which lint's L6 reads after it.
# shellcheck source=lib/swift-flags.sh
source "$SCRIPT_DIR/lib/swift-flags.sh" || fail "cannot read scripts/lib/swift-flags.sh"
SYMBOL_GRAPHS="$(fabric_symbol_graph_folder "$REPO_ROOT")"
fabric_debug_swift_flags "$SWIFTPM_CACHE" "$SCRATCH_PATH"
SWIFT_FLAGS=("${FABRIC_DEBUG_SWIFT_FLAGS[@]}")
[[ $COVERAGE -eq 1 ]] && SWIFT_FLAGS+=(--enable-code-coverage)

# The platform suite needs its interface driver before anything is built for the tests, so a missing
# Accessibility grant stops the run at once with the owner's one-time step.
[[ "$SUITE" == platform ]] && driver_start

# `bench` alone needs only its release build (`run_suite bench`), so it skips the debug one.
if [[ "$SUITE" != bench ]]; then
    (cd "$REPO_ROOT" && swift build --build-tests "${SWIFT_FLAGS[@]}") || fail "swift build failed"
    BIN_PATH="$(cd "$REPO_ROOT" && swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"
    export FABRIC_HOST_BIN="$BIN_PATH/FabricHost"
fi

# The second half of the run's lint (see section 1): L6 on the symbol graphs the build above just wrote.
if [[ $LINT_AFTER_BUILD -eq 1 ]]; then
    lint_started=$SECONDS
    "$SCRIPT_DIR/lint.sh" --rules L6 --symbol-graphs "$SYMBOL_GRAPHS" || fail "lint failed (L6)"
    LINT_SECONDS=$((${LINT_SECONDS:-0} + SECONDS - lint_started))
fi

# The Budget suites' build: release, as their budgets are, with testing enabled because some test targets use
# `@testable import`; in a folder of its own, so the flag never invalidates bench.sh's release build.
BUDGET_SCRATCH="${SCRATCH_PATH:-$REPO_ROOT/.build}/budget-release"
BUDGET_FLAGS=(--cache-path "$SWIFTPM_CACHE")
case "$(xcode-select -p 2>/dev/null)" in
    */CommandLineTools*) BUDGET_FLAGS+=(-Xswiftc -load-plugin-library -Xswiftc "$FABRIC_TESTING_MACROS") ;;
esac
BUDGET_FLAGS+=(-c release -Xswiftc -enable-testing --scratch-path "$BUDGET_SCRATCH")

case "$SUITE" in
    keychain | platform | gui) export FABRIC_OPT_IN_SUITE="$SUITE" ;;
esac

# narrow ARGS...: sets NARROWED to ARGS with the suite's own --filter patterns ANDed with the caller's (USER_FILTERS,
# see the header): one lookahead pattern per pair, so a test runs only when its ID matches both. A suite selected by
# skips alone (unit) takes the caller's patterns as they are; without caller patterns ARGS stay as they were. Every
# suite pattern matches a selected test's own ID, which holds its suites' IDs: each is an unanchored name, and the
# calls suite's pattern also matches the IDs inside such a suite (CALLS_SUITES).
narrow() {
    local own=() pattern mine
    NARROWED=()
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == --filter && $# -ge 2 ]]; then
            own+=("$2"); shift 2
        else
            NARROWED+=("$1"); shift
        fi
    done
    if [[ ${#USER_FILTERS[@]} -eq 0 ]]; then
        for pattern in ${own[@]+"${own[@]}"}; do NARROWED+=(--filter "$pattern"); done
    elif [[ ${#own[@]} -eq 0 ]]; then
        for mine in "${USER_FILTERS[@]}"; do NARROWED+=(--filter "$mine"); done
    else
        for pattern in "${own[@]}"; do
            for mine in "${USER_FILTERS[@]}"; do NARROWED+=(--filter "^(?=.*(?:$pattern))(?=.*(?:$mine))"); done
        done
    fi
}

# The run's `swift test` calls, one line each (label, exit status, event stream, seconds, xUnit report), which
# scripts/test-report.py judges when the suites are done (`report_run`).
STREAMS="$FABRIC_RUN_DIR/streams.tsv"
# Set while a `cost` run measures a suite: its calls run serially and are labelled cost-<label>.
COST=0
# The serial flag of `cost` and of the admission's serial pass, the only runs that measure a test's own duration: in a
# parallel run a test's duration includes the others' (docs/TESTING.md 6).
COST_SERIAL=(--no-parallel)
# Set while an admission pass runs (repeat, contention or serial): its calls are labelled admit-<pass>-<label> and get
# PASS_ARGS, the pass's repetitions; the serial pass runs with COST_SERIAL (see the header).
ADMIT_PASS=""
PASS_ARGS=()
ADMIT_REPETITIONS=20
ADMIT_CONTENTION_REPETITIONS=5
ADMIT_SERIAL_REPETITIONS=3

# The no-progress watchdog every `swift_test` call runs under (see the header): perl WATCHDOG INTERVAL GRACE TMPDIR
# STREAM HANG -- COMMAND... runs COMMAND as its child and exits with the child's status (128 + the signal for one a
# signal ended), or with 124 after it stopped the child. Progress is a `testEnded` or `testCaseEnded` event in a test
# process's own stream (SwiftPM's `swiftpm-test-output-*/event-stream-<n>-<bundle>.jsonl` folders in TMPDIR that
# appeared after the start) or in STREAM; a one-second SIGALRM tick reads the complete lines appended since the last
# tick. With FABRIC_WATCHDOG_TICKS naming a FIFO (the runner's own tests only) there is no one-second alarm: each tick
# is a SIGALRM the test's stand-in sends, and the watchdog acknowledges every tick it does not fire on with a line
# `idle <ticks without progress>` on the FIFO, which the stand-in reads before its next tick, since signals sent back
# to back coalesce. On the tick it fires on (or once SIGUSR1 came) it writes nothing and goes straight to stopping the
# tree, so the stand-in waits in its read until the SIGTERM ends it: everything a test sees was written before the
# watchdog decided, and nothing depends on how far the stand-in gets before the signal. The watchdog opens the FIFO
# once, at its first acknowledgement, and keeps it open until it exits, so the waiting read gets no end of file and
# the stand-in reads every acknowledgement from one stream: a FIFO opened anew per tick would let a reader attach to
# the previous writer before it closed and read an end of file instead of its line. The interval then counts those
# ticks, so a test drives the watchdog through any number of them without waiting on a clock.
# The watchdog never misses a signal: it keeps SIGALRM, SIGUSR1, SIGTERM, SIGINT, SIGHUP and SIGCHLD blocked while it
# works, and each turn it reaps its child if it ended (waitpid WNOHANG), acts on the flags its handlers set, then
# sleeps in sigsuspend, which unblocks those signals and sleeps in one step. A signal that comes at any moment after it
# last read its flags (a stand-in's next tick sent the moment it read its acknowledgement among them) is held until
# that sleep and ends it at once; perl runs its handlers only between statements, so a sleep in waitpid with the
# signals open could start just after one arrived and never see it. The handlers only set flags; SIGCHLD wakes the
# watchdog to reap swift test. The signals are unblocked during the sleep whatever mask the watchdog inherited, and
# its child starts with that inherited mask, so swift test takes SIGTERM as before.
# SwiftPM starts each test process in a process group of its own, so the watchdog signals the process tree under its
# child (from `ps`), not a group. A SIGTERM, SIGINT or SIGHUP to the watchdog (a cancelled run) goes on to that tree.
WATCHDOG_SECONDS="${FABRIC_WATCHDOG_SECONDS:-300}"
# The design suite (FabricDesignTests, outside `all`, never gating; CR-W14-14) renders for minutes inside one test, so
# its interval is fifteen minutes unless FABRIC_WATCHDOG_SECONDS names one: about twice the longest design test in the
# run history (503 s), and half the machine queue's 1800 s limit for a `test`-class job, so a filtered design run that
# hangs is stopped with its hang report instead of being killed by the queue without one.
DESIGN_WATCHDOG_SECONDS="${FABRIC_WATCHDOG_SECONDS:-900}"
WATCHDOG_GRACE_SECONDS="${FABRIC_WATCHDOG_GRACE_SECONDS:-10}"
[[ "$WATCHDOG_SECONDS" =~ ^[0-9]+$ && "$WATCHDOG_SECONDS" -ge 1 ]] \
    || fail "FABRIC_WATCHDOG_SECONDS must be a whole number of seconds, at least 1"
[[ "$WATCHDOG_GRACE_SECONDS" =~ ^[0-9]+$ ]] || fail "FABRIC_WATCHDOG_GRACE_SECONDS must be a whole number of seconds"
WATCHDOG='
use strict;
use warnings;
use IO::Handle ();
use JSON::PP ();
use POSIX ();
my ($interval, $grace, $tmp, $stream, $hang, $separator, @command) = @ARGV;
die "watchdog: no command\n" unless defined $separator && $separator eq "--" && @command;
sub listing { my ($folder, $pattern) = @_; opendir(my $dh, $folder) or return (); my @names = grep { /$pattern/ } readdir($dh); closedir($dh); return map { "$folder/$_" } @names; }
my %earlier = map { $_ => 1 } listing($tmp, qr/^swiftpm-test-output-/);
sub index_of { my ($path) = @_; return $path =~ m{/event-stream-(\d+)-[^/]*$} ? $1 : 0; }
sub own_streams { return sort { index_of($a) <=> index_of($b) || $a cmp $b } map { listing($_, qr/^event-stream-.*\.jsonl$/) } grep { !$earlier{$_} && -d $_ } listing($tmp, qr/^swiftpm-test-output-/); }
my %offset;
sub ended_since_last_look {
    my $ended = 0;
    for my $file (own_streams(), $stream) {
        open(my $fh, "<", $file) or next;
        seek($fh, $offset{$file} // 0, 0);
        while (my $line = <$fh>) {
            last unless $line =~ /\n\z/;
            $offset{$file} = tell($fh);
            $ended++ if $line =~ /"kind"\s*:\s*"test(?:Case)?Ended"/;
        }
        close($fh);
    }
    return $ended;
}
sub tree {
    my ($root) = @_;
    my %children;
    for (`/bin/ps -A -o pid= -o ppid=`) { my ($pid, $parent) = split; push @{ $children{$parent} }, $pid if defined $parent; }
    my @all = ($root);
    for (my $i = 0; $i < @all; $i++) { push @all, @{ $children{ $all[$i] } // [] }; }
    return @all;
}
sub status_of { my ($wait) = @_; return POSIX::WIFSIGNALED($wait) ? 128 + POSIX::WTERMSIG($wait) : POSIX::WEXITSTATUS($wait); }
my %flag;
for my $signal (qw(ALRM USR1 TERM INT HUP CHLD)) { $SIG{$signal} = sub { $flag{$signal} = 1; }; }
my @own = (POSIX::SIGALRM(), POSIX::SIGUSR1(), POSIX::SIGTERM(), POSIX::SIGINT(), POSIX::SIGHUP(), POSIX::SIGCHLD());
my ($inherited, $asleep) = (POSIX::SigSet->new, POSIX::SigSet->new);
POSIX::sigprocmask(POSIX::SIG_BLOCK(), POSIX::SigSet->new(@own), $inherited) or die "watchdog: cannot block its signals: $!\n";
POSIX::sigprocmask(POSIX::SIG_BLOCK(), undef, $asleep) or die "watchdog: cannot read its signal mask: $!\n";
$asleep->delset($_) for @own;
my $child = fork();
die "watchdog: cannot fork: $!\n" unless defined $child;
if ($child == 0) {
    POSIX::sigprocmask(POSIX::SIG_SETMASK(), $inherited) or do { print STDERR "watchdog: cannot restore the signal mask: $!\n"; POSIX::_exit(127); };
    exec { $command[0] } @command or do { print STDERR "watchdog: cannot run $command[0]: $!\n"; POSIX::_exit(127); };
}
my $ticks = $ENV{FABRIC_WATCHDOG_TICKS} // "";
my $acknowledgements;
sub acknowledge {
    my ($idle) = @_;
    unless ($acknowledgements) {
        open($acknowledgements, ">", $ticks) or die "watchdog: cannot open $ticks: $!\n";
        $acknowledgements->autoflush(1);
    }
    local $SIG{PIPE} = "IGNORE";
    print $acknowledgements "idle $idle\n";
}
my $idle = 0;
alarm 1 unless length $ticks;
while (1) {
    if (waitpid($child, POSIX::WNOHANG()) == $child) { alarm 0; exit status_of($?); }
    delete $flag{CHLD};
    for my $signal (grep { $flag{$_} } qw(TERM INT HUP)) { delete $flag{$signal}; kill $signal, tree($child); }
    if (delete $flag{ALRM}) {
        $idle = ended_since_last_look() > 0 ? 0 : $idle + 1;
        $flag{USR1} = 1 if $idle >= $interval;
        if (!length $ticks) { alarm 1; } elsif (!$flag{USR1}) { acknowledge($idle); }
    }
    last if $flag{USR1};
    POSIX::sigsuspend($asleep);
}
alarm 0;
my @tree = tree($child);
my $saved = "";
for my $file (own_streams()) { open(my $fh, "<", $file) or next; local $/; $saved .= <$fh> // ""; close($fh); }
kill "TERM", @tree;
my $stopped = "SIGTERM";
my $until = time + $grace;
while (time < $until && grep { kill 0, $_ } @tree) { waitpid($child, POSIX::WNOHANG()); select(undef, undef, undef, 0.1); }
my @left = grep { kill 0, $_ } @tree;
if (@left) { kill "KILL", @left; $stopped = "SIGKILL"; }
waitpid($child, 0);
if (length $saved) { open(my $fh, ">", $stream) or die "watchdog: cannot write $stream: $!\n"; print $fh $saved; close($fh); }
open(my $out, ">", $hang) or die "watchdog: cannot write $hang: $!\n";
print $out JSON::PP->new->canonical->encode({ intervalSeconds => $interval + 0, stoppedWith => $stopped, processes => scalar(@tree), journal => $ENV{FABRIC_PENDING_WAITS} // "" }), "\n";
close($out);
print STDERR "test.sh: HANG no test ended for $interval s: stopped swift test (", scalar(@tree), " processes) with $stopped (report: $hang)\n";
exit 124;
'

# swift_test LABEL ARGS...: one `swift test` run, narrowed by the caller's --filter patterns (`narrow`), writing its
# event stream and xUnit report into the run folder and listing them in STREAMS; a filter that matches nothing is
# announced, not hidden. SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED makes each parameterized case's events carry the
# case's ID, so the report pairs cases that run in parallel (the stream's format is pinned by the recorded fixtures in
# Tests/FabricToolingTests/Fixtures/events).
swift_test() {
    local label="$1"; shift
    # The interval follows the suite the label names (before the cost and admission prefixes), so each run_suite line
    # keeps the `suite) swift_test suite ARGS` shape the affected selection and its oracle read.
    local interval="$WATCHDOG_SECONDS"
    [[ "$label" == design ]] && interval="$DESIGN_WATCHDOG_SECONDS"
    [[ $COST -eq 1 ]] && label="cost-$label"
    [[ -n "$ADMIT_PASS" ]] && label="admit-$ADMIT_PASS-$label"
    local log="$FABRIC_RUN_DIR/swift-test-$label.log" stream="$FABRIC_RUN_DIR/events-$label.jsonl"
    local xunit="$FABRIC_RUN_DIR/xunit-$label.xml" status started=$SECONDS serial=()
    local waits="$FABRIC_RUN_DIR/waits-$label.jsonl" hang="$FABRIC_RUN_DIR/hang-$label.json"
    [[ $COST -eq 1 || "$ADMIT_PASS" == serial ]] && serial=("${COST_SERIAL[@]}")
    narrow "$@"
    rm -f "$stream" "$waits" "$hang"
    : > "$waits"
    (cd "$REPO_ROOT" && SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1 FABRIC_PENDING_WAITS="$waits" \
        perl -e "$WATCHDOG" "$interval" "$WATCHDOG_GRACE_SECONDS" "$TMPDIR" "$stream" "$hang" -- \
        swift test --skip-build "${SWIFT_FLAGS[@]}" \
        ${serial[@]+"${serial[@]}"} --event-stream-output-path "$stream" --xunit-output "$xunit" \
        ${NARROWED[@]+"${NARROWED[@]}"} ${PASS_ARGS[@]+"${PASS_ARGS[@]}"} ${EXTRA[@]+"${EXTRA[@]}"}) 2>&1 | tee "$log"
    status="${PIPESTATUS[0]}"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$status" "$stream" "$((SECONDS - started))" "$xunit" "$hang" >> "$STREAMS"
    if grep -q "No matching test cases were run" "$log"; then
        echo "test.sh: NOTICE suite $label matched no tests" >&2
    fi
    return "$status"
}

# report_run MODE: judges every call in STREAMS with scripts/test-report.py (`run` for the ordinary suites, `cost`
# for a cost run), records the outcomes in the history under the run's tree (IDENTITY) and writes
# build/test-report.md, build/test-work-items.json and <run>/test-report.json; fails when the report finds a reason to
# fail the run (see the header, FLAKY among them) or cannot judge it or record it.
report_run() {
    local timing=(--run-seconds "$SECONDS") outputs
    [[ -n "$LINT_SECONDS" && "$1" != admit ]] && timing+=(--lint-seconds "$LINT_SECONDS")
    outputs=(--json "$FABRIC_RUN_DIR/test-report.json" --markdown "$REPO_ROOT/build/test-report.md"
        --work-items "$REPO_ROOT/build/test-work-items.json")
    if [[ "$1" == admit ]]; then
        outputs=(--json "$FABRIC_RUN_DIR/admission-report.json" --markdown "$REPO_ROOT/build/admission-report.md"
            --work-items "$REPO_ROOT/build/admission-work-items.json" --admission "$ADMIT_PLAN"
            --repetitions "$ADMIT_REPETITIONS" --contention-repetitions "$ADMIT_CONTENTION_REPETITIONS"
            --serial-repetitions "$ADMIT_SERIAL_REPETITIONS")
    fi
    "$FABRIC_PYTHON" -I "$SCRIPT_DIR/test-report.py" --mode "$1" --manifest "$STREAMS" \
        --verdicts "$SCRIPT_DIR/test-verdicts.txt" --classes "$SCRIPT_DIR/test-classes.txt" \
        --budgets "$SCRIPT_DIR/test-budgets.txt" "${outputs[@]}" "${timing[@]}" \
        --history "$HISTORY_DB" ${IDENTITY[@]+"${IDENTITY[@]}"}
}

# admission_pass PASS ENTRIES...: runs one admission pass (see the header) over "suite<TAB>pattern" entries, each suite
# narrowed by its pattern the way `affected` narrows it, skipping the suites ADMIT_FAILED lists (an earlier pass of
# theirs failed, which refuses the admission already); adds each suite whose pass fails to ADMIT_FAILED.
ADMIT_FAILED=" "
admission_pass() {
    local entry suite
    ADMIT_PASS="$1"; shift
    case "$ADMIT_PASS" in
        repeat) PASS_ARGS=(--repeat-until fail --maximum-repetitions "$ADMIT_REPETITIONS") ;;
        contention) PASS_ARGS=(--repeat-until fail --maximum-repetitions "$ADMIT_CONTENTION_REPETITIONS") ;;
        serial) PASS_ARGS=(--maximum-repetitions "$ADMIT_SERIAL_REPETITIONS") ;;
    esac
    for entry in "$@"; do
        suite="${entry%%$'\t'*}"
        if [[ "$ADMIT_FAILED" == *" $suite "* ]]; then
            echo "test.sh: admit: the $ADMIT_PASS pass skips $suite, whose earlier pass failed" >&2
            continue
        fi
        USER_FILTERS=("${entry#*$'\t'}")
        if [[ "$ADMIT_PASS" == contention ]]; then
            SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=$(( 4 * CPUS )) run_suite "$suite" || ADMIT_FAILED+="$suite "
        else
            run_suite "$suite" || ADMIT_FAILED+="$suite "
        fi
    done
    ADMIT_PASS=""
    PASS_ARGS=()
    USER_FILTERS=()
}

# run_admission: the three passes of `admit` (see the header) into their own manifest, then their judgement; fails when
# the admission is refused.
run_admission() {
    local status=0 all_streams="$STREAMS"
    STREAMS="$FABRIC_RUN_DIR/admission-streams.tsv"
    admission_pass repeat "${ADMIT_RUNS[@]}"
    if [[ ${#ADMIT_JUDGED[@]} -gt 0 ]]; then
        admission_pass contention "${ADMIT_JUDGED[@]}"
        admission_pass serial "${ADMIT_JUDGED[@]}"
    fi
    report_run admit || status=1
    STREAMS="$all_streams"
    if [[ $status -eq 0 ]]; then
        echo "test.sh: admit: ADMITTED (build/admission-report.md)" >&2
    else
        echo "test.sh: admit: REFUSED (build/admission-report.md)" >&2
    fi
    return $status
}

# The calls suite's selector, anchored the same way: suites whose type name ends in `CallsTests`
# (`AiortcMediaCallsTests`). A bare `Calls` also caught every test whose name or file held the word
# (`firstFrameMakesZeroRequestsAndZeroDecryptCalls`, `twoLogCallsOfTheSameTextCountTwice`), so `unit` left them out and
# `calls` ran them, and ran a system test (`endedOrExpiredCallsNeverRing`) a second time.
CALLS_SUITES='CallsTests(/|$)'

# Everything `unit` leaves to another suite: the five integration-style targets (design's among them), the app role's
# tests that `ui` runs with them, the opt-in suites that are selected by name (an opt-in test in a library test target
# must not run without the owner present) and the suites that run on their own (CALLS_SUITES, WireBytes, and the
# wall-clock Budget suites, which run with bench so a loaded machine cannot fail them) so no test runs twice. The target
# suites (integration, interop, system, ui, design) skip the Budget suites of their targets for the same reason: a debug
# build cannot meet a release budget.
UNIT_SKIPS=(
    --skip FabricIntegrationTests --skip FabricInteropTests --skip FabricSystemTests --skip FabricUITests --skip FabricDesignTests
    --skip FabricAppRoleTests --skip Keychain --skip FabricPlatformChecks --skip Gui --skip "$CALLS_SUITES" --skip WireBytes
    --skip Budget
)

run_suite() {
    case "$1" in
        unit) swift_test unit "${UNIT_SKIPS[@]}" ;;
        integration) swift_test integration --filter FabricIntegrationTests --skip Budget ;;
        interop) swift_test interop --filter FabricInteropTests --skip "$CALLS_SUITES" --skip Budget ;;
        calls) swift_test calls --filter "$CALLS_SUITES" ;;
        system) swift_test system --filter FabricSystemTests --skip Budget ;;
        ui) swift_test ui --filter FabricUITests --filter FabricAppRoleTests --skip Budget ;;
        design) swift_test design --filter FabricDesignTests --skip Budget ;;
        keychain) swift_test keychain --filter Keychain ;;
        platform)
            local status=0 restore=complete
            swift_test platform --filter FabricPlatformChecks || status=1
            driver_stop || { status=1; restore=incomplete; }
            scratch_sweep_run || status=1
            platform_summary "$status" "$restore" || status=1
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
            local status=0 log="$FABRIC_RUN_DIR/swift-test-budget.log"
            narrow --filter Budget
            if (cd "$REPO_ROOT" && swift build --build-tests "${BUDGET_FLAGS[@]}"); then
                (cd "$REPO_ROOT" && swift test --skip-build "${BUDGET_FLAGS[@]}" "${NARROWED[@]}" --no-parallel) 2>&1 | tee "$log"
                [[ "${PIPESTATUS[0]}" -eq 0 ]] || status=1
                grep -q "No matching test cases were run" "$log" && echo "test.sh: NOTICE suite budget matched no tests" >&2
            else
                echo "test.sh: the release build of the Budget suites failed" >&2
                status=1
            fi
            "$SCRIPT_DIR/bench.sh" ${EXTRA[@]+"${EXTRA[@]}"} || status=1
            return $status ;;
    esac
}

# 4. Suites, then the report over their event streams (bench runs no `swift_test` and is judged by bench.sh).
OVERALL=0
case "$SUITE" in
    all)
        for suite in unit integration interop calls system ui locale; do
            run_suite "$suite" || { echo "test.sh: suite $suite failed" >&2; OVERALL=1; }
        done ;;
    affected)
        if [[ $AFFECTED_EVERYTHING -eq 1 ]]; then
            for suite in unit integration interop calls system ui locale; do
                run_suite "$suite" || { echo "test.sh: suite $suite failed" >&2; OVERALL=1; }
            done
        else
            # Each suite runs once, narrowed by its selection pattern the way a caller's --filter narrows it.
            for entry in "${AFFECTED_SUITES[@]}"; do
                USER_FILTERS=("${entry#*$'\t'}")
                run_suite "${entry%%$'\t'*}" || { echo "test.sh: suite ${entry%%$'\t'*} failed" >&2; OVERALL=1; }
            done
            USER_FILTERS=()
        fi ;;
    admit) run_admission || exit 1 ;;
    gate)
        # Admission first (nothing to admit passes it): a refused change never waits for `all`.
        if [[ ${#ADMIT_RUNS[@]} -gt 0 ]]; then
            run_admission || exit 1
        else
            echo "test.sh: gate: nothing to admit: no test file or test-support module changed" >&2
        fi
        for suite in unit integration interop calls system ui locale; do
            run_suite "$suite" || { echo "test.sh: suite $suite failed" >&2; OVERALL=1; }
        done ;;
    cost)
        [[ ${#COST_SUITES[@]} -gt 0 ]] || COST_SUITES=(unit integration interop calls system ui locale)
        COST=1
        for suite in "${COST_SUITES[@]}"; do
            run_suite "$suite" || { echo "test.sh: suite $suite failed in the cost run" >&2; OVERALL=1; }
        done
        COST=0 ;;
    *) run_suite "$SUITE" || OVERALL=1 ;;
esac
case "$SUITE" in
    bench | admit) ;;
    cost) report_run cost || OVERALL=1 ;;
    *) report_run run || OVERALL=1 ;;
esac
exit $OVERALL
