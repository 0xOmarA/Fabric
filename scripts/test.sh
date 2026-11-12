#!/usr/bin/env bash
# The one entry point for Fabric's test suites (ES 1.13.6, BB 1.5).
#
# Usage: scripts/test.sh <suite> [--coverage] [--opt-in] [--scratch-path DIR] [--print-calls] [-- extra swift test arguments]
#        scripts/test.sh cost [unit|integration|interop|calls|system|ui|locale] [options as above]
#        scripts/test.sh design|cost design [--shard NAME] [options as above]
#        scripts/test.sh admit|gate [--base REF] [--scratch-path DIR]
#        scripts/test.sh report [--opt-in] [--scratch-path DIR] [-- [--filter PATTERN] [bench.sh options]]
#        scripts/test.sh report flaky|slow|hang [--json]
#
#   --scratch-path DIR  SwiftPM build folder for every `swift build` and `swift test` call of the run (and for
#                       lint.sh), so parallel verifiers and worktrees do not collide on `.build`; the
#                       FABRIC_SCRATCH_PATH environment value does the same, the option wins
#   --shard NAME        the one shard of the design suite to run (scripts/design-shards.txt), for `design` and
#                       `cost design` only: each shard is its own machine-queue job, so the queue runs them side by side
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
# budget is protected by a counted test that runs in its target's suite (docs/TESTING.md rule 4).
#
# Suites that run under `swift test` (a test target or name filter each, see `run_suite`):
#   unit         every library's tests but the app role's (`ui` runs those) plus the tooling tests. Each unit test
#                bundle (the bundle of every test target of Package.swift, scripts/affected.py --test-targets, but the
#                targets another suite runs whole, NON_UNIT_BUNDLES; a bundle of the build folder that no current target
#                has is left out and named, and a target without a bundle fails the run) is its own test process,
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
#                below, and writes its own log, event stream and xUnit report, labelled unit-<Bundle> (the history
#                records them under the `unit` variant); the runner merges the logs into swift-test-unit.log and prints
#                it when every bundle ended, and the run fails when any bundle failed. With FABRIC_UNIT_BUNDLE_WIDTH=1,
#                with --coverage (SwiftPM merges the profiles), in `cost` and in admission's serial pass, `unit` is one
#                `swift test` call that runs the bundles one after another (cost and the serial pass measure a test's
#                own duration; the selection is the same); admission's parallel pass runs the bundles at once, as
#                `unit` does
#   integration  one runtime against tuwunel (FabricIntegrationTests), and the capability tests (FabricCapabilityTests):
#                the app composed from its shipping composition root against tuwunel and nio (PLAN W15.2)
#   interop      Fabric against nio, vodozemac, aiortc (FabricInteropTests, calls suites excluded)
#   calls        the media call tests against aiortc: the suites whose type name ends in CallsTests (CALLS_SUITES,
#                `AiortcMediaCallsTests` of FabricCallMediaTests)
#   system       FabricHost processes (FabricSystemTests)
#   ui           the interface tests: FabricUITests and FabricAppRoleTests (the app role's composition, scenes and
#                settings panes), which `unit` leaves to it
#
# Every suite above but `unit` (and `design` below) also runs its tests in test processes launched directly through the
# testing helper, whenever `unit` would (`direct_apply`: FABRIC_UNIT_BUNDLE_WIDTH above 1, no --coverage, not `cost`)
# and outside admission's passes, since a second `swift test` call on one build folder waits for the first one's lock,
# so suites could never run side by side. A suite's processes (`direct_entries`): one per bundle its own --filter names
# (a target, or a pattern that starts with `<Target>\.`), with the patterns that name it and the suite's other
# arguments; for a pattern that names no target (the calls and locale suites), one per test target whose folder holds
# a Swift file named for the suite's word (`suite_word`) or declares a type or function whose name holds it, with the
# whole selection, since every test the pattern selects has that word in its ID. A bundle of SPLIT_BUNDLES is split
# across the number of processes the table gives: its tests are nearly all @MainActor, so one process runs them one
# after another on its main thread. `split_patterns` deals the bundle's Swift files (by file name, the one a test's ID
# ends in) to the processes, the file with the most `@Test`s first, each to the process that holds the fewest so far;
# every process but the last selects the tests of its own files (`^<Target>\..*/(?:<File>|...)\.swift:L:C$`, ANDed
# with the caller's --filter) and the last selects the rest of the bundle by skipping every other process's pattern, so
# each test runs in exactly one process, also one in a file added after the split was dealt. A suite with one process
# keeps its label; otherwise each process is labelled <label>-<Target>, or <label>-<Target>-<n> for the n-th process of
# a split bundle. The processes of one suite call run at most FABRIC_SUITE_PROCESS_WIDTH (the Mac's processor count) at
# a time in numbered places, as unit's bundles do, and each writes its own log, event stream and xUnit report.
# --print-calls prints one line per process of such a suite (its label and selection), and one line for `unit` as
# before.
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
#                of its own; a caller's --filter without --shard runs one call over the whole target instead, since
#                the filter already narrows it. Not part of `all`, since the whole matrix renders for minutes
#                (DESIGN.md 4.4, 5.1; CR-W14-14)
#   all          every suite above except design, after `scripts/lint.sh --changed` (every rule but L6 before the
#                build, its per-file rules on the files that differ from develop's merge base; L6 on the symbol graphs
#                of the build right after it); the whole tree is linted by `gate`. `report` is not part of it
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
#                admission of the change's new and changed tests (docs/TESTING.md section 5; run-17 packages
#                E-ADMIT-GATE and G-ADMIT-ONCE): scripts/affected.py --admit selects the enclosing suites of the tests
#                whose own files differ from the merge base of HEAD and REF (default develop; uncommitted and untracked
#                files included) and, for a changed test-support module, its self-tests as scripts/support-self-tests.txt
#                declares them (never its importers). Two passes, neither repeating a test, each suite narrowed like
#                `affected`: the parallel pass runs every selected suite and self-test once at the suite's normal width
#                (`unit` a call per bundle, as it always runs), and every test of a changed file must pass in it; the
#                serial pass (COST_SERIAL) runs each new test once more, alone (not the rest of its suite), so its own
#                duration is judged against its class target and ceiling (scripts/test-classes.txt). A suite's serial
#                pass runs only when its parallel pass passed. No test is run again to look for a flake (the owner's
#                rule, 2026-11-08): a test is deterministic by construction (an injected clock it moves, no real
#                network, deterministic rigs), lint rejects real-time waits and polling, and the outcome history fails
#                any run whose tree holds a pass and a failure of one test (FLAKY). A failed or unfinished test, an
#                outcome that differs between the passes, a test of a changed file that the parallel pass did not run
#                or ran skipped, a new test the serial pass did not run or that is over its class target, a planned
#                suite's pass that failed or made no call (`unit`'s bundles can fail before one starts), or a refused
#                suite (named Budget or LongTests, lint L20) refuses admission, and exit 1 says so; both passes go to
#                the history like any run's. The report is scripts/test-report.py --mode admit:
#                build/admission-report.md, build/admission-work-items.json, <run>/admission-report.json. Takes no
#                --filter: it selects its own tests. Nothing to admit exits 0 without building
#   gate [--base REF]
#                the merge gate, one exit status: `scripts/lint.sh --gate --base REF` (full lint, and no debt list
#                grown against REF; L6 runs after the build, as in `all`), then `admit`, then every suite of `all`
#                (without a second lint); a failed step ends the run before the next
#   cost        each test's own duration (docs/TESTING.md rule 6): the named suite, or every suite of `all` but
#                lint, each run serially; `cost design` measures one shard of the design suite (`--shard NAME`, the
#                scene shard when none is named), the figure DESIGN.md 5.1 asks for before W14.3; each run serially (`--no-parallel`, so SwiftPM runs one bundle after another and one test at a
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
# The release report (owner decision 18, docs/TESTING.md rule 4; outside `all`, never gating on a number):
#   report         the report suites (every `*ReportTests` suite of Tests/ that carries `.reportRun`, found in their
#                  files, REPORT_SUITES) in a release build with testing enabled, since their targets are release
#                  targets, in the build folder's report-release subfolder so bench.sh's own release build stays
#                  untouched; with FABRIC_REPORT=1, so they run, and FABRIC_REPORT_DIR naming <run>/report-figures, where
#                  each writes its figures; serially (COST_SERIAL), since a figure read while another suite runs measures
#                  both. Then `scripts/bench.sh --report --include <run>/report-figures` with the extra arguments that are
#                  no --filter (`-- --commit-milestone NAME`), which saves the milestone in .build/benchmarks/reports and prints the measured scenarios
#                  beside the report suites' figures. With --opt-in the report suites of the `gui` suite run too
#                  (FABRIC_OPT_IN_SUITE=gui; the owner at the machine). A report suite fails the run only on what it
#                  checks functionally, and bench.sh only on a scenario that failed; neither records outcomes. Its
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
#                  arguments after `--` go to lint.sh (`-- --rules L15`). `all`, `lint`, `gate` and `affected` (when
#                  its selection asks for lint) are the only runs that lint: a suite run (a one-test --filter run above
#                  all) checks tests, not the sources' rules. There is no `bench` and no `long` suite: the FabricBench
#                  scenarios run in `report`, and asking for either is refused as an unknown suite
#   profile        scripts/profile.sh
#   gui-automation scripts/gui-automation.sh
#   gui-notify     scripts/gui-automation.sh gui-notify
#
# Hang guard (run-17 package E-WATCHDOG, docs/TESTING.md section 2, Waiting): no test has a time limit; every `swift
# test` call of a suite and each unit bundle's call (`run_call`; all but the report call above) runs under a
# no-progress watchdog instead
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
# Environment overrides: FABRIC_TUWUNEL, FABRIC_PYTHON, FABRIC_KEEP_RUN_DIRS=1, FABRIC_SCRATCH_PATH,
# FABRIC_WATCHDOG_SECONDS and FABRIC_WATCHDOG_GRACE_SECONDS (whole seconds, the interval at least 1),
# FABRIC_LSREGISTER (LaunchServices' lsregister, replaced only by the runner's own tests), FABRIC_WATCHDOG_TICKS (the
# watchdog's tick FIFO, set only by the runner's own tests; see `WATCHDOG`), FABRIC_UNIT_BUNDLE_WIDTH (how many unit
# bundles run at once, at least 1; see `unit`), FABRIC_SUITE_WIDTH and FABRIC_SUITE_PROCESS_WIDTH (how many suites of
# `all`, and how many test processes of one other suite's call, run at once, at least 1), FABRIC_TESTING_HELPER (SwiftPM's swiftpm-testing-helper, which launches
# a unit bundle; replaced only by the runner's own tests). Set only by the runner's own tests (run-17
# package U-TOOLING), so none of them waits on a clock or touches the Mac: FABRIC_SLEEP (the program every pause of
# the runner runs, `runner_sleep`), FABRIC_CLOCK (the program every time reading of the runner runs, `runner_clock`),
# FABRIC_MOUNT and FABRIC_HDIUTIL (the tools that list and detach the volumes a killed
# test left mounted) and FABRIC_DRIVER_TEST_OVERRIDES (a file sourced after scripts/lib/platform-driver.sh that
# replaces the platform driver's tick and process seams with a scripted driver).
# Refused: FABRIC_PROXY_PROFILE. A whole suite never runs under one fault-proxy profile; a test whose behaviour depends
# on a server quirk names its profiles as cases of its own (docs/TESTING.md, PLAN section 0), so a run with the
# variable set is refused before anything starts rather than run under a profile its tests no longer expect.
# Exported to every tool the run starts: TMPDIR and FABRIC_TEST_SCRATCH_ROOT, both inside a folder
# .build/test-tmp/run-XXXXXXXX of this run, which is deleted when the run ends (lint, swift build, swift test and
# the report never write the per-user temporary folder). Every tool inherits descriptor 9, the run folder's lock, so a
# later run keeps the folder while any of them lives, even after this runner was killed.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TOOLS="$REPO_ROOT/.tools"
SWIFTPM_CACHE="$TOOLS/swiftpm-cache"

