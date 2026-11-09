#!/usr/bin/env bash
# The release report of FabricBench (BB 9.1 Law 22, ES 1.10; owner decision 18, docs/TESTING.md rule 4): runs each
# FabricBench scenario several times in release mode, takes the median of the runs' figures and prints them beside the
# scenario's BB 9.1 target and the previous release milestone's figure. A figure never fails the run: a slow or loaded
# machine changes the numbers, not the exit status. A figure over its target, or more than 10% worse than the previous
# milestone, is marked WORK ITEM for the owner to read (its fix adds the counted test that would have caught it).
#
# Usage: scripts/bench.sh [--report] [--commit-milestone NAME] [options]
#
#   --report                  measure and print the report (the default and only mode)
#   --commit-milestone NAME   also write the report to .build/benchmarks/reports/<host>/NAME.json, in local storage at a
#                             release milestone; refused when that file exists, and nothing is written when a scenario
#                             failed. NAME is letters, digits, dots, dashes and underscores
#   --scenario NAME           measure only NAME (repeatable); the default is every scenario FabricBench lists
#   --runs N                  FabricBench runs per scenario (default 5)
#   --include DIR             also read the figures the `*ReportTests` suites wrote (*.json, any depth) under DIR;
#                             repeatable. They join the report like FabricBench scenarios, one file per run
#   --measurements DIR        do not build or run FabricBench: read its reports (*.json, any depth) under DIR instead;
#                             the tests of the script itself use this
#   --reports-root DIR        the folder of the milestone reports (default .build/benchmarks/reports)
#   --scratch-path DIR        SwiftPM build folder (the FABRIC_SCRATCH_PATH environment value does the same)
#
# One run's figure file (FabricBench's ScenarioReport, and what a `*ReportTests` suite writes):
#   {"formatVersion": 3, "scenario": "<name>", "unit": "nanoseconds" | "bytes" | "partsPerMillion" | "count", "runs": N,
#    "minimum": N, "median": N, "p95": N, "p99": N, "maximum": N,
#    "budget": {"statistic": "median" | "p95" | "p99", "limit": N}}        (budget only when the row states a target)
# A milestone report, .build/benchmarks/reports/<host>/<milestone>.json:
#   {"formatVersion": 1, "host": "<host>", "milestone": "<name>", "recordedAt": "<UTC ISO 8601>", "commit": "<sha>" | null,
#    "scenarios": {"<name>": {"unit": .., "runs": N, "median": N, "p95": N, "p99": N, "budget": {..}}}}
# (p95, p99 and budget may be absent: the first report was converted from the medians-only baseline file.) The previous
# milestone is the report of this host with the latest recordedAt. A milestone may hold only some scenarios (a report
# run of a few report suites records theirs), so each scenario is compared with the latest milestone that holds it.
#
# Environment: FABRIC_BENCH_HOST names the host folder, FABRIC_BENCH_BIN uses an existing FabricBench binary instead of
# building one, FABRIC_BENCH_RECORDED_AT replaces the recording time and FABRIC_BENCH_TMP_ROOT the folder of the run
# folders (.build/bench-tmp) (the script's tests use both).
# Exit status: 0 the report was printed (and written), 64 bad arguments, 70 a scenario's functional check failed (its
# run exited non-zero), a figure file was malformed or a tool failed. Never 1: no figure fails a run.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SWIFTPM_CACHE="$REPO_ROOT/.tools/swiftpm-cache"
FIGURE_FORMAT=3
MILESTONE_FORMAT=1
WORK_ITEM_PERCENT=10

usage_error() { echo "bench.sh: $*" >&2; exit 64; }
internal_error() { echo "bench.sh: $*" >&2; exit 70; }

