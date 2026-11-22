#!/usr/bin/env bash
# The one entry point for Fabric's test suites (ES 1.13.6, BB 1.5).
#
# Usage: scripts/test.sh <suite> [--coverage] [--opt-in] [--scratch-path DIR] [--prebuilt|--prebuilt-only] [--print-calls] [-- extra swift test arguments]
#        scripts/test.sh cost [unit|integration|interop|calls|system|ui|locale] [options as above]
#        scripts/test.sh design [--shard NAME]... [--keep-renders] [options as above]
#        scripts/test.sh cost design [--shard NAME] [options as above]
#        scripts/test.sh report [--opt-in] [--scratch-path DIR] [-- [--filter PATTERN] [bench.sh options]]
#
#   --scratch-path DIR  SwiftPM build folder for every `swift build` and `swift test` call of the run (and for
#                       lint.sh), so parallel verifiers and worktrees do not collide on `.build`; the
#                       FABRIC_SCRATCH_PATH environment value does the same, the option wins
#   --prebuilt          build nothing when scripts/prebuild.sh recorded a whole-package build of
#                       this exact tree in the build folder and no build ran there since (scripts/lib/prebuilt.sh): the
#                       suites of one check share that build. System uses the recorded bundle when present and
#                       assembles it from the build when absent. When the record does not hold
#                       (another tree, a changed file, a build since, no record) the run says why and builds as without
#                       the option. Not with --coverage, which builds with other flags
#   --prebuilt-only     as --prebuilt, but a record that does not hold fails the run before anything starts: suites
#                       running side by side in one build folder must never build while another one tests
#   --shard NAME        a shard of the design suite to run (scripts/design-shards.txt), for `design` and
#                       `cost design` only: each shard is its own machine-queue job, so the queue runs them side by side;
#                       `design` takes the option more than once and runs the shards named, `cost design` takes one
#   --keep-renders      `design` only, off by default: every render the run writes goes to
#                       .build/design-renders/<short commit>/ of the checkout (FABRIC_DESIGN_RENDERS, unless the caller
#                       set it), which the run's end does not delete, and scripts/design-render-index.py writes its
#                       index.md there (each picture, its screen, size and appearance)
#   --print-calls       print the `swift test` calls the run would make instead of making them, one line each: the
#                       call's label, then its selection arguments (the serial flag, --filter and --skip patterns as
#                       `narrow` builds them, the extra arguments), separated by tabs; exits 0
#                       before anything is written, locked, built or started. Only for the suites above that run
#                       nothing but `swift test` (unit, integration, interop, calls, system, ui, locale, design,
#                       keychain, gui, all and cost); the runner's selection tests read it. `unit` prints its one
#                       selection, which each of its bundles' calls shares (see `unit` below)
#
# A `--filter PATTERN` after `--` narrows the suite: it runs the tests of the suite that PATTERN also matches, never
# tests of another suite (`scripts/test.sh integration -- --filter TuwunelInstanceTests` runs that one integration
# suite, `-- --filter 'TuwunelInstanceTests/registeredUser'` one test of it). PATTERN is a Swift regex matched, like
# Swift Testing's own --filter, against a test's ID (`Module.Suite/test()/File.swift:line:column`), which holds the
# IDs of its suites; several --filter options select the tests any of them matches. `swift test` itself ORs its
# --filter options, so the runner ANDs each of the suite's own patterns with each of these into one lookahead pattern
# (`^(?=.*(?:SUITE))(?=.*(?:PATTERN))`) instead of passing PATTERN on beside them. A --skip after `--` passes on as it
# is and narrows as well. `report` narrows its report suites this way and hands the other extra arguments to bench.sh.
# No suite selects or skips a test by the word Budget: no test is named for a wall-clock budget (lint L20), and each
# budget is protected by a counted test that runs in its target's suite.
#
# Suites that run under `swift test` (a test target or name filter each, see `run_suite`):
#   unit         every library's tests but the app role's (`ui` runs those) plus the tooling tests. Each unit test
#                bundle (the bundle of every test target of Package.swift, scripts/test-targets.py, but the
#                targets another suite runs whole, NON_UNIT_BUNDLES, and only the targets a caller's --filter names
#                when it names targets, `user_targets`; a bundle of the build folder that no current target has is left
#                out and named, and a selected target without a bundle fails the run) is its own test process,
#                launched directly through SwiftPM's swiftpm-testing-helper as `swift test` launches it, at most
#                FABRIC_UNIT_BUNDLE_WIDTH (4) at a time, each in a numbered place (0 to the width less one; stderr
#                says `<Bundle> takes place N` and `<Bundle> gives back place N`, so a stuck run shows which bundles
#                hold the places, and a run whose running bundles all ended without giving their places back fails
#                instead of waiting for good), the bundles of UNIT_LONG_BUNDLES first: parallel `swift test`
#                calls would wait on the build folder's lock, and one call runs its bundles one after another, so the
#                suite took the sum of their times. Every bundle's call gets the suite's one selection (UNIT_SKIPS ANDed
#                with the caller's --filter, as `narrow` builds it) and the extra arguments in the helper's spelling
#                (`helper_arguments`: --repeat-until, --skip, and --maximum-repetitions as --repetitions, since the
#                helper ignores what it does not know; any other extra argument keeps `unit` one `swift test` call),
#                runs under the hang guard
#                below, and writes its own log, event stream and xUnit report, labelled unit-<Bundle>; the runner merges the logs into swift-test-unit.log and prints
#                it when every bundle ended, and the run fails when any bundle failed. With FABRIC_UNIT_BUNDLE_WIDTH=1,
#                with --coverage (SwiftPM merges the profiles) and in `cost`, `unit` is one `swift test` call that runs
#                the bundles one after another (cost measures a test's own duration; the selection is the same)
#   integration  one runtime against tuwunel (FabricIntegrationTests), and the capability tests (FabricCapabilityTests):
#                the app composed from its shipping composition root against tuwunel and nio
#   interop      Fabric against nio, vodozemac, aiortc (FabricInteropTests, calls suites excluded)
#   calls        the media call tests against aiortc: the suites whose type name ends in CallsTests (CALLS_SUITES,
#                `AiortcMediaCallsTests` of FabricCallMediaTests)
#   system       FabricHost processes (FabricSystemTests)
#   ui           the interface tests: FabricUITests and FabricAppRoleTests (the app role's composition, scenes and
#                settings panes), which `unit` leaves to it
#
# Every suite above but `unit` (and `design` below) also runs its tests in test processes launched directly through the
# testing helper, whenever `unit` would (`direct_apply`: FABRIC_UNIT_BUNDLE_WIDTH above 1, no --coverage, not `cost`,
# extra arguments the helper can spell), since a second `swift test` call on one build folder waits for the first
# one's lock, so suites could never run side by side. A suite's processes (`direct_entries`): one per bundle its own
# --filter names (a target, or a pattern that starts with `<Target>\.`), with the patterns that name it and the suite's
# other arguments; for a pattern that names no target (the calls and locale suites), one per test target whose folder holds
# a Swift file named for the suite's word (`suite_word`) or declares a type or function whose name holds it, with the
# whole selection, since every test the pattern selects has that word in its ID. A bundle of SPLIT_BUNDLES is split
# across the number of processes the table gives: its tests are nearly all @MainActor, so one process runs them one
# after another on its main thread. `split_patterns` deals the bundle's Swift files (by file name, the one a test's ID
# ends in) to the processes, the file with the most `@Test`s first, each to the process that holds the fewest so far;
# every process but the last selects the tests of its own files (`^<Target>\..*/(?:<File>|...)\.swift:L:C$`, ANDed
# with the caller's --filter) and the last selects the rest of the bundle by skipping every other process's pattern, so
# each test runs in exactly one process, also one in a file added after the split was dealt. The filtered design
# suite keeps the process-wide theme tests in their own process, as the named shards do. A suite with one process
# keeps its label; otherwise each process is labelled <label>-<Target>, or <label>-<Target>-<n> for the n-th process of
# a split bundle. The processes of one suite call run at most FABRIC_SUITE_PROCESS_WIDTH (the Mac's processor count) at
# a time in numbered places, as unit's bundles do, and each writes its own log, event stream and xUnit report.
# --print-calls prints one line per process of such a suite (its label and selection), and one line for `unit` as
# before.
#
# What a run builds (`plan_build`): a run of one suite whose calls launch their own test processes (unit, integration,
# interop, calls, system, ui, locale and design, when `direct_apply` holds) builds only the test targets it will launch,
# one `swift build --target <Target>` each, and the executables their tests start (RUNTIME_EXECUTABLES), so a run of
# one suite never compiles the other suites' targets and a bundle missing from the build folder stops only a run that
# launches it. A caller's --filter that names targets (`user_targets`: `FabricSyncTests`, `^FabricSyncTests\.Foo`)
# narrows `unit`, and any other such suite, to those targets' bundles, so it builds and launches only them. `all`,
# `cost`, `report`, the opt-in suites and every run that still makes `swift test` calls (FABRIC_UNIT_BUNDLE_WIDTH=1,
# --coverage), which needs every bundle, build the whole package with its tests (`swift build --build-tests`).
#
# `all` runs its suites side by side when they launch their own processes (FABRIC_SUITE_WIDTH, default every suite of
# `all`, at a time; 1 or `direct_apply` false runs them one after another, as `swift test` calls must): each suite in a
# child of its own with its own TMPDIR folder (the hang guard reads the test streams that appear there), its own
# manifest of calls (joined into the run's in the order of `all` once all ended) and its console output in
# <run>/suite-<suite>.log, printed when every suite ended. No two suites share anything a test writes: the tuwunel
# templates, the server folders under the run folder, ports, the test scratch folders and the notification journal
# are all safe across processes already (a lock, an exclusive create, a retried bind or a folder per process). Every
# suite run prints `test.sh: suite <suite>: W s wall, P s processor (C cores)`, P being the user and system time of the
# suite's whole process tree (bash `times` of the processes it waited for), and every run its own line over the build,
# lint and suites; <run>/suite-times.tsv keeps the figures (suite, wall seconds, processor seconds).
#   locale       the wire-bytes tests under tr_TR, ar_EG and fa_IR (names containing WireBytes)
#   design       the design harness and renders of wave 14 (FabricDesignTests) in process: the scene composes the
#                app role over MemoryHomeserver worlds and in-process peers on one manual clock, so no tuwunel, nio or
#                other process starts; offscreen: no window is shown, nothing reads the screen, nothing asks for a
#                permission and no logged-in GUI session is needed beyond the one every AppKit test uses. Sharded by
#                surface (scripts/design-shards.txt): one call per shard, labelled design-<shard>, the shards' test
#                processes side by side when `direct_apply` holds (one `swift test` call after another otherwise),
#                or the one shard `--shard NAME` names, so the machine queue runs each shard as a job
#                of its own; a caller's --filter without --shard splits the target across processes by test file
#                when direct launches are available. Not part of `all`, since the whole matrix renders for minutes
#                (DESIGN.md 5.1)
#   all          every suite above except design, after `scripts/lint.sh` over the whole tree (every rule but L6
#                and L49 before the build; L6 and L49 on the symbol graphs and modules of the build right after it). `report` is not part of it
#   cost         each test's own duration: the named suite, or every suite of `all` but
#                lint, each run serially; `cost design` measures one shard of the design suite (`--shard NAME`, the
#                scene shard when none is named), the figure DESIGN.md 5.1 asks for; each run serially (`--no-parallel`, so SwiftPM runs one bundle after another and one test at a
#                time). Every test's (every parameterized case's) own duration is checked against its class in
#                scripts/test-classes.txt: over the target it is a slow work item, over the ceiling it also fails the
#                run. Never part of `all`
#
# Outcomes come from Swift Testing's event stream, never from the console: every `swift
# test` call writes <run>/events-<label>.jsonl and an xUnit report, and scripts/test-report.py pairs each test's and
# each case's started and ended events. The run fails on a failed test; on an issue recorded outside any test; on a
# missing stream, a stream without a run or with fewer ended than started events (a crash or a kill); on a call that
# exited non-zero or whose xUnit report names more failures than its stream; and, for `cost` only, on a test (each
# case of a parameterized one) over its class ceiling or that no class row covers. A skipped test is reported as
# "not run", never as passed, and the run fails, naming it, when scripts/expected-skips.txt (one test ID, a tab and the
# reason per line) does not allow it: a test that switches itself off is never a silent pass. The runs that hold the
# bundle checks (`system`, `gui`, `all`, `cost`) first assemble the gui-suite bundle they copy from the run's own
# debug build (scripts/lib/gui-bundle.sh, FABRIC_GUI_BUNDLE). Durations of the ordinary, parallel runs include the time a test waited for the others:
# the report shows them as queue-inclusive and never fails on them, and shows each suite's total beside
# scripts/test-budgets.txt. Reports: build/test-report.md, build/test-work-items.json (slow and unfinished tests) and
# <run>/test-report.json.
#
# The release report (owner decision 18; outside `all`, never gating on a number):
#   report         the report suites (every `*ReportTests` suite of Tests/ that carries `.reportRun`, found in their
#                  files, REPORT_SUITES) in a release build with testing enabled, since their targets are release
#                  targets, in the build folder's report-release subfolder so bench.sh's own release build stays
#                  untouched; with FABRIC_REPORT=1, so they run, and FABRIC_REPORT_DIR naming <run>/report-figures, where
#                  each writes its figures; serially (COST_SERIAL), since a figure read while another suite runs measures
#                  both; their run passes only when its event stream says it ended (scripts/lib/run-ended.py). Then `scripts/bench.sh --report --include <run>/report-figures` with the extra arguments that are
#                  no --filter (`-- --commit-milestone NAME`), which saves the milestone in .build/benchmarks/reports and prints the measured scenarios
#                  beside the report suites' figures. With --opt-in the report suites of the `gui` suite run too
#                  (FABRIC_OPT_IN_SUITE=gui; the owner at the machine). A report suite fails the run only on what it
#                  checks functionally, and bench.sh only on a scenario that failed. Its
#                  `swift test` call is the one that does not run under the hang guard below: a report suite idles
#                  for minutes inside one test (PN-S28's ten-minute idle window) and writes no event stream for the
#                  report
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
#                  arguments after `--` go to lint.sh (`-- --rules L15`). `all` and `lint` are the only runs that
#                  lint: a suite run (a one-test --filter run above all) checks tests, not the sources' rules. There is no `bench` and no `long` suite: the FabricBench
#                  scenarios run in `report`, and asking for either is refused as an unknown suite
#   profile        scripts/profile.sh
#   gui-automation scripts/gui-automation.sh
#   gui-notify     scripts/gui-automation.sh gui-notify
#
# Hang guard: no test has a time limit; every `swift
# test` call of a suite and each unit bundle's call (`run_call`; all but the report call above) runs under a
# no-progress watchdog instead
# (`WATCHDOG`). It fires when no test (no parameterized case) ends for FABRIC_WATCHDOG_SECONDS (300; 900 for the
# design suite, whose renders take minutes), counted from the events the test processes write into their own streams,
# so a long run that keeps finishing tests never trips it and its total time is never limited. When it fires it saves
# those streams into the call's stream (SwiftPM writes the call's stream only when every test process ended), sends
# SIGTERM to swift test and every process under it, SIGKILL to what is left after FABRIC_WATCHDOG_GRACE_SECONDS (10),
# and writes <run>/hang-<label>.json. The harness journals what each test awaits (FabricTestHarness `PendingWaits`) to
# <run>/waits-<label>.jsonl, named in FABRIC_PENDING_WAITS, so the report lists every unfinished test with its pending
# waits as hang work items, and the run fails, unless the test process starved. SIGUSR1 to the watchdog (the parent of `swift test`)
# fires it at once: someone looking at a stuck run ends it with its report, and the runner's own tests fire it the moment their stand-in has written its stream, so they
# wait on no clock. Before that, each test process names its own cause: FABRIC_STALL_STACK_SECONDS, four fifths of
# the interval, is the bound of its in-process stall watch (FabricTestScratchTesting's `StallWatch`), which writes the
# stack of the process's main thread and the tests it started and has not ended into the call's log, and its verdict
# (busy, parked, starved or slow) into <run>/stall-<label>.txt, named in FABRIC_STALL_VERDICT. A call the watchdog
# stopped whose verdict is starved (threads could run and the machine's load reached its processors) is no test
# failure: the runner says "STARVED, NOT A TEST FAILURE", waits until at least 10% of the processor time is idle over
# a 5 s reading, at most FABRIC_STARVED_WAIT_SECONDS (180), and runs the call's unfinished tests once more as <label>-rerun (`starved_rerun`);
# the rerun's verdict is final, and the report judges those tests by it. Busy, parked and slow stay hangs.
#
# Environment overrides: FABRIC_TUWUNEL, FABRIC_PYTHON, FABRIC_KEEP_RUN_DIRS=1, FABRIC_SCRATCH_PATH, FABRIC_TEST_REPORT_DIR,
# FABRIC_WATCHDOG_SECONDS and FABRIC_WATCHDOG_GRACE_SECONDS (whole seconds, the interval at least 1),
# FABRIC_STARVED_WAIT_SECONDS (how long a starved call's rerun waits for free processors at most, whole seconds),
# FABRIC_LSREGISTER (LaunchServices' lsregister, replaced only by the runner's own tests), FABRIC_WATCHDOG_TICKS (the
# watchdog's tick FIFO, set only by the runner's own tests; see `WATCHDOG`), FABRIC_UNIT_BUNDLE_WIDTH (how many unit
# bundles run at once, at least 1; see `unit`), FABRIC_SUITE_WIDTH and FABRIC_SUITE_PROCESS_WIDTH (how many suites of
# `all`, and how many test processes of one other suite's call, run at once, at least 1), FABRIC_TEST_PROCESSES and
# FABRIC_TEST_WIDTH (the machine queue's share for the job: test processes of the whole run at once, and tests at once
# in each; see where the widths are read), FABRIC_TESTING_HELPER
# (SwiftPM's swiftpm-testing-helper, which launches a unit bundle; replaced only by the runner's own tests). Set only by
# the runner's own tests, so none of them waits on a clock or touches the Mac: FABRIC_SLEEP (the program every pause of
# the runner runs, `runner_sleep`), FABRIC_CLOCK (the program every time reading of the runner runs, `runner_clock`),
# FABRIC_IDLE (the program that prints the machine's idle processor share, `machine_idle`), FABRIC_MOUNT and FABRIC_HDIUTIL (the tools that list and detach the volumes a killed
# test left mounted) and FABRIC_DRIVER_TEST_OVERRIDES (a file sourced after scripts/lib/platform-driver.sh that
# replaces the platform driver's tick and process seams with a scripted driver).
# Refused: FABRIC_PROXY_PROFILE. A whole suite never runs under one fault-proxy profile; a test whose behaviour depends
# on a server quirk names its profiles as cases of its own, so a run with the
# variable set is refused before anything starts rather than run under a profile its tests no longer expect.
# Exported to every tool the run starts: SDKROOT, the macOS SDK of the selected developer directory whatever SDKROOT
# the caller had (section 1), and TMPDIR and FABRIC_TEST_SCRATCH_ROOT, both inside a folder
# .build/test-tmp/run-XXXXXXXX of this run, which is deleted when the run ends (lint, swift build, swift test and
# the report never write the per-user temporary folder). Every tool inherits descriptor 9, the run folder's lock, so a
# later run keeps the folder while any of them lives, even after this runner was killed.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TOOLS="$REPO_ROOT/.tools"
SWIFTPM_CACHE="$TOOLS/swiftpm-cache"