fail() { echo "test.sh: $*" >&2; exit 1; }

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

# Every run runs at Swift Testing's default width, admission's parallel pass included: a width the caller's
# environment names (a person's shell, or an outer run inherited by a test that starts this runner) never changes it.
unset SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH

SUITE="${1:-}"
[[ -n "$SUITE" ]] || fail "no suite given; see the header of scripts/test.sh"
shift

# The outcome history every worktree shares (see the header).
HISTORY_DB="$TOOLS/test-history/history.sqlite"

# `report flaky|slow|hang` only reads the history: no build, no run folder, no lock. `report` without one of them is
# the release report's run (see the header).
if [[ "$SUITE" == report ]] && [[ "${1:-}" == flaky || "${1:-}" == slow || "${1:-}" == hang ]]; then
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
PRINT_CALLS=0
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
EXTRA=()
# The suites a `cost` run measures, in order: the one named after `cost`, or every suite of `all` but lint.
COST_SUITES=()
# The ref whose merge base with HEAD an `affected` run maps the change from.
AFFECTED_BASE=develop
# The one design shard `--shard` names (scripts/design-shards.txt); empty runs every shard.
DESIGN_SHARD=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        unit | integration | interop | calls | system | ui | locale | design)
            [[ "$SUITE" == cost && ${#COST_SUITES[@]} -eq 0 ]] || fail "unknown argument $1"
            COST_SUITES=("$1"); shift ;;
        --shard)
            [[ $# -ge 2 ]] || fail "--shard needs a shard name"
            DESIGN_SHARD="$2"; shift 2 ;;
        --base)
            [[ "$SUITE" == affected || "$SUITE" == admit || "$SUITE" == gate ]] \
                || fail "--base is an option of the affected, admit and gate suites"
            [[ $# -ge 2 ]] || fail "--base needs a ref"
            AFFECTED_BASE="$2"; shift 2 ;;
        --coverage) COVERAGE=1; shift ;;
        --opt-in) OPT_IN=1; shift ;;
        --print-calls) PRINT_CALLS=1; shift ;;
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
    if [[ -n "$DESIGN_SHARD" ]]; then
        known=0
        for entry in "${DESIGN_SHARDS[@]}"; do [[ "${entry%%$'\t'*}" == "$DESIGN_SHARD" ]] && known=1; done
        [[ $known -eq 1 ]] || fail "unknown design shard $DESIGN_SHARD; scripts/design-shards.txt names: $(printf '%s ' "${DESIGN_SHARDS[@]%%$'\t'*}")"
    fi
elif [[ -n "$DESIGN_SHARD" ]]; then
    fail "--shard names a shard of the design suite; it is an option of \`design\` and \`cost design\` only"
fi

if [[ -n "$SCRATCH_PATH" ]]; then
    case "$SCRATCH_PATH" in /*) ;; *) SCRATCH_PATH="$PWD/$SCRATCH_PATH" ;; esac
    export FABRIC_SCRATCH_PATH="$SCRATCH_PATH"
fi

case "$SUITE" in
    unit | integration | interop | calls | system | ui | locale | design | all | affected | admit | gate | cost | keychain | platform | gui) ;;
    report | lint | profile | gui-automation | gui-notify | tree) ;;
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
# The serial flag of `cost`, of the admission's serial pass and of `report`, the only runs that measure: in a parallel
# run a test's duration (and a report suite's figure) includes the others' (docs/TESTING.md 6).
COST_SERIAL=(--no-parallel)
# Set while an admission pass runs (parallel or serial): its calls are labelled admit-<pass>-<label>; the serial pass
# runs with COST_SERIAL (see the header). Neither pass repeats a test.
ADMIT_PASS=""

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
    [[ -n "$ADMIT_PASS" ]] && label="admit-$ADMIT_PASS-$label"
    [[ $COST -eq 1 || "$ADMIT_PASS" == serial ]] && serial=("${COST_SERIAL[@]}")
    if [[ -z "$ADMIT_PASS" ]] && direct_suite "$suite" && direct_apply; then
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
    # The interval follows the suite the label names (before the cost and admission prefixes), so each run_suite line
    # keeps the `suite) swift_test suite ARGS` shape the affected selection and its oracle read.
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
    local hang="$FABRIC_RUN_DIR/hang-$label.json"
    rm -f "$stream" "$waits" "$hang"
    : > "$waits"
    if [[ "$echo" == console ]]; then
        (cd "$REPO_ROOT" && SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1 FABRIC_PENDING_WAITS="$waits" \
            perl -e "$WATCHDOG" "$interval" "$WATCHDOG_GRACE_SECONDS" "$TMPDIR" "$stream" "$hang" -- "$@") 2>&1 | tee "$log"
        status="${PIPESTATUS[0]}"
    else
        (cd "$REPO_ROOT" && SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1 FABRIC_PENDING_WAITS="$waits" \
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
    return "$status"
}

# swift_test_shard SHARD PATTERN: one shard of the design suite, labelled design-<shard> (its watchdog interval is the
# design suite's, read from the label's first word).
swift_test_shard() {
    swift_test "design-$1" --filter "$2"
}

# design_suite: the design suite as the caller asked for it: every shard (or the --shard one) in calls of their own,
# or, for a caller's --filter without --shard, one call over the target that the filter narrows.
design_suite() {
    if [[ ${#USER_FILTERS[@]} -gt 0 && -z "$DESIGN_SHARD" ]]; then
        run_suite design
    else
        run_suite design-shards
    fi
}

# unit_bundles_apply: whether this `unit` call runs one test process per bundle (see `unit` in the header): not at
# width 1, not with --coverage, not in `cost` or admission's serial pass (both measure a test's own duration, so
# bundles one after another), and only when `helper_arguments` can spell every extra argument for the testing helper.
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

# unit_bundles: sets UNIT_BUNDLES to the unit bundles in launch order: those of UNIT_LONG_BUNDLES first, in its
# order, then the others by name. A unit bundle is a test target of Package.swift (scripts/affected.py --test-targets,
# from its cached dump of the manifest) that is not one of NON_UNIT_BUNDLES, as `swift test` runs only the package's
# current test products: a bundle that the build folder (BIN_PATH) still holds for a removed or renamed target, or
# from a build of another branch, is left out and named, since it would run old tests against this tree and record
# them under its tree in the history. Fails, saying why, when the manifest's test targets cannot be read or a unit
# target has no bundle in the build folder (its tests would silently not run).
unit_bundles() {
    local path name listing targets=() all=() long stale=() missing=()
    UNIT_BUNDLES=()
    listing="$("$FABRIC_PYTHON" -I "$SCRIPT_DIR/affected.py" --repo "$REPO_ROOT" --test-targets)" \
        || { echo "test.sh: cannot read the package's test targets (scripts/affected.py --test-targets)" >&2; return 1; }
    while IFS= read -r name; do
        [[ -n "$name" ]] && targets+=("$name")
    done <<< "$listing"
    [[ ${#targets[@]} -gt 0 ]] || { echo "test.sh: Package.swift names no test target" >&2; return 1; }
    for path in "$BIN_PATH"/*.xctest; do
        [[ -d "$path" ]] || continue
        name="${path##*/}"; name="${name%.xctest}"
        case " ${targets[*]} " in *" $name "*) ;; *) stale+=("$name") ;; esac
    done
    [[ ${#stale[@]} -eq 0 ]] \
        || echo "test.sh: NOTICE unit leaves out bundles of no test target of Package.swift: ${stale[*]}" >&2
    for name in "${targets[@]}"; do
        case " ${NON_UNIT_BUNDLES[*]} " in *" $name "*) continue ;; esac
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
# FABRIC_TESTING_HELPER), with the platform's testing frameworks and the build's products on the dynamic loader's
# paths. They go through /usr/bin/env in the command, since the protected perl of the watchdog would drop DYLD_*
# variables from its own environment. Fails, saying why, when they cannot be found.
testing_helper_setup() {
    local swift platform sdk
    if [[ -n "${FABRIC_TESTING_HELPER:-}" ]]; then
        TESTING_HELPER="$FABRIC_TESTING_HELPER"
    else
        swift="$(xcrun --find swift 2>/dev/null)" || { echo "test.sh: xcrun cannot find swift" >&2; return 1; }
        TESTING_HELPER="$(dirname "$swift")/../libexec/swift/pm/swiftpm-testing-helper"
    fi
    [[ -x "$TESTING_HELPER" ]] || { echo "test.sh: no swiftpm-testing-helper at $TESTING_HELPER" >&2; return 1; }
    platform="$(xcrun --show-sdk-platform-path 2>/dev/null)" && sdk="$(xcrun --show-sdk-path 2>/dev/null)" \
        || { echo "test.sh: xcrun names no macOS platform; run unit with FABRIC_UNIT_BUNDLE_WIDTH=1" >&2; return 1; }
    HELPER_ENVIRONMENT=(
        "DYLD_FRAMEWORK_PATH=$platform/Developer/Library/Frameworks:$platform/Developer/Library/PrivateFrameworks"
        "DYLD_LIBRARY_PATH=$BIN_PATH:$platform/Developer/usr/lib" "SDKROOT=$sdk"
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
# runner holds only the FIFO's read end and each running child a write end of its own (STARTER runs with it closed, so
# nothing it starts holds it), so when every running child ended without giving its place back the read finds the
# FIFO's end instead of waiting for good: the run then fails and names the entries it never started. Sets POOL_STARTED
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
            "$starter" "$index" 6>&-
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
    local label="$1" index call status=0 own=no tested=no
    pool_run "$label" "$2" "$3" "$4" bundle_start || status=1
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
        integration | interop | calls | system | ui | locale-* | design | design-*) return 0 ;;
    esac
    return 1
}

# direct_apply: whether this run's suite calls launch their test processes themselves (see the header): the conditions
# of `unit`'s bundles, which a `swift test` call needs for a test's own duration or SwiftPM's merged coverage.
direct_apply() {
    [[ "$UNIT_BUNDLE_WIDTH" -gt 1 && $COVERAGE -eq 0 && $COST -eq 0 && "$ADMIT_PASS" != serial ]] && helper_arguments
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
# pattern, so a target of fewer files than COUNT runs in fewer processes.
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
# The unit bundles launched before the others, longest first by their times in the run-17 baseline (Search, Runtime,
# Sync, Notify, Tooling held 84% of the serial unit time), so the longest bundle never starts last and the suite ends
# about when its longest bundle does. An order only: a name that no bundle has is passed over.
UNIT_LONG_BUNDLES=(FabricSearchTests FabricRuntimeTests FabricSyncTests FabricNotifyTests FabricToolingTests)
UNIT_BUNDLE_WIDTH="${FABRIC_UNIT_BUNDLE_WIDTH:-4}"
[[ "$UNIT_BUNDLE_WIDTH" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_UNIT_BUNDLE_WIDTH must be a whole number, at least 1"
# How many suites of `all` run at once (see the header): every one of them unless FABRIC_SUITE_WIDTH says fewer.
SUITE_WIDTH="${FABRIC_SUITE_WIDTH:-7}"
[[ "$SUITE_WIDTH" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_SUITE_WIDTH must be a whole number, at least 1"
# How many test processes of one call of another suite run at once (see the header): one per processor.
SUITE_PROCESS_WIDTH="${FABRIC_SUITE_PROCESS_WIDTH:-$(sysctl -n hw.ncpu 2>/dev/null || echo 8)}"
[[ "$SUITE_PROCESS_WIDTH" =~ ^[1-9][0-9]*$ ]] || fail "FABRIC_SUITE_PROCESS_WIDTH must be a whole number, at least 1"
# The bundles split across several processes, `<Target>:<processes>` (see the header): the interface targets, whose
# tests are nearly all @MainActor (FabricUITests 174 of 204 files, FabricAppRoleTests 170 of 197, FabricCapabilityTests
# 55 of 65). FabricDesignTests has its shards (scripts/design-shards.txt); FabricPresentationTests runs in `unit` in
# seconds, beside the other unit bundles.
SPLIT_BUNDLES=(FabricUITests:8 FabricAppRoleTests:6 FabricCapabilityTests:3)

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
            if [[ $PRINT_CALLS -eq 0 && -z "$ADMIT_PASS" ]] && direct_apply; then
                for entry in "${DESIGN_SHARDS[@]}"; do
                    [[ -z "$DESIGN_SHARD" || "${entry%%$'\t'*}" == "$DESIGN_SHARD" ]] || continue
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
                [[ -z "$DESIGN_SHARD" || "${entry%%$'\t'*}" == "$DESIGN_SHARD" ]] || continue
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
                    swift test --skip-build "${REPORT_FLAGS[@]}" "${COST_SERIAL[@]}" "${NARROWED[@]}") 2>&1 | tee "$log"
                [[ "${PIPESTATUS[0]}" -eq 0 ]] || status=1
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
# process, CR-W0-11) can be taken. Sweeping and creating happen under .build/test-tmp/.runs.lock (descriptor 8,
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
# `gate` and `affected` when its selection asks for it: it checks source files (`all` only the files that differ from
# develop's merge base, `--changed`; `gate` and `affected` the whole tree), so a suite run (a one-test --filter run
# above all) never waits for it.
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
    lint_started="$(runner_clock "lint start")"
    "$SCRIPT_DIR/lint.sh" --gate --base "$AFFECTED_BASE" --skip-rules L6 || fail "lint --gate failed"
    LINT_SECONDS=$(($(runner_clock "lint end") - lint_started))
    LINT_AFTER_BUILD=1
fi

# The admission's selection (see the header): scripts/affected.py --admit's shell lines. ADMIT_RUNS holds the
# "suite<TAB>pattern" lines of the parallel pass, ADMIT_NEW those of the serial pass (the new tests alone), in the
# order `all` runs the suites; the JSON plan, which scripts/test-report.py judges the passes with, is ADMIT_PLAN.
ADMIT_RUNS=()
ADMIT_NEW=()
ADMIT_REFUSED=0
ADMIT_PLAN="$RUN_TMP/admission.json"
if [[ "$SUITE" == admit || "$SUITE" == gate ]]; then
    SELECTION="$("$FABRIC_PYTHON" -I "$SCRIPT_DIR/affected.py" --repo "$REPO_ROOT" --base "$AFFECTED_BASE" --admit \
        --format shell --json-output "$ADMIT_PLAN")" || fail "scripts/affected.py could not plan the admission against $AFFECTED_BASE"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        echo "test.sh: admit: $line" >&2
        case "$line" in
            "admit-parallel "*) rest="${line#admit-parallel }"; ADMIT_RUNS+=("${rest%% *}"$'\t'"${rest#* }") ;;
            "admit-serial "*) rest="${line#admit-serial }"; ADMIT_NEW+=("${rest%% *}"$'\t'"${rest#* }") ;;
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
        lint_started="$(runner_clock "lint start")"
        "$SCRIPT_DIR/lint.sh" --changed --skip-rules L6 || fail "lint failed"
        LINT_SECONDS=$(($(runner_clock "lint end") - lint_started))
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
            lint_started="$(runner_clock "lint start")"
            "$SCRIPT_DIR/lint.sh" --skip-rules L6 || fail "lint failed"
            LINT_SECONDS=$(($(runner_clock "lint end") - lint_started))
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
export FABRIC_REPO_ROOT="$REPO_ROOT" FABRIC_TUWUNEL FABRIC_PYTHON FABRIC_RUN_DIR
if [[ -f "$ADMIT_PLAN" ]]; then
    cp "$ADMIT_PLAN" "$FABRIC_RUN_DIR/admission.json" || fail "cannot keep the admission plan in $FABRIC_RUN_DIR"
    ADMIT_PLAN="$FABRIC_RUN_DIR/admission.json"
fi

# The code under test, named before anything is built (see the header): its tree hash, the commit checked out, whether
# the work tree differed from it, the first-parent commit of develop that has the tree (the newest, if any), and the
# merge base with develop and its tree (none without a local develop branch or a common ancestor). `report` records no
# outcomes.
IDENTITY=()
if [[ "$SUITE" != report ]]; then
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
if [[ "$SUITE" != report ]]; then
    (cd "$REPO_ROOT" && swift build --build-tests "${SWIFT_FLAGS[@]}") || fail "swift build failed"
    BIN_PATH="$(cd "$REPO_ROOT" && swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"
    export FABRIC_HOST_BIN="$BIN_PATH/FabricHost"
fi

# The second half of the run's lint (see section 1): L6 on the symbol graphs the build above just wrote.
if [[ $LINT_AFTER_BUILD -eq 1 ]]; then
    lint_started="$(runner_clock "lint start")"
    "$SCRIPT_DIR/lint.sh" --rules L6 --symbol-graphs "$SYMBOL_GRAPHS" || fail "lint failed (L6)"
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

# report_run MODE: judges every call in STREAMS with scripts/test-report.py (`run` for the ordinary suites, `cost`
# for a cost run), records the outcomes in the history under the run's tree (IDENTITY) and writes
# build/test-report.md, build/test-work-items.json and <run>/test-report.json; fails when the report finds a reason to
# fail the run (see the header, FLAKY among them) or cannot judge it or record it.
report_run() {
    local timing=(--run-seconds "$(($(runner_clock "run end") - RUN_STARTED))") outputs
    [[ -n "$LINT_SECONDS" && "$1" != admit ]] && timing+=(--lint-seconds "$LINT_SECONDS")
    outputs=(--json "$FABRIC_RUN_DIR/test-report.json" --markdown "$REPO_ROOT/build/test-report.md"
        --work-items "$REPO_ROOT/build/test-work-items.json")
    if [[ "$1" == admit ]]; then
        outputs=(--json "$FABRIC_RUN_DIR/admission-report.json" --markdown "$REPO_ROOT/build/admission-report.md"
            --work-items "$REPO_ROOT/build/admission-work-items.json" --admission "$ADMIT_PLAN"
            ${ADMIT_FAILED_PASSES[@]+"${ADMIT_FAILED_PASSES[@]}"})
    fi
    "$FABRIC_PYTHON" -I "$SCRIPT_DIR/test-report.py" --mode "$1" --manifest "$STREAMS" \
        --verdicts "$SCRIPT_DIR/test-verdicts.txt" --classes "$SCRIPT_DIR/test-classes.txt" \
        --budgets "$SCRIPT_DIR/test-budgets.txt" "${outputs[@]}" "${timing[@]}" \
        --history "$HISTORY_DB" ${IDENTITY[@]+"${IDENTITY[@]}"}
}

# admission_pass PASS ENTRIES...: runs one admission pass (see the header) over "suite<TAB>pattern" entries, each suite
# narrowed by its pattern the way `affected` narrows it and each test run once, skipping the suites ADMIT_FAILED lists
# (their parallel pass failed, which refuses the admission already); adds each suite whose pass fails to ADMIT_FAILED
# and the pass to ADMIT_FAILED_PASSES, the report's --failed-pass arguments: a pass can fail before it starts a call
# (`unit`'s bundles without a build, no testing helper), leaving no stream that shows it, so the report refuses each
# failed pass itself.
ADMIT_FAILED=" "
ADMIT_FAILED_PASSES=()
admission_pass() {
    local entry suite
    ADMIT_PASS="$1"; shift
    for entry in "$@"; do
        suite="${entry%%$'\t'*}"
        if [[ "$ADMIT_FAILED" == *" $suite "* ]]; then
            echo "test.sh: admit: the $ADMIT_PASS pass skips $suite, whose parallel pass failed" >&2
            continue
        fi
        USER_FILTERS=("${entry#*$'\t'}")
        run_suite "$suite" || { ADMIT_FAILED+="$suite "; ADMIT_FAILED_PASSES+=(--failed-pass "$ADMIT_PASS" "$suite"); }
    done
    ADMIT_PASS=""
    USER_FILTERS=()
}

# run_admission: the two passes of `admit` (see the header) into their own manifest, then their judgement; fails when
# the admission is refused (a failed pass among the reasons: the report gets each as --failed-pass).
run_admission() {
    local status=0 all_streams="$STREAMS"
    STREAMS="$FABRIC_RUN_DIR/admission-streams.tsv"
    admission_pass parallel "${ADMIT_RUNS[@]}"
    if [[ ${#ADMIT_NEW[@]} -gt 0 ]]; then
        admission_pass serial "${ADMIT_NEW[@]}"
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


# 4. Suites, then the report over their event streams (`report` runs no `swift_test` and is judged by its exit
# statuses).
OVERALL=0
case "$SUITE" in
    all) run_suites unit integration interop calls system ui locale || OVERALL=1 ;;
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
            if [[ "$suite" == design ]]; then
                design_suite || { echo "test.sh: suite design failed in the cost run" >&2; OVERALL=1; }
            else
                run_suite "$suite" || { echo "test.sh: suite $suite failed in the cost run" >&2; OVERALL=1; }
            fi
        done
        COST=0 ;;
    design) suite_timed design || OVERALL=1 ;;
    *) suite_timed "$SUITE" || OVERALL=1 ;;
esac
# The whole run's figures (see the header): from the runner's start, lint and build included.
processor_snapshot run-end
timing_line "run" "$(($(runner_clock "run end") - RUN_STARTED))" "$(processor_seconds run-end)"
case "$SUITE" in
    report | admit) ;;
    cost) report_run cost || OVERALL=1 ;;
    *) report_run run || OVERALL=1 ;;
esac
exit $OVERALL