RUNS=5
MILESTONE=""
MEASUREMENTS=""
REPORTS_ROOT="$REPO_ROOT/.build/benchmarks/reports"
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
SCENARIOS=()
INCLUDES=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --report) shift ;;
        --commit-milestone)
            [[ $# -ge 2 && "$2" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || usage_error "--commit-milestone needs a name of letters, digits, dots, dashes and underscores"
            MILESTONE="$2"; shift 2 ;;
        --scenario)
            [[ $# -ge 2 ]] || usage_error "--scenario needs a name"
            SCENARIOS+=("$2"); shift 2 ;;
        --runs)
            [[ $# -ge 2 && "$2" =~ ^[1-9][0-9]*$ ]] || usage_error "--runs needs a positive number"
            RUNS="$2"; shift 2 ;;
        --include)
            [[ $# -ge 2 ]] || usage_error "--include needs a folder"
            [[ -d "$2" ]] || usage_error "no such folder to include: $2"
            INCLUDES+=("$2"); shift 2 ;;
        --measurements)
            [[ $# -ge 2 ]] || usage_error "--measurements needs a folder"
            MEASUREMENTS="$2"; shift 2 ;;
        --reports-root)
            [[ $# -ge 2 ]] || usage_error "--reports-root needs a folder"
            REPORTS_ROOT="$2"; shift 2 ;;
        --scratch-path)
            [[ $# -ge 2 ]] || usage_error "--scratch-path needs a folder"
            SCRATCH_PATH="$2"; shift 2 ;;
        *) usage_error "unknown argument $1" ;;
    esac
done
[[ -z "$MEASUREMENTS" || -d "$MEASUREMENTS" ]] || usage_error "no such measurements folder: $MEASUREMENTS"

command -v jq >/dev/null 2>&1 || internal_error "required tool jq is missing from PATH"

host_name() {
    local raw="${FABRIC_BENCH_HOST:-local}"
    echo "$raw" | tr -c 'A-Za-z0-9._\n-' '-'
}
HOST="$(host_name)"
HOST_REPORTS="$REPORTS_ROOT/$HOST"
DESTINATION=""
if [[ -n "$MILESTONE" ]]; then
    DESTINATION="$HOST_REPORTS/$MILESTONE.json"
    # A milestone is recorded once; refusing before the scenarios spend minutes running.
    [[ ! -e "$DESTINATION" ]] || usage_error "milestone $MILESTONE is already recorded at $DESTINATION"
fi

# The run's files stay in the repository this script belongs to, never in the per-user temporary folder (which
# nothing empties): $WORK is a folder run-XXXXXXXX of .build/bench-tmp, deleted when the run ends, and TMPDIR points
# into it for every tool the run starts, so the TemporaryDirectory.* folders and lock files of `swift build` go with
# it. A run killed with SIGKILL leaves its folder behind; the next run deletes it. Whether a folder is in use is
# decided by a lock, never by a pid: the run opens run.lock in its folder on descriptor 5 and flocks it, every tool
# it starts inherits that descriptor, and a folder goes only when its run.lock can be taken. Sweeping and creating
# happen under .build/bench-tmp/.runs.lock (descriptor 4, released once this run's folder is locked), so a sweep
# never sees a folder whose run.lock is not locked yet. Descriptors 6 to 9 are left alone: scripts/lint.sh and
# scripts/test.sh hold their locks there, and a bench run started by the runner inherits them.
# FABRIC_BENCH_TMP_ROOT replaces .build/bench-tmp (the script's own tests give each run a folder of its test, so no two
# of them queue on one .runs.lock or sweep each other's folders).
BENCH_TMP_ROOT="${FABRIC_BENCH_TMP_ROOT:-$REPO_ROOT/.build/bench-tmp}"
command -v perl >/dev/null 2>&1 || internal_error "required tool perl is missing from PATH (it takes the run folder's locks)"

# bench_lock_descriptor FD wait|now: an exclusive flock on the open file of descriptor FD, which this shell and
# every process it starts share; `wait` blocks until it is free, `now` fails at once when another file holds it.
bench_lock_descriptor() {
    perl -MFcntl=:flock -e '
        open(my $fh, ">>&=", $ARGV[0]) or exit 2;
        flock($fh, $ARGV[1] eq "wait" ? LOCK_EX : LOCK_EX | LOCK_NB) or exit 1;
        exit 0' "$1" "$2"
}

# bench_sweep_run_folders ROOT: deletes every run-* folder of ROOT whose run.lock can be taken; a folder without
# run.lock is half made by a run that was killed, and no run can be making one during the sweep.
bench_sweep_run_folders() {
    perl -MFcntl=:flock -e '
        my $root = $ARGV[0];
        opendir(my $listing, $root) or exit 0;
        my @runs = grep { /^run-/ && -d "$root/$_" } readdir($listing);
        closedir($listing);
        for my $run (@runs) {
            my $folder = "$root/$run";
            if (open(my $fh, "<", "$folder/run.lock")) {
                next unless flock($fh, LOCK_EX | LOCK_NB);
            }
            system("rm", "-rf", $folder) == 0 or print STDERR "bench.sh: cannot delete the abandoned run folder $folder\n";
        }' "$1"
}

mkdir -p "$BENCH_TMP_ROOT" || internal_error "cannot create $BENCH_TMP_ROOT"
exec 4>>"$BENCH_TMP_ROOT/.runs.lock" || internal_error "cannot open $BENCH_TMP_ROOT/.runs.lock"
bench_lock_descriptor 4 wait || internal_error "cannot lock $BENCH_TMP_ROOT/.runs.lock"
bench_sweep_run_folders "$BENCH_TMP_ROOT"
WORK="$(mktemp -d "$BENCH_TMP_ROOT/run-XXXXXXXX")" || internal_error "cannot create a work folder in $BENCH_TMP_ROOT"
trap 'rm -rf "$WORK"' EXIT
exec 5>"$WORK/run.lock" || internal_error "cannot open $WORK/run.lock"
bench_lock_descriptor 5 now || internal_error "cannot lock $WORK/run.lock"
exec 4>&-
mkdir "$WORK/tmp" || internal_error "cannot create $WORK/tmp"
export TMPDIR="$WORK/tmp"

# Build FabricBench in release mode and print the path of its binary.
build_bench() {
    if [[ -n "${FABRIC_BENCH_BIN:-}" ]]; then
        [[ -x "$FABRIC_BENCH_BIN" ]] || internal_error "FABRIC_BENCH_BIN is not executable: $FABRIC_BENCH_BIN"
        echo "$FABRIC_BENCH_BIN"
        return
    fi
    local flags=(--cache-path "$SWIFTPM_CACHE" -c release)
    [[ -n "$SCRATCH_PATH" ]] && flags+=(--scratch-path "$SCRATCH_PATH")
    (cd "$REPO_ROOT" && swift build "${flags[@]}" --product FabricBench) >&2 || internal_error "swift build of FabricBench failed"
    local bin_dir
    bin_dir="$(cd "$REPO_ROOT" && swift build "${flags[@]}" --product FabricBench --show-bin-path)" || internal_error "cannot locate the FabricBench binary"
    echo "$bin_dir/FabricBench"
}

# Run every requested scenario RUNS times, leaving one report per run under $WORK/reports. A run that fails (its
# functional checks, or its preparation) is noted in $WORK/failed and the other scenarios still run, so one broken
# scenario does not hide the figures of the rest.
measure() {
    local bin names name run
    bin="$(build_bench)" || exit $?
    if [[ ${#SCENARIOS[@]} -gt 0 ]]; then
        names=("${SCENARIOS[@]}")
    else
        names=()
        while IFS= read -r name; do names+=("$name"); done < <("$bin" list) || true
        [[ ${#names[@]} -gt 0 ]] || internal_error "FabricBench lists no scenarios"
    fi
    mkdir -p "$WORK/reports"
    for name in "${names[@]}"; do
        for run in $(seq 1 "$RUNS"); do
            if ! "$bin" run "$name" --out "$WORK/reports/$name.$run.json" >&2; then
                rm -f "$WORK/reports/$name.$run.json"
                echo "$name (run $run)" >> "$WORK/failed"
                break
            fi
        done
    done
}

if [[ -n "$MEASUREMENTS" ]]; then
    SOURCES=("$MEASUREMENTS")
else
    measure
    SOURCES=("$WORK/reports")
fi
SOURCES+=(${INCLUDES[@]+"${INCLUDES[@]}"})

# Per scenario: the median of the runs' median, p95 and p99, and, when the scenario states a target, the median of
# the runs' figures for its statistic with the verdict on it. Files in a format this script does not know, or without
# the keys the report reads, are refused rather than skipped.
FIGURE_FILES=()
for source in "${SOURCES[@]}"; do
    [[ -d "$source" ]] || continue
    while IFS= read -r file; do FIGURE_FILES+=("$file"); done < <(find "$source" -type f -name '*.json' | sort)
done
if [[ ${#FIGURE_FILES[@]} -eq 0 ]]; then
    [[ -s "$WORK/failed" ]] && { sed 's/^/bench.sh: FAILED /' "$WORK/failed" >&2; exit 70; }
    internal_error "no figures under ${SOURCES[*]}"
fi

MEASURED="$WORK/measured.json"
jq -s --argjson format "$FIGURE_FORMAT" '
    def middle($values):
        ($values | sort) as $sorted
        | ($sorted | length) as $count
        | if $count % 2 == 1 then $sorted[($count - 1) / 2]
          else (($sorted[$count / 2 - 1] + $sorted[$count / 2]) / 2 | floor) end;
    def number: type == "number";
    def wellFormed:
        .formatVersion == $format
        and (.scenario | type == "string")
        and (.unit == "nanoseconds" or .unit == "bytes" or .unit == "partsPerMillion" or .unit == "count")
        and (.runs | number) and (.median | number) and (.p95 | number) and (.p99 | number)
        and (.budget == null
            or ((.budget.statistic == "median" or .budget.statistic == "p95" or .budget.statistic == "p99")
                and (.budget.limit | number)));
    if all(.[]; wellFormed)
    then
        group_by(.scenario)
        | map(
            . as $runs
            | $runs[0] as $first
            | if all($runs[]; .unit == $first.unit and .budget == $first.budget) | not
              then error("figures of \($first.scenario) disagree on unit or budget") else . end
            | {
                key: $first.scenario,
                value: ({
                    unit: $first.unit,
                    runs: ($runs | length),
                    median: middle($runs | map(.median)),
                    p95: middle($runs | map(.p95)),
                    p99: middle($runs | map(.p99))
                } + (if $first.budget == null then {} else {budget: $first.budget} end))
            })
        | from_entries
    else error("a figure file is not formatVersion \($format) with scenario, unit, runs, median, p95, p99 and a well-formed budget") end
' "${FIGURE_FILES[@]}" > "$MEASURED" || internal_error "cannot read the figures under ${SOURCES[*]}"

# The previous milestone of this host: the report with the latest recordedAt (its name), each scenario's figure taken
# from the latest report that holds the scenario; or none.
PREVIOUS="$WORK/previous.json"
PREVIOUS_FILES=()
if [[ -d "$HOST_REPORTS" ]]; then
    while IFS= read -r file; do PREVIOUS_FILES+=("$file"); done < <(find "$HOST_REPORTS" -maxdepth 1 -type f -name '*.json' | sort)
fi
if [[ ${#PREVIOUS_FILES[@]} -gt 0 ]]; then
    jq -s --argjson format "$MILESTONE_FORMAT" '
        if all(.[]; .formatVersion == $format and (.milestone | type == "string") and (.recordedAt | type == "string")
                and (.scenarios | type == "object"))
        then sort_by(.recordedAt, .milestone) | {milestone: (last | .milestone), scenarios: (map(.scenarios) | add)}
        else error("a milestone report is not formatVersion \($format)") end
    ' "${PREVIOUS_FILES[@]}" > "$PREVIOUS" || internal_error "cannot read the milestone reports under $HOST_REPORTS"
else
    echo 'null' > "$PREVIOUS"
fi

# One line per scenario: figure, previous milestone's figure, change, target and verdict, and WORK ITEM when the
# figure is over its target or more than WORK_ITEM_PERCENT worse than the previous milestone.
LINES="$WORK/lines.json"
jq --slurpfile previous "$PREVIOUS" --argjson percent "$WORK_ITEM_PERCENT" '
    def short: {nanoseconds: "ns", bytes: "B", partsPerMillion: "ppm", count: "times"}[.];
    ($previous[0]) as $milestone
    | to_entries
    | map(
        .key as $name
        | .value as $figure
        | ($milestone.scenarios[$name] // null) as $before
        | (if $before == null or $before.unit != $figure.unit then null else $before.median end) as $base
        | (if $figure.budget == null then null else $figure[$figure.budget.statistic] end) as $measuredAgainst
        | (if $figure.budget == null then "no target"
           elif $measuredAgainst > $figure.budget.limit then "over target"
           else "within target" end) as $verdict
        | (if $base == null or $base == 0 then null else ((($figure.median - $base) * 1000 / $base) | round / 10) end) as $change
        | {
            scenario: $name,
            figure: $figure,
            verdict: $verdict,
            workItem: ($verdict == "over target" or ($base != null and $figure.median * 100 > $base * (100 + $percent))),
            line: "\($name)\tmedian \($figure.median) \($figure.unit | short)\tprevious \($base // "none")\t\($change // "n/a")%\t\(if $figure.budget == null then "no target" else "\($figure.budget.statistic) \($measuredAgainst) of \($figure.budget.limit) \($figure.unit | short), \($verdict)" end)"
        })
' "$MEASURED" > "$LINES" || internal_error "cannot compare with the previous milestone"

PREVIOUS_NAME="$(jq -r '.milestone // "none"' "$PREVIOUS")"
echo "bench.sh: release report of $HOST against the previous milestone $PREVIOUS_NAME (figures never fail the run)"
jq -r '.[] | "\(.line)\(if .workItem then "\tWORK ITEM" else "" end)"' "$LINES"
WORK_ITEMS="$(jq '[.[] | select(.workItem)] | length' "$LINES")"
[[ "$WORK_ITEMS" -eq 0 ]] || echo "bench.sh: $WORK_ITEMS figure(s) need a work item: over target, or more than ${WORK_ITEM_PERCENT}% worse than $PREVIOUS_NAME"

if [[ -s "$WORK/failed" ]]; then
    sed 's/^/bench.sh: FAILED /' "$WORK/failed" >&2
    echo "bench.sh: a scenario's functional check failed; nothing was recorded" >&2
    exit 70
fi

if [[ -n "$DESTINATION" ]]; then
    mkdir -p "$HOST_REPORTS" || internal_error "cannot create $HOST_REPORTS"
    RECORDED_AT="${FABRIC_BENCH_RECORDED_AT:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
    COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"
    jq -S --arg host "$HOST" --arg milestone "$MILESTONE" --arg recordedAt "$RECORDED_AT" --arg commit "$COMMIT" \
        --argjson format "$MILESTONE_FORMAT" '
        {
            formatVersion: $format,
            host: $host,
            milestone: $milestone,
            recordedAt: $recordedAt,
            commit: (if $commit == "" then null else $commit end),
            scenarios: .
        }' "$MEASURED" > "$WORK/milestone.json" || internal_error "cannot build the milestone report"
    mv "$WORK/milestone.json" "$DESTINATION" || internal_error "cannot write $DESTINATION"
    echo "bench.sh: recorded $(jq 'length' "$MEASURED") scenario(s) in $DESTINATION"
fi
exit 0