fail() { echo "test.sh: $*" >&2; exit 1; }

# Every build this script makes is the tests channel, the default of every build. Only scripts/bundle.sh names
# another channel, through FABRIC_BUILD_CHANNEL and FABRIC_BUILD_BENCHMARKS in the environment of its own `swift build`
# alone; with either set here, the tests would be compiled under a real app's names.
[[ -z "${FABRIC_BUILD_CHANNEL+set}${FABRIC_BUILD_BENCHMARKS+set}" ]] || fail "FABRIC_BUILD_CHANNEL or FABRIC_BUILD_BENCHMARKS is set in the environment; only scripts/bundle.sh sets them, for its own build of a bundle, and a test, check or lint build must be the tests channel: unset them and run again"

# runner_sleep SECONDS: every pause of the runner (the platform driver's ticks, the grace before a kill at the end of
# a run) goes through FABRIC_SLEEP, `/bin/sleep` unless the runner's own tests name a stand-in that records the pause
# and returns at once, so none of them waits on a clock.
runner_sleep() {
    "${FABRIC_SLEEP:-/bin/sleep}" "$1"
}

# runner_clock READING: prints the whole seconds since the runner started, the reading every time the run report
# states (each call's start and length, lint's seconds, the whole run's) is taken from: bash's SECONDS, unless the
# runner's own tests name in FABRIC_CLOCK a stand-in that prints the reading they set for READING (`run start`,
# `run end`, `start LABEL` and `end LABEL` of a call, `lint start` and `lint end`), so a report of calls that ran at
# once is checked without waiting on a clock and whatever order the calls ended in.
runner_clock() {
    if [[ -n "${FABRIC_CLOCK-}" ]]; then "$FABRIC_CLOCK" "$1"; else echo "$SECONDS"; fi
}
RUN_STARTED="$(runner_clock "run start")"

[[ -z "${FABRIC_PROXY_PROFILE+set}" ]] \
    || fail "FABRIC_PROXY_PROFILE is set; whole-suite profile runs no longer exist (profiles are cases of the tests that need them), so unset it"

# Every run runs at Swift Testing's default width unless the machine queue gives it one: FABRIC_TEST_WIDTH, which
# .tools/testq/q sets from the job's share of the Mac's test budget, is how many tests each test process of the run
# runs at once. A width the caller's environment names under Swift Testing's own name (a person's shell, or an outer
# run inherited by a test that starts this runner) never changes it.
unset SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH
if [[ -n "${FABRIC_TEST_WIDTH:-}" ]]; then
    [[ "$FABRIC_TEST_WIDTH" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_TEST_WIDTH must be a whole number, at least 1"
    export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="$FABRIC_TEST_WIDTH"
fi

SUITE="${1:-}"
CHECK_INVENTORY_FIRST="${FABRIC_CHECK_INVENTORY_FIRST:-0}"
unset FABRIC_CHECK_INVENTORY_FIRST
[[ -n "$SUITE" ]] || fail "no suite given; see the header of scripts/test.sh"
shift

COVERAGE=0
OPT_IN=0
PRINT_CALLS=0
PREBUILT=0
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
EXTRA=()
# The suites a `cost` run measures, in order: the one named after `cost`, or every suite of `all` but lint.
COST_SUITES=()
# The design shards `--shard` names (scripts/design-shards.txt), separated by spaces; empty runs every shard.
DESIGN_SHARD=""
# Whether the design run keeps its renders (--keep-renders).
KEEP_RENDERS=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        unit | integration | interop | calls | system | ui | locale | design)
            [[ "$SUITE" == cost && ${#COST_SUITES[@]} -eq 0 ]] || fail "unknown argument $1"
            COST_SUITES=("$1"); shift ;;
        --shard)
            [[ $# -ge 2 ]] || fail "--shard needs a shard name"
            [[ "$2" =~ ^[a-z0-9-]+$ ]] || fail "unknown design shard $2"
            DESIGN_SHARD="${DESIGN_SHARD:+$DESIGN_SHARD }$2"; shift 2 ;;
        --keep-renders) KEEP_RENDERS=1; shift ;;
        --coverage) COVERAGE=1; shift ;;
        --opt-in) OPT_IN=1; shift ;;
        --print-calls) PRINT_CALLS=1; shift ;;
        --prebuilt) PREBUILT=1; shift ;;
        --prebuilt-only) PREBUILT=2; shift ;;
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

# The design suite's shards, `name<TAB>pattern` lines: the pattern selects the shard's suites by their IDs.
DESIGN_SHARDS=()
if [[ "$SUITE" == design || ( "$SUITE" == cost && "${COST_SUITES[*]-}" == design ) ]]; then
    while read -r shard suites rest; do
        [[ -z "$shard" || "$shard" == \#* ]] && continue
        [[ -n "$suites" && -z "$rest" && "$shard" =~ ^[a-z0-9-]+$ && "$suites" =~ ^[A-Za-z0-9,]+$ ]] \
            || fail "scripts/design-shards.txt: a line is \`<shard> <Suite>[,<Suite>...]\`, not: $shard $suites $rest"
        DESIGN_SHARDS+=("$shard"$'\t'"FabricDesignTests\\.(${suites//,/|})(/|$)")
    done < "$SCRIPT_DIR/design-shards.txt"
    [[ ${#DESIGN_SHARDS[@]} -gt 0 ]] || fail "scripts/design-shards.txt names no shard"
    # `cost design` measures one shard: the one --shard names, or the scene shard.
    [[ "$SUITE" == cost && -z "$DESIGN_SHARD" ]] && DESIGN_SHARD=scene
    [[ "$SUITE" == cost && "$DESIGN_SHARD" == *" "* ]] && fail "\`cost design\` measures one shard; --shard names $DESIGN_SHARD"
    for chosen in $DESIGN_SHARD; do
        known=0
        for entry in "${DESIGN_SHARDS[@]}"; do [[ "${entry%%$'\t'*}" == "$chosen" ]] && known=1; done
        [[ $known -eq 1 ]] || fail "unknown design shard $chosen; scripts/design-shards.txt names: $(printf '%s ' "${DESIGN_SHARDS[@]%%$'\t'*}")"
    done
elif [[ -n "$DESIGN_SHARD" ]]; then
    fail "--shard names a shard of the design suite; it is an option of \`design\` and \`cost design\` only"
fi
[[ $KEEP_RENDERS -eq 0 || "$SUITE" == design ]] || fail "--keep-renders is an option of \`design\` only"
if [[ $KEEP_RENDERS -eq 1 && $PRINT_CALLS -eq 0 && -z "${FABRIC_DESIGN_RENDERS:-}" ]]; then
    FABRIC_DESIGN_RENDERS="$REPO_ROOT/.build/design-renders/$(/usr/bin/python3 "$SCRIPT_DIR/design-render-index.py" --run-name "$REPO_ROOT")" \
        || fail "cannot name the renders' folder for the commit"
    mkdir -p "$FABRIC_DESIGN_RENDERS" || fail "cannot create $FABRIC_DESIGN_RENDERS"
    export FABRIC_DESIGN_RENDERS
    echo "test.sh: the design renders go to $FABRIC_DESIGN_RENDERS"
fi

if [[ -n "$SCRATCH_PATH" ]]; then
    case "$SCRATCH_PATH" in /*) ;; *) SCRATCH_PATH="$PWD/$SCRATCH_PATH" ;; esac
    export FABRIC_SCRATCH_PATH="$SCRATCH_PATH"
fi

case "$SUITE" in
    unit | integration | interop | calls | system | ui | locale | design | all | cost | keychain | platform | gui) ;;
    report | lint | profile | gui-automation | gui-notify) ;;
    *) fail "unknown suite $SUITE" ;;
esac

# --print-calls is a dry run: it is refused here, before a dispatch-only subcommand execs its script and before any
# suite that runs more than `swift test` locks, builds or starts anything, so the flag can never start a real run.
if [[ $PRINT_CALLS -eq 1 ]]; then
    case "$SUITE" in
        unit | integration | interop | calls | system | ui | locale | design | all | cost | keychain | gui) ;;
        *) fail "--print-calls prints the swift test calls of a suite; $SUITE selects or starts more than that" ;;
    esac
fi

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

# Set while a `cost` run measures a suite: its calls run serially and are labelled cost-<label>.
COST=0
# The serial flag of `cost` and of `report`, the only runs that measure: in a parallel run a test's duration (and a
# report suite's figure) includes the others'.
COST_SERIAL=(--no-parallel)

# swift_test LABEL ARGS...: one `swift test` run, narrowed by the caller's --filter patterns (`narrow`), writing its
# event stream and xUnit report into the run folder and listing them in STREAMS (`run_call`); a filter that matches
# nothing is announced, not hidden. SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED makes each parameterized case's events
# carry the case's ID, so the report pairs cases that run in parallel (the stream's format is pinned by the recorded
# fixtures in Tests/FabricToolingTests/Fixtures/events). The unit suite's run is one call per bundle instead, when
# `unit_bundles_apply` says so (see the header). With --print-calls it only prints the call's label and its selection
# arguments, tab-separated, and runs nothing (see the header).
swift_test() {
    local label="$1" suite="$1" serial=(); shift
    [[ $COST -eq 1 ]] && label="cost-$label"
    [[ $COST -eq 1 ]] && serial=("${COST_SERIAL[@]}")
    if [[ $PLAN -eq 1 ]]; then
        plan_call "$suite" "$label" "$@"
        return
    fi
    if direct_suite "$suite" && direct_apply; then
        direct_entries "$label" "$(suite_word "$suite")" "$@"
        if [[ $PRINT_CALLS -eq 1 ]]; then
            print_entries
            return 0
        fi
        direct_run "$label"
        return
    fi
    narrow "$@"
    if [[ $PRINT_CALLS -eq 1 ]]; then
        printf '%s' "$label"
        printf '\t%s' ${serial[@]+"${serial[@]}"} ${NARROWED[@]+"${NARROWED[@]}"} ${EXTRA[@]+"${EXTRA[@]}"}
        printf '\n'
        return 0
    fi
    if [[ "$suite" == unit ]] && unit_bundles_apply; then
        unit_bundles_run "$label"
        return
    fi
    # The interval follows the suite the label names (before the cost prefix).
    local interval="$WATCHDOG_SECONDS"
    [[ "$suite" == design || "$suite" == design-* ]] && interval="$DESIGN_WATCHDOG_SECONDS"
    run_call "$label" "$interval" console swift test --skip-build "${SWIFT_FLAGS[@]}" ${serial[@]+"${serial[@]}"} \
        --event-stream-output-path "$FABRIC_RUN_DIR/events-$label.jsonl" --xunit-output "$FABRIC_RUN_DIR/xunit-$label.xml" \
        ${NARROWED[@]+"${NARROWED[@]}"} ${EXTRA[@]+"${EXTRA[@]}"}
}

# run_call LABEL INTERVAL console|bundle COMMAND...: runs COMMAND, one `swift test` call or one bundle's test process,
# in the repository under the no-progress watchdog (INTERVAL seconds, see the header) with its event stream
# <run>/events-LABEL.jsonl, its xUnit report <run>/xunit-LABEL.xml (COMMAND names both), its pending-waits journal and
# its hang report, writes its output to <run>/swift-test-LABEL.log (and to the console for `console`; not for a
# `bundle`, since bundles run at once and their lines would interleave) and lists the call in STREAMS (label, exit
# status, stream, seconds, xUnit report, hang report, and the seconds into the run it started at, so the report counts
# calls that ran at once, a unit run's bundles, once in their suite's total) for the report. Returns the call's exit status. A bundle whose
# selection matched none of its tests exits with Swift Testing's EXIT_NO_TESTS_FOUND (69), which `swift test` does not
# pass on either: with no test started in its stream, that is a call that passed.
run_call() {
    local label="$1" interval="$2" echo="$3" status started ended; shift 3
    started="$(runner_clock "start $label")"
    local log="$FABRIC_RUN_DIR/swift-test-$label.log" stream="$FABRIC_RUN_DIR/events-$label.jsonl"
    local xunit="$FABRIC_RUN_DIR/xunit-$label.xml" waits="$FABRIC_RUN_DIR/waits-$label.jsonl"
    local hang="$FABRIC_RUN_DIR/hang-$label.json" verdict="$FABRIC_RUN_DIR/stall-$label.txt" stall=$((interval - interval / 5))
    [[ $stall -ge 1 ]] || stall=1
    rm -f "$stream" "$waits" "$hang" "$verdict"
    : > "$waits"
    if [[ "$echo" == console ]]; then
        (cd "$REPO_ROOT" && SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1 FABRIC_PENDING_WAITS="$waits" FABRIC_STALL_STACK_SECONDS="$stall" \
            FABRIC_STALL_VERDICT="$verdict" \
            perl -e "$WATCHDOG" "$interval" "$WATCHDOG_GRACE_SECONDS" "$TMPDIR" "$stream" "$hang" -- "$@") 2>&1 | tee "$log"
        status="${PIPESTATUS[0]}"
    else
        (cd "$REPO_ROOT" && SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1 FABRIC_PENDING_WAITS="$waits" FABRIC_STALL_STACK_SECONDS="$stall" \
            FABRIC_STALL_VERDICT="$verdict" \
            perl -e "$WATCHDOG" "$interval" "$WATCHDOG_GRACE_SECONDS" "$TMPDIR" "$stream" "$hang" -- "$@") > "$log" 2>&1
        status=$?
        if [[ "$status" -eq 69 ]] && ! grep -qs '"kind":"testStarted"' "$stream"; then
            status=0
        fi
    fi
    ended="$(runner_clock "end $label")"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$status" "$stream" "$((ended - started))" "$xunit" "$hang" \
        "$((started - RUN_STARTED))" >> "$STREAMS"
    if grep -q "No matching test cases were run" "$log"; then
        echo "test.sh: NOTICE suite $label matched no tests" >&2
    fi
    if [[ -s "$hang" && "$(head -n 1 "$verdict" 2>/dev/null)" == starved ]]; then
        if [[ -z "${STARVED_RERUN-}" ]]; then
            starved_rerun "$label" "$interval" "$echo" "$@"
            return
        fi
        "$FABRIC_PYTHON" -I "$SCRIPT_DIR/lib/starved-rerun.py" mark "$hang" "$verdict" ""
        echo "test.sh: STARVED again: $label, the one rerun, stopped while the Mac still had no processor to give it; its unfinished tests are not judged and the run fails" >&2
    fi
    return "$status"
}

# starved_rerun LABEL INTERVAL console|bundle COMMAND...: the call LABEL, which the watchdog stopped while its test
# process starved (the stall watch's verdict, <run>/stall-LABEL.txt: threads could run and the machine's load reached
# its processors, so no test of it failed), runs once more: only its unfinished tests (started and cut off, or never
# started), as the call LABEL-rerun, once processors are free (`wait_for_processors`). The rerun's verdict is final: a rerun that
# starves again is not run a third time, and fails the run. The watchdog's file of LABEL records the rerun
# (scripts/lib/starved-rerun.py), so the report judges LABEL's unfinished tests by the rerun and not as hangs. Returns
# the rerun's exit status.
starved_rerun() {
    local label="$1" interval="$2" echo="$3"; shift 3
    local hang="$FABRIC_RUN_DIR/hang-$label.json" verdict="$FABRIC_RUN_DIR/stall-$label.txt" rerun="$label-rerun"
    local filters=() filter args=() previous="" line
    while IFS= read -r filter; do
        filters+=("$filter")
    done < <("$FABRIC_PYTHON" -I "$SCRIPT_DIR/lib/starved-rerun.py" filters "$FABRIC_RUN_DIR/events-$label.jsonl")
    line="$(sed -n 2p "$verdict")"
    line="${line#test process stall: }"
    if [[ ${#filters[@]} -eq 0 ]]; then
        "$FABRIC_PYTHON" -I "$SCRIPT_DIR/lib/starved-rerun.py" mark "$hang" "$verdict" ""
        echo "test.sh: STARVED, NOT A TEST FAILURE: $label stopped while the Mac had no processor to give it ($line), and its stream names no unfinished test to run again" >&2
        return 1
    fi
    echo "test.sh: STARVED, NOT A TEST FAILURE: $label stopped while the Mac had no processor to give it ($line); its ${#filters[@]} unfinished tests run again once, as $rerun, once processors are free" >&2
    # The command without its selection (--filter and --skip), the unfinished tests selected instead, and the rerun's
    # own stream and xUnit report.
    local argument
    for argument; do
        case "$previous" in
            --filter | --skip) previous=""; continue ;;
            --event-stream-output-path) args+=("$FABRIC_RUN_DIR/events-$rerun.jsonl"); previous=""; continue ;;
            --xunit-output) args+=("$FABRIC_RUN_DIR/xunit-$rerun.xml"); previous=""; continue ;;
        esac
        previous="$argument"
        case "$argument" in
            --filter | --skip | --filter=* | --skip=*) ;;
            --event-stream-output-path)
                for filter in "${filters[@]}"; do args+=(--filter "$filter"); done
                args+=("$argument") ;;
            *) args+=("$argument") ;;
        esac
    done
    wait_for_processors
    "$FABRIC_PYTHON" -I "$SCRIPT_DIR/lib/starved-rerun.py" mark "$hang" "$verdict" "$rerun"
    STARVED_RERUN=1 run_call "$rerun" "$interval" "$echo" "${args[@]}"
}

# machine_idle: prints the share of the machine's processor time that was idle over the next 5 s, in percent (the
# host's processor tick counters, scripts/lib/starved-rerun.py), unless the runner's own tests name in FABRIC_IDLE a
# stand-in that prints it at once, so none of them reads the Mac or waits.
machine_idle() {
    if [[ -n "${FABRIC_IDLE-}" ]]; then
        "$FABRIC_IDLE"
        return
    fi
    "$FABRIC_PYTHON" -I "$SCRIPT_DIR/lib/starved-rerun.py" idle 5
}

# wait_for_processors: returns once at least 10% of the machine's processor time was idle over a 5 s reading
# (`machine_idle`), reading again and again, or once FABRIC_STARVED_WAIT_SECONDS (180 unless set) of readings passed,
# saying which. Not the load average: on this Mac it counts the background tier's runnable threads, which never compete
# for a processor, and stays above the processors (2026-11-13).
wait_for_processors() {
    local waited=0 idle bound="${FABRIC_STARVED_WAIT_SECONDS:-180}"
    while :; do
        idle="$(machine_idle)"
        waited=$((waited + 5))
        if awk -v idle="$idle" 'BEGIN { exit !(idle >= 10) }'; then
            echo "test.sh: the processors were $idle% idle after $waited s; running the starved tests again" >&2
            return
        fi
        if [[ $waited -ge $bound ]]; then
            echo "test.sh: the processors were still only $idle% idle after $waited s; running the starved tests again anyway" >&2
            return
        fi
    done
}

# swift_test_shard SHARD PATTERN: one shard of the design suite, labelled design-<shard> (its watchdog interval is the
# design suite's, read from the label's first word).
swift_test_shard() {
    swift_test "design-$1" --filter "$2"
}

# design_shard_chosen SHARD: whether the run takes SHARD: every shard when --shard named none.
design_shard_chosen() {
    [[ -z "$DESIGN_SHARD" || " $DESIGN_SHARD " == *" $1 "* ]]
}

# design_suite: an explicit shard or the named design shards, or a file-based process split of the target when
# the caller passes a filter without a shard.
design_suite() {
    if [[ ${#USER_FILTERS[@]} -gt 0 && -z "$DESIGN_SHARD" ]]; then
        run_suite design
    else
        run_suite design-shards
    fi
}

# unit_bundles_apply: whether this `unit` call runs one test process per bundle (see `unit` in the header): not at
# width 1, not with --coverage, not in `cost` (it measures a test's own duration, so bundles one after another), and
# only when `helper_arguments` can spell every extra argument for the testing helper.
unit_bundles_apply() {
    direct_apply
}

# helper_arguments: sets HELPER_ARGUMENTS to the extra arguments (EXTRA, the caller's filters taken out) as
# swiftpm-testing-helper takes them, or returns 1 when one of them has no spelling here. `swift test` checks its own
# options and translates some for the helper, while the helper ignores an argument it does not know: given `swift
# test`'s `--maximum-repetitions N`, a bundle repeated its tests until one failed, without end (its spelling is
# `--repetitions`, a prototype on Swift 6.4 showed). So a bundle gets only `--repeat-until` and `--skip` as they are
# and `--maximum-repetitions` as `--repetitions` (each also in its `--option=value` form); any other extra argument
# keeps `unit` one `swift test` call, which checks it. No run of the runner repeats a test by itself: the repetition
# options are there for a person diagnosing a suspected flake (`scripts/test.sh unit -- --filter X --repeat-until fail
# --maximum-repetitions N`), which nothing requires.
helper_arguments() {
    local arguments=(${EXTRA[@]+"${EXTRA[@]}"}) index=0 option
    HELPER_ARGUMENTS=()
    while [[ $index -lt ${#arguments[@]} ]]; do
        option="${arguments[$index]}"
        case "$option" in
            --repeat-until | --skip | --maximum-repetitions)
                [[ $((index + 1)) -lt ${#arguments[@]} ]] || return 1
                [[ "$option" == --maximum-repetitions ]] && option=--repetitions
                HELPER_ARGUMENTS+=("$option" "${arguments[$((index + 1))]}")
                index=$((index + 2)) ;;
            --repeat-until=* | --skip=*)
                HELPER_ARGUMENTS+=("$option"); index=$((index + 1)) ;;
            --maximum-repetitions=*)
                HELPER_ARGUMENTS+=(--repetitions "${option#--maximum-repetitions=}"); index=$((index + 1)) ;;
            *) return 1 ;;
        esac
    done
}

# unit_targets: sets UNIT_TARGETS to the unit test targets: every test target of Package.swift (scripts/test-targets.py,
# from its cached dump of the manifest) but NON_UNIT_BUNDLES, and of those only the ones the caller's --filter names
# when every filter names a target (`user_targets`); sets ALL_TEST_TARGETS to every test target. Fails, saying why,
# when the manifest's test targets cannot be read.
unit_targets() {
    local listing name
    UNIT_TARGETS=() ALL_TEST_TARGETS=()
    listing="$("$FABRIC_PYTHON" -I "$SCRIPT_DIR/test-targets.py" --repo "$REPO_ROOT")" \
        || { echo "test.sh: cannot read the package's test targets (scripts/test-targets.py)" >&2; return 1; }
    while IFS= read -r name; do
        [[ -n "$name" ]] && ALL_TEST_TARGETS+=("$name")
    done <<< "$listing"
    [[ ${#ALL_TEST_TARGETS[@]} -gt 0 ]] || { echo "test.sh: Package.swift names no test target" >&2; return 1; }
    user_targets "${ALL_TEST_TARGETS[@]}"
    for name in "${ALL_TEST_TARGETS[@]}"; do
        case " ${NON_UNIT_BUNDLES[*]} " in *" $name "*) continue ;; esac
        [[ ${#USER_TARGETS[@]} -eq 0 ]] || case " ${USER_TARGETS[*]} " in *" $name "*) ;; *) continue ;; esac
        UNIT_TARGETS+=("$name")
    done
}

# user_targets KNOWN...: sets USER_TARGETS to the test targets the caller's --filter patterns name when every one of
# them names one of KNOWN (the pattern is the target's name, or starts with it, after an optional `^`, followed by `.`
# or `\.`, as a test's ID starts with its module), and empties it otherwise: a pattern such as `SyncEngineYieldTests`
# names a suite, not a target. A run narrowed that way launches only those targets' bundles and builds only them (see
# the header); a pattern that names no target narrows every bundle of the suite instead.
user_targets() {
    local pattern target='^\^?([A-Za-z][A-Za-z0-9_]*)(\\?\.|$)'
    USER_TARGETS=()
    for pattern in ${USER_FILTERS[@]+"${USER_FILTERS[@]}"}; do
        if [[ "$pattern" =~ $target ]] && case " $* " in *" ${BASH_REMATCH[1]} "*) true ;; *) false ;; esac; then
            case " ${USER_TARGETS[*]-} " in *" ${BASH_REMATCH[1]} "*) ;; *) USER_TARGETS+=("${BASH_REMATCH[1]}") ;; esac
        else
            USER_TARGETS=()
            return 0
        fi
    done
}

# unit_bundles: sets UNIT_BUNDLES to the bundles of UNIT_TARGETS (`unit_targets`) in launch order: those of
# UNIT_LONG_BUNDLES first, in its order, then the others by name. Only the package's current test targets run, as with
# `swift test`: a bundle that the build folder (BIN_PATH) still holds for a removed or renamed target, or from a build
# of another branch, is left out and named, since it would run old tests against this tree. Fails, saying why, when
# the manifest's test targets cannot be read or a selected unit target has no bundle in the build folder (its tests
# would silently not run); a target the caller's filter leaves out needs none.
unit_bundles() {
    local path name all=() long stale=() missing=()
    UNIT_BUNDLES=()
    unit_targets || return 1
    for path in "$BIN_PATH"/*.xctest; do
        [[ -d "$path" ]] || continue
        name="${path##*/}"; name="${name%.xctest}"
        case " ${ALL_TEST_TARGETS[*]} " in *" $name "*) ;; *) stale+=("$name") ;; esac
    done
    [[ ${#stale[@]} -eq 0 ]] \
        || echo "test.sh: NOTICE unit leaves out bundles of no test target of Package.swift: ${stale[*]}" >&2
    for name in ${UNIT_TARGETS[@]+"${UNIT_TARGETS[@]}"}; do
        if [[ -d "$BIN_PATH/$name.xctest" ]]; then all+=("$name"); else missing+=("$name"); fi
    done
    [[ ${#missing[@]} -eq 0 ]] \
        || { echo "test.sh: unit test targets without a bundle in $BIN_PATH: ${missing[*]}" >&2; return 1; }
    for long in "${UNIT_LONG_BUNDLES[@]}"; do
        case " ${all[*]-} " in *" $long "*) UNIT_BUNDLES+=("$long") ;; esac
    done
    for name in ${all[@]+"${all[@]}"}; do
        case " ${UNIT_LONG_BUNDLES[*]} " in *" $name "*) ;; *) UNIT_BUNDLES+=("$name") ;; esac
    done
}

# testing_helper_setup: sets TESTING_HELPER and HELPER_ENVIRONMENT, what `swift test` launches a Swift Testing bundle
# with (seen in a prototype on Swift 6.4): SwiftPM's swiftpm-testing-helper beside the toolchain's `swift` (or
# FABRIC_TESTING_HELPER), with the testing frameworks of the macOS platform of the run's SDK (SDKROOT, see section 1)
# and the build's products on the dynamic loader's paths. They go through /usr/bin/env in the command, since the
# protected perl of the watchdog would drop DYLD_* variables from its own environment. Fails, saying why, when they
# cannot be found.
testing_helper_setup() {
    local swift platform sdk
    if [[ -n "${FABRIC_TESTING_HELPER:-}" ]]; then
        TESTING_HELPER="$FABRIC_TESTING_HELPER"
    else
        swift="$(xcrun --find swift 2>/dev/null)" || { echo "test.sh: xcrun cannot find swift" >&2; return 1; }
        TESTING_HELPER="$(dirname "$swift")/../libexec/swift/pm/swiftpm-testing-helper"
    fi
    [[ -x "$TESTING_HELPER" ]] || { echo "test.sh: no swiftpm-testing-helper at $TESTING_HELPER" >&2; return 1; }
    platform="$(xcrun --sdk "$SDKROOT" --show-sdk-platform-path 2>/dev/null)" \
        || { echo "test.sh: xcrun names no platform for the SDK $SDKROOT" >&2; return 1; }
    HELPER_ENVIRONMENT=(
        "DYLD_FRAMEWORK_PATH=$platform/Developer/Library/Frameworks:$platform/Developer/Library/PrivateFrameworks"
        "DYLD_LIBRARY_PATH=$BIN_PATH:$platform/Developer/usr/lib" "SDKROOT=$SDKROOT"
    )
}

# unit_bundles_run LABEL: the unit suite as one test process per bundle (see `unit` in the header), through
# `bundle_pool_run` at FABRIC_UNIT_BUNDLE_WIDTH, each bundle's call `run_call LABEL-<Bundle>` of the helper with the
# suite's selection (NARROWED, set by `swift_test`) and the extra arguments in the helper's spelling (HELPER_ARGUMENTS,
# set by `unit_bundles_apply`). Fails when a bundle failed or never started, or none was found.
unit_bundles_run() {
    local label="$1" bundle
    unit_bundles || return 1
    [[ ${#UNIT_BUNDLES[@]} -gt 0 ]] || { echo "test.sh: $label: no unit test bundle in $BIN_PATH" >&2; return 1; }
    testing_helper_setup || return 1
    POOL_NAMES=() POOL_LABELS=() POOL_BUNDLES=() POOL_ARGS=()
    for bundle in "${UNIT_BUNDLES[@]}"; do
        POOL_NAMES+=("$bundle")
        POOL_LABELS+=("$label-$bundle")
        POOL_BUNDLES+=("$bundle")
        POOL_ARGS+=("$(joined ${NARROWED[@]+"${NARROWED[@]}"})")
    done
    bundle_pool_run "$label" "$UNIT_BUNDLE_WIDTH" bundle bundles
}

# joined ARGS...: prints ARGS joined by the unit separator (0x1F), the form a pool entry keeps its arguments in, since
# bash 3.2 has no array of arrays; `split_joined` takes them apart again. No argument holds that byte.
joined() {
    local IFS=$'\x1f'
    printf '%s' "$*"
}

# split_joined TEXT: sets SPLIT to the arguments `joined` made TEXT of.
split_joined() {
    SPLIT=()
    [[ -n "$1" ]] || return 0
    local IFS=$'\x1f'
    read -r -a SPLIT <<< "$1"
}

# pool_run LABEL WIDTH SINGULAR PLURAL STARTER: runs `STARTER <index>` for every entry of POOL_NAMES, each in a child
# of its own and in one of the numbered places 0 to WIDTH-1 (no more places than entries, so filling the FIFO takes a
# few bytes), so at most WIDTH run at once. A FIFO holds the number of every free place. The runner reads one and prints
# `test.sh: LABEL: <name> takes place N` before it starts the child; when STARTER returned, the child prints
# `test.sh: LABEL: <name> gives back place N` and only then writes N back. So the runner waits on the children
# themselves and never on a clock, the take and give-back lines come out in causal order (a place is given back before
# it is taken again), and a person reading a stuck run sees which entries hold the places. While children run the
# runner holds only the FIFO's read end and each running child a write end of its own. STARTER runs in a subshell with
# that end closed permanently. A redirection on the function call itself makes Bash save a copy for restoration,
# which a descendant shell can inherit and keep even after the child dies. With only the place holders writing, the
# read finds EOF when they all die without returning a place and names the entries it never started. Sets POOL_STARTED
# to the indexes it started and POOL_FAILED to the names whose STARTER failed; fails when one failed or never started.
pool_run() {
    local label="$1" width="$2" singular="$3" plural="$4" starter="$5" index pids=() status=0 place fill count ended name
    local places="$RUN_TMP/places-$label" names=("${POOL_NAMES[@]}")
    POOL_STARTED=() POOL_FAILED=()
    rm -f "$places"
    mkfifo "$places" || { echo "test.sh: cannot make $places" >&2; return 1; }
    # The read and write opening (6) lets the read end (7) open at once; the runner keeps no write end after the fill.
    exec 6<>"$places" 7<"$places" || { rm -f "$places"; echo "test.sh: cannot open $places" >&2; return 1; }
    count=$((width < ${#POOL_NAMES[@]} ? width : ${#POOL_NAMES[@]}))
    for ((fill = 0; fill < count; fill++)); do echo "$fill" >&6; done
    exec 6>&-
    echo "test.sh: $label: ${#POOL_NAMES[@]} $plural, at most $width at a time" >&2
    for index in "${!POOL_NAMES[@]}"; do
        place=""
        if ! read -r -u 7 place; then
            echo "test.sh: $label: every running $singular ended without giving its place back; not started: ${POOL_NAMES[*]:index}" >&2
            status=1
            break
        fi
        name="${POOL_NAMES[$index]}"
        echo "test.sh: $label: $name takes place $place" >&2
        # The child's own write end, opened by name while the runner holds the read end, so it opens at once. The
        # child keeps the entry's name, since STARTER may run a pool of its own, which sets POOL_NAMES anew.
        exec 6>"$places"
        (
            ( "$starter" "$index" ) 6>&-
            ended=$?
            echo "test.sh: $label: $name exited $ended" >&2
            echo "test.sh: $label: $name gives back place $place" >&2
            echo "$place" >&6
            exit "$ended"
        ) 7<&- &
        pids+=($!)
        POOL_STARTED+=("$index")
        exec 6>&-
    done
    rm -f "$places"
    for index in "${!pids[@]}"; do
        wait "${pids[$index]}" || { status=1; POOL_FAILED+=("${names[${POOL_STARTED[$index]}]}"); }
    done
    # The read end closes only now: a child that gave its place back after the last start must not write to a FIFO
    # without a reader.
    exec 7<&-
    return $status
}

# bundle_start INDEX: one pool entry's test process (POOL_LABELS, POOL_BUNDLES and POOL_ARGS at INDEX), launched
# through the testing helper (`testing_helper_setup`) with the entry's selection and HELPER_ARGUMENTS as
# `run_call <label>`, which lists the call in a manifest of its own, so no two processes append to STREAMS at once.
bundle_start() {
    local call="${POOL_LABELS[$1]}" bundle="${POOL_BUNDLES[$1]}" executable interval="$WATCHDOG_SECONDS"
    split_joined "${POOL_ARGS[$1]}"
    executable="$BIN_PATH/$bundle.xctest/Contents/MacOS/$bundle"
    [[ "$call" == design || "$call" == design-* ]] && interval="$DESIGN_WATCHDOG_SECONDS"
    STREAMS="$FABRIC_RUN_DIR/streams-$call.tsv"
    run_call "$call" "$interval" bundle /usr/bin/env "${HELPER_ENVIRONMENT[@]}" "$TESTING_HELPER" \
        --test-bundle-path "$executable" ${SPLIT[@]+"${SPLIT[@]}"} ${HELPER_ARGUMENTS[@]+"${HELPER_ARGUMENTS[@]}"} \
        --event-stream-output-path "$FABRIC_RUN_DIR/events-$call.jsonl" --xunit-output "$FABRIC_RUN_DIR/xunit-$call.xml" \
        "$executable" --testing-library swift-testing
}

# bundle_pool_run LABEL WIDTH SINGULAR PLURAL: the test processes of POOL_NAMES (with POOL_LABELS, POOL_BUNDLES and
# POOL_ARGS) through `pool_run` and `bundle_start`; then joins their manifests to STREAMS in launch order, merges the
# started processes' logs, in launch order, into <run>/swift-test-LABEL.log (unless one process is LABEL's own call,
# whose log that already is), prints it and names each failed process; fails when one failed or never started.
bundle_pool_run() {
    local label="$1" index call status=0 own=no tested=no at_once width
    # With the machine queue's share (FABRIC_TEST_WIDTH), a pool that runs fewer processes at once than it may gives
    # the rest of its share to the width of those it runs: the pool's places times FABRIC_TEST_WIDTH, divided by the
    # processes it actually runs at once (the system suite's one process gets the whole share, not one place of it).
    if [[ -n "${FABRIC_TEST_WIDTH:-}" ]]; then
        at_once=${#POOL_NAMES[@]}; [[ $at_once -le $2 ]] || at_once=$2; [[ $at_once -ge 1 ]] || at_once=1
        width=$(($2 * FABRIC_TEST_WIDTH / at_once)); [[ $width -ge $FABRIC_TEST_WIDTH ]] || width=$FABRIC_TEST_WIDTH
        export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="$width"
    fi
    pool_run "$label" "$2" "$3" "$4" bundle_start || status=1
    [[ -z "${FABRIC_TEST_WIDTH:-}" ]] || export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="$FABRIC_TEST_WIDTH"
    for index in ${POOL_STARTED[@]+"${POOL_STARTED[@]}"}; do
        call="${POOL_LABELS[$index]}"
        [[ "$call" == "$label" ]] && own=yes
        cat "$FABRIC_RUN_DIR/streams-$call.tsv" >> "$STREAMS" 2>/dev/null \
            || { echo "test.sh: $label: ${POOL_NAMES[$index]} listed no call" >&2; status=1; }
        rm -f "$FABRIC_RUN_DIR/streams-$call.tsv"
        grep -qs '"kind":"testStarted"' "$FABRIC_RUN_DIR/events-$call.jsonl" && tested=yes
    done
    if [[ "$own" == no ]]; then
        for index in ${POOL_STARTED[@]+"${POOL_STARTED[@]}"}; do
            echo "== ${POOL_LABELS[$index]}"
            cat "$FABRIC_RUN_DIR/swift-test-${POOL_LABELS[$index]}.log" 2>/dev/null
        done > "$FABRIC_RUN_DIR/swift-test-$label.log"
    fi
    cat "$FABRIC_RUN_DIR/swift-test-$label.log"
    # A filter that matches nothing is announced, as for one `swift test` call: no process's stream started a test.
    [[ "$tested" == yes ]] || echo "test.sh: NOTICE suite $label matched no tests" >&2
    [[ ${#POOL_FAILED[@]} -eq 0 ]] || echo "test.sh: $label: failed $4: ${POOL_FAILED[*]}" >&2
    return $status
}

# direct_suite SUITE: whether SUITE's calls launch their own test processes when `direct_apply` holds (see the header;
# `unit` has `unit_bundles_apply`, the opt-in suites stay `swift test` calls).
direct_suite() {
    case "$1" in
        integration | interop | calls | system | ui | locale-* | design | design-* | unit-inventory | ui-inventory) return 0 ;;
    esac
    return 1
}

# direct_apply: whether this run's suite calls launch their test processes themselves (see the header): the conditions
# of `unit`'s bundles, which a `swift test` call needs for a test's own duration or SwiftPM's merged coverage.
# An admission lane with one reserved place can still launch its prebuilt bundles directly.
direct_apply() {
    [[ $COVERAGE -eq 0 && $COST -eq 0 ]] &&
        [[ "$UNIT_BUNDLE_WIDTH" -gt 1 || ( -n "$PROOF_PROCESS_LIMIT" && $PREBUILT -eq 2 ) ]] && helper_arguments
}

# suite_word SUITE: prints the word every test of SUITE's pattern has in its ID when the pattern names no target
# (SUITE_WORDS in the header), nothing when SUITE has none.
suite_word() {
    case "$1" in
        calls) echo CallsTests ;;
        locale-*) echo WireBytes ;;
    esac
}

# word_bundles WORD: sets WORD_BUNDLES to the test targets (Tests/Fabric*Tests, the folder of each test target but the
# opt-in platform checks) that can hold a test whose ID holds WORD: a Swift file named for it, or a type or function
# declared with it in its name. An empty WORD names every one.
word_bundles() {
    local word="$1" folder
    WORD_BUNDLES=()
    for folder in "$REPO_ROOT"/Tests/Fabric*Tests; do
        [[ -d "$folder" ]] || continue
        if [[ -z "$word" ]] || find "$folder" -name "*$word*.swift" | grep -q . \
            || grep -rqsE --include='*.swift' "(struct|class|enum|actor|extension|func)[[:space:]]+[A-Za-z0-9_]*$word" "$folder"; then
            WORD_BUNDLES+=("${folder##*/}")
        fi
    done
}

# split_count TARGET: prints how many processes SPLIT_BUNDLES gives TARGET, 1 for a target it does not list.
split_count() {
    local entry
    for entry in "${SPLIT_BUNDLES[@]}"; do
        [[ "${entry%%:*}" == "$1" ]] && { echo "${entry#*:}"; return; }
    done
    echo 1
}

# split_patterns TARGET COUNT: sets SPLIT_PATTERNS to the --filter patterns of every process of TARGET's split but the
# last (see the header): the target's Swift files (Tests/TARGET, by file name) dealt to COUNT processes, the file with
# the most `@Test`s first (ties by name), each to the process holding the fewest so far (ties to the first); a file
# without one goes to the last process, which also gets every test a pattern misses. A process dealt no file gets no
# pattern, so a target of fewer files than COUNT runs in fewer processes. The design file that sets the running
# theme gets the first process to itself.
split_patterns() {
    local pattern
    SPLIT_PATTERNS=()
    while IFS= read -r pattern; do
        [[ -n "$pattern" ]] && SPLIT_PATTERNS+=("$pattern")
    done < <(find "$REPO_ROOT/Tests/$1" -name '*.swift' -type f 2>/dev/null | LC_ALL=C sort | perl -e '
        my ($target, $count) = @ARGV;
        my %tests;
        while (my $path = <STDIN>) {
            chomp $path;
            my ($name) = $path =~ m{([^/]+)\.swift$} or next;
            open(my $fh, "<", $path) or next;
            local $/;
            my $text = <$fh> // "";
            close($fh);
            my $found = () = $text =~ /\@Test\b/g;
            $tests{$name} += $found;
        }
        if ($target eq "FabricDesignTests" && delete $tests{"ThemeWindowRenders"}) {
            print "^\Q$target\E\\..*/ThemeWindowRenders\\.swift:[0-9]+:[0-9]+\$\n";
            --$count;
        }
        my @files = sort { $tests{$b} <=> $tests{$a} || $a cmp $b } grep { $tests{$_} > 0 } keys %tests;
        my @load = (0) x $count;
        my @dealt = map { [] } 1 .. $count;
        for my $file (@files) {
            my $least = 0;
            for my $process (1 .. $count - 1) { $least = $process if $load[$process] < $load[$least]; }
            $load[$least] += $tests{$file};
            push @{ $dealt[$least] }, $file;
        }
        for my $process (0 .. $count - 2) {
            my @names = sort @{ $dealt[$process] } or next;
            print "^\Q$target\E\\..*/(?:", join("|", map { quotemeta } @names), ")\\.swift:[0-9]+:[0-9]+\$\n";
        }' "$1" "$2")
}

# direct_entries LABEL WORD ARGS...: sets ENTRY_LABELS, ENTRY_NAMES, ENTRY_BUNDLES and ENTRY_ARGS to the test
# processes of the suite call LABEL whose own selection is ARGS (see the header): one per bundle a --filter of ARGS
# names, with those of its filters and the rest of ARGS (a split bundle's processes each with its own pattern instead,
# the last with the bundle's name and a --skip of every other pattern), or, for a pattern that names no target, one per
# bundle of WORD (`word_bundles`) with the whole of ARGS; each selection narrowed by the caller's --filter (`narrow`)
# and kept `joined`.
direct_entries() {
    local label="$1" word="$2" own=() rest=() pattern bundle bundles=() wordy=0 count number filters selection=() patterns=()
    local target='^(Fabric[A-Za-z]+Tests)(\\\.|$)' processes=() index
    shift 2
    ENTRY_LABELS=() ENTRY_NAMES=() ENTRY_BUNDLES=() ENTRY_ARGS=()
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == --filter && $# -ge 2 ]]; then own+=("$2"); shift 2; else rest+=("$1"); shift; fi
    done
    for pattern in ${own[@]+"${own[@]}"}; do
        if [[ "$pattern" =~ $target ]]; then
            case " ${bundles[*]-} " in *" ${BASH_REMATCH[1]} "*) ;; *) bundles+=("${BASH_REMATCH[1]}") ;; esac
        else
            wordy=1
        fi
    done
    if [[ $wordy -eq 1 ]]; then
        word_bundles "$word"
        for bundle in ${WORD_BUNDLES[@]+"${WORD_BUNDLES[@]}"}; do
            case " ${bundles[*]-} " in *" $bundle "*) ;; *) bundles+=("$bundle") ;; esac
        done
    fi
    # A caller's --filter that names targets leaves the suite's other bundles out (`user_targets`); the targets are the
    # folders of Tests/ and the suite's own bundles.
    local known=() folder
    for folder in "$REPO_ROOT"/Tests/*/; do [[ -d "$folder" ]] && { folder="${folder%/}"; known+=("${folder##*/}"); }; done
    user_targets ${known[@]+"${known[@]}"} ${bundles[@]+"${bundles[@]}"}
    if [[ ${#USER_TARGETS[@]} -gt 0 ]]; then
        local kept=()
        for bundle in ${bundles[@]+"${bundles[@]}"}; do
            case " ${USER_TARGETS[*]} " in *" $bundle "*) kept+=("$bundle") ;; esac
        done
        bundles=(${kept[@]+"${kept[@]}"})
    fi
    # Each process as `<bundle><TAB><n or empty><TAB><joined selection>`, its label settled once the count is known.
    for bundle in ${bundles[@]+"${bundles[@]}"}; do
        count=1
        case " ${own[*]-} " in *" $bundle "*) count="$(split_count "$bundle")" ;; esac
        if [[ $wordy -eq 1 ]]; then
            filters=(${own[@]+"${own[@]}"})
        else
            filters=()
            for pattern in "${own[@]}"; do
                [[ "$pattern" =~ $target && "${BASH_REMATCH[1]}" == "$bundle" ]] && filters+=("$pattern")
            done
        fi
        patterns=()
        [[ "$count" -gt 1 ]] && { split_patterns "$bundle" "$count"; patterns=(${SPLIT_PATTERNS[@]+"${SPLIT_PATTERNS[@]}"}); }
        if [[ ${#patterns[@]} -eq 0 ]]; then
            selection=()
            for pattern in ${filters[@]+"${filters[@]}"}; do selection+=(--filter "$pattern"); done
            narrow ${selection[@]+"${selection[@]}"} ${rest[@]+"${rest[@]}"}
            processes+=("$bundle"$'\t\t'"$(joined ${NARROWED[@]+"${NARROWED[@]}"})")
            continue
        fi
        number=0
        for pattern in "${patterns[@]}"; do
            number=$((number + 1))
            narrow --filter "$pattern" ${rest[@]+"${rest[@]}"}
            processes+=("$bundle"$'\t'"$number"$'\t'"$(joined ${NARROWED[@]+"${NARROWED[@]}"})")
        done
        selection=()
        for pattern in ${filters[@]+"${filters[@]}"}; do selection+=(--filter "$pattern"); done
        for pattern in "${patterns[@]}"; do selection+=(--skip "$pattern"); done
        narrow ${selection[@]+"${selection[@]}"} ${rest[@]+"${rest[@]}"}
        processes+=("$bundle"$'\t'"$((number + 1))"$'\t'"$(joined ${NARROWED[@]+"${NARROWED[@]}"})")
    done
    for index in ${processes[@]+"${!processes[@]}"}; do
        bundle="${processes[$index]%%$'\t'*}"
        number="${processes[$index]#*$'\t'}"; number="${number%%$'\t'*}"
        ENTRY_BUNDLES+=("$bundle")
        ENTRY_ARGS+=("${processes[$index]#*$'\t'*$'\t'}")
        if [[ ${#processes[@]} -eq 1 ]]; then
            ENTRY_LABELS+=("$label"); ENTRY_NAMES+=("$bundle")
        else
            ENTRY_LABELS+=("$label-$bundle${number:+-$number}"); ENTRY_NAMES+=("$bundle${number:+-$number}")
        fi
    done
}

# plan_call SUITE LABEL ARGS...: what one call of a planned run (PLAN, see `plan_build`) needs built: the bundles of a
# call that launches its own test processes (`direct_entries`; `unit_targets` for unit) and the executables their tests
# start (RUNTIME_EXECUTABLES), added to PLANNED_TARGETS; a `swift test` call needs every bundle (PLAN_FULL).
plan_call() {
    local suite="$1" label="$2" target entry; shift 2
    if [[ "$suite" == unit ]] && unit_bundles_apply; then
        unit_targets || return 1
        PLANNED_TARGETS+=(${UNIT_TARGETS[@]+"${UNIT_TARGETS[@]}"})
    elif direct_suite "$suite" && direct_apply; then
        direct_entries "$label" "$(suite_word "$suite")" "$@"
        PLANNED_TARGETS+=(${ENTRY_BUNDLES[@]+"${ENTRY_BUNDLES[@]}"})
    else
        PLAN_FULL=1
        return 0
    fi
    for target in ${PLANNED_TARGETS[@]+"${PLANNED_TARGETS[@]}"}; do
        for entry in "${RUNTIME_EXECUTABLES[@]}"; do
            [[ "${entry%%:*}" == "$target" ]] && PLANNED_TARGETS+=(${entry#*:})
        done
    done
    return 0
}

# plan_build: sets BUILD_TARGETS to the targets this run builds, one `swift build --target` each, or leaves it empty
# for the whole package (`swift build --build-tests`; see the header). Only a run of one suite that launches its own
# test processes is planned: the suite is walked once with PLAN set, which runs nothing and only collects its calls'
# targets (`plan_call`). `all`, `cost`, `report` and the opt-in suites build everything.
plan_build() {
    local target
    BUILD_TARGETS=() PLANNED_TARGETS=() PLAN_FULL=0
    case "$SUITE" in
        unit | integration | interop | calls | system | ui | locale) PLAN=1; run_suite "$SUITE" || PLAN_FULL=1; PLAN=0 ;;
        design) PLAN=1; design_suite || PLAN_FULL=1; PLAN=0 ;;
        *) return 0 ;;
    esac
    [[ $PLAN_FULL -eq 0 ]] || return 0
    for target in ${PLANNED_TARGETS[@]+"${PLANNED_TARGETS[@]}"}; do
        case " ${BUILD_TARGETS[*]-} " in *" $target "*) ;; *) BUILD_TARGETS+=("$target") ;; esac
    done
    # A run that launches nothing still needs one target built, for the build folder's path.
    [[ ${#BUILD_TARGETS[@]} -gt 0 ]] || BUILD_TARGETS=(FabricCoreTests)
}

# print_entries: prints each test process of ENTRY_* as --print-calls does a call (see the header): its label, then its
# selection and the extra arguments, separated by tabs.
print_entries() {
    local index
    for index in ${ENTRY_LABELS[@]+"${!ENTRY_LABELS[@]}"}; do
        split_joined "${ENTRY_ARGS[$index]}"
        printf '%s' "${ENTRY_LABELS[$index]}"
        printf '\t%s' ${SPLIT[@]+"${SPLIT[@]}"} ${EXTRA[@]+"${EXTRA[@]}"}
        printf '\n'
    done
}

# direct_run LABEL: runs the test processes of ENTRY_* (`direct_entries`, or the design shards collected by
# `run_suite design-shards`) through `bundle_pool_run` at FABRIC_SUITE_PROCESS_WIDTH; fails, naming them, when a
# bundle they need is not in the build folder.
direct_run() {
    local label="$1" bundle missing=()
    for bundle in ${ENTRY_BUNDLES[@]+"${ENTRY_BUNDLES[@]}"}; do
        [[ -d "$BIN_PATH/$bundle.xctest" ]] || case " ${missing[*]-} " in *" $bundle "*) ;; *) missing+=("$bundle") ;; esac
    done
    [[ ${#missing[@]} -eq 0 ]] || { echo "test.sh: $label: test targets without a bundle in $BIN_PATH: ${missing[*]}" >&2; return 1; }
    if [[ ${#ENTRY_LABELS[@]} -eq 0 ]]; then
        echo "test.sh: NOTICE suite $label matched no tests (no test target holds one)" >&2
        return 0
    fi
    testing_helper_setup || return 1
    POOL_NAMES=("${ENTRY_NAMES[@]}") POOL_LABELS=("${ENTRY_LABELS[@]}") POOL_BUNDLES=("${ENTRY_BUNDLES[@]}")
    POOL_ARGS=("${ENTRY_ARGS[@]}")
    bundle_pool_run "$label" "$SUITE_PROCESS_WIDTH" "test process" "test processes"
}

# The calls suite's selector, anchored the same way: suites whose type name ends in `CallsTests`
# (`AiortcMediaCallsTests`). A bare `Calls` also caught every test whose name or file held the word
# (`firstFrameMakesZeroRequestsAndZeroDecryptCalls`, `twoLogCallsOfTheSameTextCountTwice`), so `unit` left them out and
# `calls` ran them, and ran a system test (`endedOrExpiredCallsNeverRing`) a second time.
CALLS_SUITES='CallsTests(/|$)'

# Everything `unit` leaves to another suite: the six integration-style targets (design's and the capability tests
# among them), the app role's tests that `ui` runs with them, the opt-in suites that are selected by name (an opt-in
# test in a library test target must not run without the owner present) and the suites that run on their own
# (CALLS_SUITES, WireBytes) so no test runs twice. The report suites need no skip: they run only with FABRIC_REPORT=1 (`.reportRun`), which only `report`
# sets.
UNIT_SKIPS=(
    --skip FabricIntegrationTests --skip FabricCapabilityTests --skip FabricInteropTests --skip FabricSystemTests --skip FabricUITests
    --skip FabricDesignTests --skip FabricAppRoleTests --skip Keychain --skip FabricPlatformChecks --skip Gui --skip "$CALLS_SUITES" --skip WireBytes
)

# The test bundles `unit` never launches (see the header): the targets another suite runs whole, the six that
# `run_suite` names with --filter and the opt-in platform checks. Every other bundle of the build is a unit bundle.
NON_UNIT_BUNDLES=(
    FabricIntegrationTests FabricCapabilityTests FabricInteropTests FabricSystemTests FabricUITests FabricAppRoleTests FabricDesignTests
    FabricPlatformChecks
)
# The executables a test target's tests start, `<Target>:<Executable>[ <Executable>...]` (FabricHost through
# `HostExecutable` and FABRIC_HOST_BIN, the app from beside it, the bridge the relay tests find beside their bundle, the
# app the platform checks start from the build's products): a planned build (`plan_build`) builds them with the
# target, which does not depend on them. scripts/test-target.sh keeps the same table; FabricToolingTests checks both
# against the targets' sources.
RUNTIME_EXECUTABLES=(
    "FabricSystemTests:FabricHost Fabric" "FabricInteropTests:FabricHost" "FabricCapabilityTests:FabricHost" "FabricMCPRelayTests:FabricMCPBridge"
    "FabricPlatformChecks:Fabric"
)
# Set while `plan_build` walks a suite: `swift_test` collects targets instead of running anything.
PLAN=0
# The unit bundles launched before the others, longest first by their measured times (Search, Runtime, Sync, Notify,
# Tooling held 84% of the serial unit time), so the longest bundle never starts last and the suite ends
# about when its longest bundle does. An order only: a name that no bundle has is passed over.
UNIT_LONG_BUNDLES=(FabricSearchTests FabricRuntimeTests FabricSyncTests FabricNotifyTests FabricToolingTests)
# How many test processes the whole run may have at once (FABRIC_TEST_PROCESSES, set by the machine queue from the
# job's share of the Mac's test budget, so that processes times FABRIC_TEST_WIDTH stays within it; 2026-11-17: with only
# the width bounded, one design run still had 16 test processes at once). When set, it is the default of
# FABRIC_UNIT_BUNDLE_WIDTH (at least 2: a width of 1 makes `unit` one `swift test` call) and of
# FABRIC_SUITE_PROCESS_WIDTH, and `all` divides it among the suites it runs side by side; a width set by name is kept.
JOB_PROCESSES="${FABRIC_TEST_PROCESSES:-}"
[[ -z "$JOB_PROCESSES" || "$JOB_PROCESSES" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_TEST_PROCESSES must be a whole number, at least 1"
UNIT_BUNDLE_WIDTH="${FABRIC_UNIT_BUNDLE_WIDTH:-4}"
[[ "$UNIT_BUNDLE_WIDTH" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_UNIT_BUNDLE_WIDTH must be a whole number, at least 1"
# How many suites of `all` run at once (see the header): every one of them unless FABRIC_SUITE_WIDTH says fewer.
SUITE_WIDTH="${FABRIC_SUITE_WIDTH:-7}"
[[ "$SUITE_WIDTH" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_SUITE_WIDTH must be a whole number, at least 1"
# How many test processes of one call of another suite run at once (see the header): one per processor.
SUITE_PROCESS_WIDTH="${FABRIC_SUITE_PROCESS_WIDTH:-$(sysctl -n hw.ncpu 2>/dev/null || echo 8)}"
[[ "$SUITE_PROCESS_WIDTH" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_SUITE_PROCESS_WIDTH must be a whole number, at least 1"
if [[ -n "$JOB_PROCESSES" ]]; then
    per_suite=$JOB_PROCESSES
    if [[ "$SUITE" == all ]]; then
        [[ -n "${FABRIC_SUITE_WIDTH:-}" || $SUITE_WIDTH -le $JOB_PROCESSES ]] || SUITE_WIDTH=$JOB_PROCESSES
        per_suite=$((JOB_PROCESSES / SUITE_WIDTH)); [[ $per_suite -ge 1 ]] || per_suite=1
    fi
    [[ -n "${FABRIC_UNIT_BUNDLE_WIDTH:-}" ]] || UNIT_BUNDLE_WIDTH=$((per_suite < 2 ? 2 : per_suite))
    [[ -n "${FABRIC_SUITE_PROCESS_WIDTH:-}" ]] || SUITE_PROCESS_WIDTH=$per_suite
fi
# Admission reserves places across its selected lanes. The limiter can grant
# fewer places to this job, and neither explicit width can widen the reservation.
PROOF_PROCESS_LIMIT="${FABRIC_TEST_PROCESS_LIMIT:-}"
unset FABRIC_TEST_PROCESS_LIMIT
if [[ -n "$PROOF_PROCESS_LIMIT" ]]; then
    [[ "$PROOF_PROCESS_LIMIT" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_TEST_PROCESS_LIMIT must be a whole number, at least 1"
    if [[ -n "$JOB_PROCESSES" && "$JOB_PROCESSES" -lt "$PROOF_PROCESS_LIMIT" ]]; then
        PROOF_PROCESS_LIMIT="$JOB_PROCESSES"
    fi
    [[ "$UNIT_BUNDLE_WIDTH" -le "$PROOF_PROCESS_LIMIT" ]] || UNIT_BUNDLE_WIDTH="$PROOF_PROCESS_LIMIT"
    [[ "$SUITE_PROCESS_WIDTH" -le "$PROOF_PROCESS_LIMIT" ]] || SUITE_PROCESS_WIDTH="$PROOF_PROCESS_LIMIT"
fi
# The bundles split across several processes, `<Target>:<processes>` (see the header): the interface targets, whose
# tests are nearly all @MainActor (FabricUITests 174 of 204 files, FabricAppRoleTests 170 of 197, FabricCapabilityTests
# 55 of 65). FabricAppRoleTests gets more processes than FabricUITests for fewer tests: its composition tests take
# longer each (in a full run its six processes of about 165 tests all took about 290 s, the UI ones 15 to 284 s).
# The unfiltered design suite uses the named shards in scripts/design-shards.txt. Filtered design uses this
# split by file, including the last process that carries any test the file patterns missed.
SPLIT_BUNDLES=(FabricUITests:8 FabricAppRoleTests:10 FabricCapabilityTests:3 FabricDesignTests:8)

# report_suite_filters: sets REPORT_FILTERS to one --filter per report suite (see `report` in the header): every
# `<Name>ReportTests.swift` under Tests/ (fixtures aside) that carries the `.reportRun` trait in code (a comment that
# names it is no trait), as
# `^<Module>\.<Name>ReportTests(/|$)`, the module being the test target's folder (lint L20 names a report suite's file
# after it). A suite merely named for an abuse report or a test report (`WhoIsReportTests`) carries no such trait and
# stays in its own suite.
report_suite_filters() {
    local file relative module name
    REPORT_FILTERS=()
    while IFS= read -r file; do
        relative="${file#$REPO_ROOT/Tests/}"
        module="${relative%%/*}"
        [[ "$module" == Platform ]] && module=FabricPlatformChecks
        name="${file##*/}"
        REPORT_FILTERS+=(--filter "^$module\\.${name%.swift}(/|\$)")
    done < <(find "$REPO_ROOT/Tests" -name '*ReportTests.swift' -not -path '*/Fixtures/*' -type f -exec grep -lE '^[[:space:]]*([^/[:space:]].*)?\.reportRun([^A-Za-z0-9_]|$)' {} + 2>/dev/null | LC_ALL=C sort)
}

run_suite() {
    case "$1" in
        unit) swift_test unit "${UNIT_SKIPS[@]}" ;;
        integration) swift_test integration --filter FabricIntegrationTests --filter FabricCapabilityTests ;;
        interop) swift_test interop --filter FabricInteropTests --skip "$CALLS_SUITES" ;;
        calls) swift_test calls --filter "$CALLS_SUITES" ;;
        system) swift_test system --filter FabricSystemTests ;;
        ui) swift_test ui --filter FabricUITests --filter FabricAppRoleTests ;;
        design) swift_test design --filter FabricDesignTests ;;
        design-shards)
            # The sharded design run (see the header): one call per shard, or the one --shard names; when the shards
            # launch their own test processes, all of them in one pool, side by side.
            local entry status=0 labels=() names=() bundles=() arguments=()
            if [[ $PRINT_CALLS -eq 0 && $PLAN -eq 0 ]] && direct_apply; then
                for entry in "${DESIGN_SHARDS[@]}"; do
                    design_shard_chosen "${entry%%$'\t'*}" || continue
                    direct_entries "design-${entry%%$'\t'*}" "" --filter "${entry#*$'\t'}"
                    labels+=(${ENTRY_LABELS[@]+"${ENTRY_LABELS[@]}"})
                    names+=(${ENTRY_LABELS[@]+"${ENTRY_LABELS[@]#design-}"})
                    bundles+=(${ENTRY_BUNDLES[@]+"${ENTRY_BUNDLES[@]}"})
                    arguments+=(${ENTRY_ARGS[@]+"${ENTRY_ARGS[@]}"})
                done
                ENTRY_LABELS=(${labels[@]+"${labels[@]}"}) ENTRY_NAMES=(${names[@]+"${names[@]}"})
                ENTRY_BUNDLES=(${bundles[@]+"${bundles[@]}"}) ENTRY_ARGS=(${arguments[@]+"${arguments[@]}"})
                direct_run design
                return
            fi
            for entry in "${DESIGN_SHARDS[@]}"; do
                design_shard_chosen "${entry%%$'\t'*}" || continue
                swift_test_shard "${entry%%$'\t'*}" "${entry#*$'\t'}" || status=1
            done
            return $status ;;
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
        report)
            [[ -x "$SCRIPT_DIR/bench.sh" ]] || { echo "test.sh: scripts/bench.sh is not present" >&2; return 1; }
            local status=0 log="$FABRIC_RUN_DIR/swift-test-report.log" figures="$FABRIC_RUN_DIR/report-figures" bin
            report_suite_filters
            [[ ${#REPORT_FILTERS[@]} -gt 0 ]] || { echo "test.sh: no report suite (.reportRun) under Tests/" >&2; return 1; }
            mkdir -p "$figures" || return 1
            narrow "${REPORT_FILTERS[@]}"
            if (cd "$REPO_ROOT" && swift build --build-tests "${REPORT_FLAGS[@]}") \
                && bin="$(cd "$REPO_ROOT" && swift build "${REPORT_FLAGS[@]}" --show-bin-path)"; then
                (cd "$REPO_ROOT" && FABRIC_REPORT=1 FABRIC_REPORT_DIR="$figures" FABRIC_HOST_BIN="$bin/FabricHost" \
                    swift test --skip-build "${REPORT_FLAGS[@]}" "${COST_SERIAL[@]}" "${NARROWED[@]}" \
                    --event-stream-output-path "$FABRIC_RUN_DIR/events-report.jsonl") 2>&1 | tee "$log"
                if [[ "${PIPESTATUS[0]}" -ne 0 ]]; then
                    status=1
                elif ! ended="$(/usr/bin/python3 -I "$SCRIPT_DIR/lib/run-ended.py" "$FABRIC_RUN_DIR/events-report.jsonl")"; then
                    # A test process that exits 0 partway through the run (scripts/lib/run-ended.py) is no pass.
                    echo "test.sh: report: $ended" >&2
                    status=1
                fi
                grep -q "No matching test cases were run" "$log" && echo "test.sh: NOTICE suite report matched no tests" >&2
            else
                echo "test.sh: the release build of the report suites failed" >&2
                status=1
            fi
            "$SCRIPT_DIR/bench.sh" --report --include "$figures" ${EXTRA[@]+"${EXTRA[@]}"} || status=1
            return $status ;;
    esac
}

# processor_snapshot NAME: writes bash's `times` (the user and system time of the shell and of every process it waited
# for, theirs included) into the run's temporary folder as NAME. Called directly, never inside a command substitution,
# whose subshell starts again at zero.
processor_snapshot() {
    times > "$RUN_TMP/times-$1"
}

# processor_seconds NAME [EARLIER]: prints the processor seconds of snapshot NAME, user and system summed, less those of
# snapshot EARLIER when given.
processor_seconds() {
    LC_ALL=C awk -v later="$RUN_TMP/times-$1" '
        { for (i = 1; i <= NF; i++) { split($i, part, "m"); sub(/s$/, "", part[2]); total[FILENAME] += part[1] * 60 + part[2] } }
        END { printf "%.1f\n", total[later] - (ARGC > 2 ? total[ARGV[1]] : 0) }' ${2:+"$RUN_TMP/times-$2"} "$RUN_TMP/times-$1"
}

# timing_line WHAT WALL PROCESSOR: prints `test.sh: WHAT: WALL s wall, PROCESSOR s processor (C cores)`, C being the
# processor seconds per wall second, the cores the work kept busy on average (`-` for a wall time of 0).
timing_line() {
    LC_ALL=C awk -v what="$1" -v wall="$2" -v used="$3" 'BEGIN {
        printf "test.sh: %s: %d s wall, %.1f s processor (%s cores)\n", what, wall, used, (wall > 0 ? sprintf("%.1f", used / wall) : "-") }' >&2
}

# suite_timed SUITE: runs SUITE (`design_suite` for design, `run_suite` otherwise) and prints its wall seconds and the
# processor seconds of its whole process tree (see the header), which it also adds to <run>/suite-times.tsv.
suite_timed() {
    local suite="$1" status started wall used
    started="$(runner_clock "suite start $suite")"
    processor_snapshot "suite-$suite-start"
    if [[ "$suite" == design ]]; then design_suite; else run_suite "$suite"; fi
    status=$?
    processor_snapshot "suite-$suite-end"
    wall=$(($(runner_clock "suite end $suite") - started))
    used="$(processor_seconds "suite-$suite-end" "suite-$suite-start")"
    printf '%s\t%s\t%s\n' "$suite" "$wall" "$used" >> "$FABRIC_RUN_DIR/suite-times.tsv"
    timing_line "suite $suite" "$wall" "$used"
    return $status
}

# suite_start INDEX: one suite of a side-by-side `all` (POOL_NAMES at INDEX, see the header), with its own manifest of
# calls, its own TMPDIR folder and its output in <run>/suite-<suite>.log; prints its timing line when it ended.
suite_start() {
    local suite="${POOL_NAMES[$1]}" status
    STREAMS="$FABRIC_RUN_DIR/streams-suite-$suite.tsv"
    TMPDIR="$RUN_TMP/tmp/$suite"
    export TMPDIR
    mkdir -p "$TMPDIR" || { echo "test.sh: cannot create $TMPDIR" >&2; return 1; }
    suite_timed "$suite" > "$FABRIC_RUN_DIR/suite-$suite.log" 2>&1
    status=$?
    grep "^test.sh: suite $suite: " "$FABRIC_RUN_DIR/suite-$suite.log" >&2
    return $status
}

# run_suites SUITE...: the suites of `all` (see the header): side by side through `pool_run` when they launch their own
# test processes, then each suite's calls joined to STREAMS and its output printed, in the order given; one after
# another otherwise. Names each failed suite; fails when one failed.
run_suites() {
    local suite status=0 started
    if [[ "$SUITE_WIDTH" -eq 1 ]] || ! direct_apply; then
        for suite in "$@"; do
            suite_timed "$suite" || { echo "test.sh: suite $suite failed" >&2; status=1; }
        done
        return $status
    fi
    started="$(runner_clock "suites start")"
    processor_snapshot suites-start
    POOL_NAMES=("$@")
    pool_run all "$SUITE_WIDTH" suite suites suite_start || status=1
    processor_snapshot suites-end
    for suite in "$@"; do
        cat "$FABRIC_RUN_DIR/streams-suite-$suite.tsv" >> "$STREAMS" 2>/dev/null
        rm -f "$FABRIC_RUN_DIR/streams-suite-$suite.tsv"
        echo "== suite $suite"
        cat "$FABRIC_RUN_DIR/suite-$suite.log" 2>/dev/null
    done
    for suite in ${POOL_FAILED[@]+"${POOL_FAILED[@]}"}; do echo "test.sh: suite $suite failed" >&2; done
    timing_line "suites side by side" "$(($(runner_clock "suites end") - started))" "$(processor_seconds suites-end suites-start)"
    return $status
}

# --print-calls (see the header): every `swift test` call of the run, printed by `swift_test`, then the end of the
# run; nothing before this point writes a file, takes a lock or starts a tool.
if [[ $PRINT_CALLS -eq 1 ]]; then
    case "$SUITE" in
        all) for suite in unit integration interop calls system ui locale; do run_suite "$suite"; done ;;
        cost)
            [[ ${#COST_SUITES[@]} -gt 0 ]] || COST_SUITES=(unit integration interop calls system ui locale)
            COST=1
            for suite in "${COST_SUITES[@]}"; do
                if [[ "$suite" == design ]]; then design_suite; else run_suite "$suite"; fi
            done ;;
        design) design_suite ;;
        *) run_suite "$SUITE" ;;
    esac
    exit 0
fi

# 0. Temporary files of the run stay in the repository. SwiftPM creates TemporaryDirectory.* folders in $TMPDIR on
# every call (even a `swift test` that matches nothing), and the per-user temporary folder is never emptied, so
# TMPDIR points into a folder of this run under .build/test-tmp, and the scratch facility of the tests
# (FabricTestScratch, lint L16) roots its process folders there too. The folder goes when the run ends, and the
# folder of a run that was killed goes when a later run starts.
#
# Whether a run folder is still in use is decided by locks, never by the runner's pid: a runner killed with
# SIGKILL leaves its `swift build`, `swift test`, test bundle or bench.sh children running with TMPDIR in its folder, and a pid
# can be reused. The runner opens run.lock in its folder on descriptor 9 and flocks it; every process it starts
# inherits that descriptor, and with it the lock, so the lock is held for as long as any of them lives. A folder
# is deleted only when its run.lock and every process lock of its test-scratch folder (each held by a live test
# process) can be taken. Sweeping and creating happen under .build/test-tmp/.runs.lock (descriptor 8,
# released once this run's folder is locked), so a sweep never sees a folder whose run.lock is not locked yet.
TEST_TMP_ROOT="$REPO_ROOT/.build/test-tmp"
# The tools that list and detach mounted volumes; the runner's own tests name stand-ins (FABRIC_MOUNT, FABRIC_HDIUTIL)
# that list a fake mount and record the detach, so no test attaches a real disk image.
MOUNT_TOOL="${FABRIC_MOUNT:-/sbin/mount}"
HDIUTIL_TOOL="${FABRIC_HDIUTIL:-/usr/bin/hdiutil}"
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

# 1. Preflight: a missing tool fails the run with its name, never a silent skip. Lint runs only for `all` and `lint`:
# it checks source files over the whole tree, so a suite run (a one-test --filter run above all) never waits for it.
FABRIC_TUWUNEL="${FABRIC_TUWUNEL:-$TOOLS/bin/tuwunel}"
FABRIC_PYTHON="${FABRIC_PYTHON:-$TOOLS/venv/bin/python}"

# The run builds and tests against the macOS SDK of the selected developer directory (`xcode-select -p`), the one
# `swift build` uses when nothing names one, and exports it as SDKROOT for everything it starts. An inherited SDKROOT
# is not used: /usr/bin/python3 and the other Command Line Tools shims export the Command Line Tools' SDK, which can be
# newer than the selected Xcode's, and xcrun names no platform for it; and without any SDKROOT xcrun's own default can
# be that same SDK. Either left the unit suite unable to find the testing frameworks of its bundles.
SDKROOT="$(env -u SDKROOT xcrun --sdk macosx --show-sdk-path 2>/dev/null)" && [[ -d "$SDKROOT" ]] \
    || fail "xcrun names no macOS SDK of the selected developer directory ($(xcode-select -p 2>/dev/null))"
export SDKROOT

for tool in swift git jq curl shasum unzip awk sed find; do
    command -v "$tool" >/dev/null 2>&1 || fail "required tool $tool is missing from PATH"
done
"$FABRIC_TUWUNEL" --version >/dev/null 2>&1 || fail "tuwunel is missing or does not run: $FABRIC_TUWUNEL"
[[ -x "$FABRIC_PYTHON" ]] || fail "python is missing: $FABRIC_PYTHON"
for module in nio vodozemac aiortc av aiohttp jsonschema yaml; do
    "$FABRIC_PYTHON" -c "import $module" >/dev/null 2>&1 || fail "python module $module is missing in $FABRIC_PYTHON"
done
# Agent access is tested with the official MCP Python SDK at its pinned version and against the pinned schemas of
# the three revisions Fabric serves (AA 17); scripts/mcp-spec.py fetches a missing schema and checks
# every file's SHA-256.
MCP_SDK_VERSION="$("$FABRIC_PYTHON" -c 'import importlib.metadata as m; print(m.version("mcp"))' 2>/dev/null)"
[[ "$MCP_SDK_VERSION" == 2.3.0 ]] \
    || fail "the MCP Python SDK in $FABRIC_PYTHON is ${MCP_SDK_VERSION:-missing}, not the pinned mcp 2.3.0"
"$FABRIC_PYTHON" -I "$SCRIPT_DIR/mcp-spec.py" "$TOOLS/mcp-spec" || fail "the pinned MCP schemas are not available in $TOOLS/mcp-spec"
"$SCRIPT_DIR/fetch-webrtc.sh" || fail "WebRTC is not available"

# A run that lints and then builds lints in two halves: every rule but L6 and L49 before the build (seconds, so a finding
# stops the run before minutes of compiling), and L6 and L49 right after the build, on the symbol graphs that build wrote
# LINT_AFTER_BUILD says the second half is due.
LINT_AFTER_BUILD=0
LINT_SECONDS=""

case "$SUITE" in
    all)
        lint_started="$(runner_clock "lint start")"
        "$SCRIPT_DIR/lint.sh" --skip-rules L6,L49 || fail "lint failed"
        LINT_SECONDS=$(($(runner_clock "lint end") - lint_started))
        LINT_AFTER_BUILD=1 ;;
    lint)
        "$SCRIPT_DIR/lint.sh" ${EXTRA[@]+"${EXTRA[@]}"} || fail "lint failed"
        exit 0 ;;
esac

# 2. Environment of the run.
RUN_ROOT="$TOOLS/run"
FABRIC_RUN_DIR="$RUN_ROOT/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$FABRIC_RUN_DIR"
export FABRIC_REPO_ROOT="$REPO_ROOT" FABRIC_TUWUNEL FABRIC_PYTHON FABRIC_RUN_DIR

# The platform suite's lock, LaunchServices sweep and interface driver (PN 4.2), counted in driver ticks; the runner's
# own tests replace its process seams with a scripted driver (FABRIC_DRIVER_TEST_OVERRIDES, see the library).
# shellcheck source=lib/platform-driver.sh
source "$SCRIPT_DIR/lib/platform-driver.sh" || fail "cannot read scripts/lib/platform-driver.sh"
if [[ -n "${FABRIC_DRIVER_TEST_OVERRIDES:-}" ]]; then
    # shellcheck disable=SC1090
    source "$FABRIC_DRIVER_TEST_OVERRIDES" || fail "cannot read the driver overrides $FABRIC_DRIVER_TEST_OVERRIDES"
fi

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
        runner_sleep 2
        for pid in $pids; do kill -KILL "$pid" 2>/dev/null || true; done
    fi
    if [[ "$SUITE" == platform ]]; then
        scratch_sweep_run || status=1
    fi
    # The bundle checks' agent jobs a stopped test left loaded (scripts/lib/gui-bundle.sh).
    if declare -F gui_bundle_jobs_sweep >/dev/null; then
        gui_bundle_jobs_sweep "$RUN_TMP"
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

# Agent access's generated indexes follow their files before anything is built (agent access 5.8, 17.5): the
# production catalog's from the tool files and the generic tests' from the scenario files, so a tool or scenario file
# added without regenerating is in the build that tests it; lint L38 compares the checked-in indexes. A repository
# without a generator (the runner's own throwaway repositories) has nothing to regenerate.
for generator in generate-catalog-index.sh generate-tool-case-index.sh; do
    [[ -f "$SCRIPT_DIR/$generator" ]] || continue
    /bin/bash "$SCRIPT_DIR/$generator" || fail "scripts/$generator failed"
done

# `report` alone needs only its release build (`run_suite report`), so it skips the debug one.
# --prebuilt: the record of scripts/prebuild.sh, read after the generators above (a generator that changed a file
# makes the tree differ from the recorded one, so the run builds).
PREBUILT_BUNDLE=""
USE_PREBUILT=0
if [[ $PREBUILT -ge 1 && "$SUITE" != report ]]; then
    # shellcheck source=lib/prebuilt.sh
    source "$SCRIPT_DIR/lib/prebuilt.sh" || fail "cannot read scripts/lib/prebuilt.sh"
    if [[ $COVERAGE -eq 1 ]]; then
        [[ $PREBUILT -eq 1 ]] || fail "--prebuilt-only: a coverage run builds with other flags"
        echo "test.sh: --prebuilt: a coverage run builds with other flags; building" >&2
    elif PREBUILT_BUNDLE="$(prebuilt_holds "$SCRATCH_PATH")"; then
        USE_PREBUILT=1
        echo "test.sh: --prebuilt: the recorded whole-package build of this tree holds; building nothing" >&2
    else
        [[ $PREBUILT -eq 1 ]] || fail "--prebuilt-only: the record does not hold ($PREBUILT_BUNDLE); nothing built or run"
        echo "test.sh: --prebuilt: the record does not hold ($PREBUILT_BUNDLE); building" >&2
        PREBUILT_BUNDLE=""
    fi
fi

if [[ "$SUITE" != report ]]; then
    plan_build || fail "cannot plan the build"
    if [[ $USE_PREBUILT -eq 1 ]]; then
        :
    elif [[ ${#BUILD_TARGETS[@]} -eq 0 ]]; then
        (cd "$REPO_ROOT" && swift build --build-tests "${SWIFT_FLAGS[@]}") || fail "swift build failed"
    else
        echo "test.sh: building only ${BUILD_TARGETS[*]}" >&2
        for target in "${BUILD_TARGETS[@]}"; do
            (cd "$REPO_ROOT" && swift build --target "$target" "${SWIFT_FLAGS[@]}") || fail "swift build --target $target failed"
        done
    fi
    BIN_PATH="$(cd "$REPO_ROOT" && swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"
    export FABRIC_HOST_BIN="$BIN_PATH/FabricHost"
    # The gui-suite bundle the bundle checks of FabricSystemTests copy (scripts/lib/gui-bundle.sh): assembled once from
    # this run's debug build, before any test process starts, for the runs that hold those checks.
    case "$SUITE" in
        system | gui | all | cost)
            # shellcheck source=lib/gui-bundle.sh
            source "$SCRIPT_DIR/lib/gui-bundle.sh" || fail "cannot read scripts/lib/gui-bundle.sh"
            # The recorded bundle when --prebuilt holds: each bundle check clones it into its own folder (`cp -c`), so
            # the suites of one check share it as one suite's checks share the bundle assembled here.
            if [[ -n "$PREBUILT_BUNDLE" ]]; then
                FABRIC_GUI_BUNDLE="$PREBUILT_BUNDLE"
            else
                bundle_options=()
                [[ $USE_PREBUILT -eq 0 ]] || bundle_options=(--skip-build)
                FABRIC_GUI_BUNDLE="$(gui_bundle_assemble "$SCRATCH_PATH" "$RUN_TMP/gui-bundle" debug \
                    ${bundle_options[@]+"${bundle_options[@]}"})" \
                    || fail "assembling the gui-suite bundle the bundle checks copy failed"
            fi
            export FABRIC_GUI_BUNDLE ;;
    esac
fi

# The second half of the run's lint (see section 1): L6 and L49 on the symbol graphs the build above just wrote (L49
# also compiles against that build's modules).
if [[ $LINT_AFTER_BUILD -eq 1 ]]; then
    lint_started="$(runner_clock "lint start")"
    "$SCRIPT_DIR/lint.sh" --rules L6,L49 --symbol-graphs "$SYMBOL_GRAPHS" || fail "lint failed (L6, L49)"
    LINT_SECONDS=$((${LINT_SECONDS:-0} + $(runner_clock "lint end") - lint_started))
fi

# The report suites' build: release, as the figures of a release report are, with testing enabled because some test
# targets use `@testable import`; in a folder of its own, so the flag never invalidates bench.sh's release build.
REPORT_SCRATCH="${SCRATCH_PATH:-$REPO_ROOT/.build}/report-release"
REPORT_FLAGS=(--cache-path "$SWIFTPM_CACHE")
case "$(xcode-select -p 2>/dev/null)" in
    */CommandLineTools*) REPORT_FLAGS+=(-Xswiftc -load-plugin-library -Xswiftc "$FABRIC_TESTING_MACROS") ;;
esac
REPORT_FLAGS+=(-c release -Xswiftc -enable-testing --scratch-path "$REPORT_SCRATCH")

case "$SUITE" in
    keychain | platform | gui) export FABRIC_OPT_IN_SUITE="$SUITE" ;;
    # The gui suite's report suites run in a report run only with --opt-in (see the header).
    report) [[ $OPT_IN -eq 1 ]] && export FABRIC_OPT_IN_SUITE=gui ;;
esac

# The run's `swift test` calls, one line each (label, exit status, event stream, seconds, xUnit report, hang report,
# start), which
# scripts/test-report.py judges when the suites are done (`report_run`).
STREAMS="$FABRIC_RUN_DIR/streams.tsv"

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
# The design suite (FabricDesignTests, outside `all`, never gating) renders for minutes inside one test, so
# its interval is fifteen minutes unless FABRIC_WATCHDOG_SECONDS names one: about twice the longest design test
# measured (503 s), and half the machine queue's 1800 s limit for a `test`-class job, so a filtered design run that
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

# report_run MODE: judges every call in STREAMS with scripts/test-report.py (`run` for the ordinary suites, `cost`
# for a cost run) and writes build/test-report.md, build/test-work-items.json and <run>/test-report.json; fails when
# the report finds a reason to fail the run (see the header) or cannot judge it. FABRIC_TEST_REPORT_DIR names another
# folder for the first two, so suites run side by side in one checkout each keep their own report.
report_run() {
    local reports="${FABRIC_TEST_REPORT_DIR:-$REPO_ROOT/build}"
    mkdir -p "$reports" || return 1
    local timing=(--run-seconds "$(($(runner_clock "run end") - RUN_STARTED))")
    [[ -n "$LINT_SECONDS" ]] && timing+=(--lint-seconds "$LINT_SECONDS")
    "$FABRIC_PYTHON" -I "$SCRIPT_DIR/test-report.py" --mode "$1" --manifest "$STREAMS" \
        --classes "$SCRIPT_DIR/test-classes.txt" --budgets "$SCRIPT_DIR/test-budgets.txt" \
        --json "$FABRIC_RUN_DIR/test-report.json" --markdown "$reports/test-report.md" \
        --work-items "$reports/test-work-items.json" --expected-skips "$SCRIPT_DIR/expected-skips.txt" "${timing[@]}"
}

# The admission check runs these inventory suites before the rest of their usual suite. Keep their events in the
# same report and skip them in the remaining processes. Exit 65 tells the check to stop at a failed inventory.
check_inventory() {
    local label="$1-inventory" entry pattern
    local -a entries filters=() skips=()
    case "$1" in
        unit) entries=(FabricToolingTests.RunnerSuiteSelectionTests FabricToolingTests.AcceptanceRowRulesTests FabricSyncTests.StatementPlanTests) ;;
        ui) entries=(FabricUITests.FirstClickInventoryTests FabricAppRoleTests.LaunchPathTests) ;;
        design) entries=(FabricDesignTests.RenderMatrixTests) ;;
        *) return 0 ;;
    esac
    for entry in "${entries[@]}"; do
        pattern="${entry%%.*}\\.${entry#*.}(/|\$)"
        filters+=(--filter "$pattern")
        skips+=(--skip "$pattern")
    done
    swift_test "$label" "${filters[@]}" || return 1
    for entry in "${entries[@]}"; do
        grep -qsF "Suite ${entry#*.} passed" "$FABRIC_RUN_DIR/swift-test-$label.log" || {
            echo "test.sh: $label: ${entry#*.} did not pass" >&2
            return 1
        }
    done
    EXTRA+=("${skips[@]}")
}

# 4. Suites, then the report over their event streams (`report` runs no `swift_test` and is judged by its exit
# statuses).
OVERALL=0
INVENTORY_FAILED=0
case "$SUITE" in
    all) run_suites unit integration interop calls system ui locale || OVERALL=1 ;;
    cost)
        [[ ${#COST_SUITES[@]} -gt 0 ]] || COST_SUITES=(unit integration interop calls system ui locale)
        COST=1
        for suite in "${COST_SUITES[@]}"; do
            if [[ "$suite" == design ]]; then
                design_suite || { echo "test.sh: suite design failed in the cost run" >&2; OVERALL=1; }
            else
                run_suite "$suite" || { echo "test.sh: suite $suite failed in the cost run" >&2; OVERALL=1; }
            fi
        done
        COST=0 ;;
    unit | ui | design)
        if [[ "$CHECK_INVENTORY_FIRST" == 1 && ${#USER_FILTERS[@]} -eq 0 \
            && ${#EXTRA[@]} -eq 0 && -z "$DESIGN_SHARD" ]] && ! check_inventory "$SUITE"; then
            INVENTORY_FAILED=1
        else
            suite_timed "$SUITE" || OVERALL=1
        fi ;;
    *) suite_timed "$SUITE" || OVERALL=1 ;;
esac
# --keep-renders: the index of the kept renders (see the header).
if [[ $KEEP_RENDERS -eq 1 && $PRINT_CALLS -eq 0 ]]; then
    /usr/bin/python3 "$SCRIPT_DIR/design-render-index.py" "$FABRIC_DESIGN_RENDERS" || OVERALL=1
fi
# The whole run's figures (see the header): from the runner's start, lint and build included.
processor_snapshot run-end
timing_line "run" "$(($(runner_clock "run end") - RUN_STARTED))" "$(processor_seconds run-end)"
case "$SUITE" in
    report) ;;
    cost) report_run cost || OVERALL=1 ;;
    *) report_run run || OVERALL=1 ;;
esac
[[ $INVENTORY_FAILED -eq 0 ]] || exit 65
exit $OVERALL
