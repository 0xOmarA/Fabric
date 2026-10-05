#!/usr/bin/env bash
# The benchmark gate (BB 9.1 Law 22, ES 1.10): runs each FabricBench scenario several times in release mode,
# takes the median of the runs' medians and compares it with the committed baseline of this host, and holds
# the median of the runs' budgeted statistic (median, p95 or p99) to the scenario's declared budget.
#
# Usage: scripts/bench.sh [--compare | --record] [options]
#
#   --compare            fail when a gating scenario's median is more than 10% above its baseline, has no
#                        baseline, or exceeds its budget (the default)
#   --record             write the measured medians into the baseline file, unless a gating scenario
#                        exceeds its budget, which fails with nothing written; the change is committed in a
#                        reviewed diff, never by an automated run
#   --scenario NAME      measure only NAME (repeatable); the default is every scenario FabricBench lists
#   --runs N             FabricBench runs per scenario (default 5)
#   --baseline FILE      the baseline file (default .build/benchmarks/baselines/<host>.json)
#   --measurements DIR   do not build or run anything: read the FabricBench reports (*.json, any depth) under
#                        DIR instead; the tests of the gate itself use this
#   --scratch-path DIR   SwiftPM build folder (the FABRIC_SCRATCH_PATH environment value does the same)
#
# A scenario is gating or reporting, as its report says (ES-B18 and ES-B19 report). A reporting scenario that
# exceeds its budget or regresses is printed with "(reported)" and never changes the exit status.
#
# Baseline file: {"formatVersion": 1, "host": "<host>", "scenarios": {"<name>": {"medianNanoseconds": N}}}.
# Environment: FABRIC_BENCH_HOST names the host in the default baseline path, FABRIC_BENCH_BIN uses an existing
# FabricBench binary instead of building one.
# Exit status: 0 gate passed or baseline recorded, 1 gate failed, 64 bad arguments, 70 a tool or a scenario
# failed.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SWIFTPM_CACHE="$REPO_ROOT/.tools/swiftpm-cache"
BASELINE_FORMAT=1
REPORT_FORMAT=2
TOLERANCE_PERCENT=10

usage_error() { echo "bench.sh: $*" >&2; exit 64; }
internal_error() { echo "bench.sh: $*" >&2; exit 70; }

MODE=compare
RUNS=5
BASELINE=""
MEASUREMENTS=""
SCRATCH_PATH="${FABRIC_SCRATCH_PATH:-}"
SCENARIOS=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --compare) MODE=compare; shift ;;
        --record) MODE=record; shift ;;
        --scenario)
            [[ $# -ge 2 ]] || usage_error "--scenario needs a name"
            SCENARIOS+=("$2"); shift 2 ;;
        --runs)
            [[ $# -ge 2 && "$2" =~ ^[1-9][0-9]*$ ]] || usage_error "--runs needs a positive number"
            RUNS="$2"; shift 2 ;;
        --baseline)
            [[ $# -ge 2 ]] || usage_error "--baseline needs a file"
            BASELINE="$2"; shift 2 ;;
        --measurements)
            [[ $# -ge 2 ]] || usage_error "--measurements needs a folder"
            MEASUREMENTS="$2"; shift 2 ;;
        --scratch-path)
            [[ $# -ge 2 ]] || usage_error "--scratch-path needs a folder"
            SCRATCH_PATH="$2"; shift 2 ;;
        *) usage_error "unknown argument $1" ;;
    esac
done

command -v jq >/dev/null 2>&1 || internal_error "required tool jq is missing from PATH"

host_name() {
    local raw="${FABRIC_BENCH_HOST:-local}"
    echo "$raw" | tr -c 'A-Za-z0-9._\n-' '-'
}
HOST="$(host_name)"
[[ -n "$BASELINE" ]] || BASELINE="$REPO_ROOT/.build/benchmarks/baselines/$HOST.json"

# A gate with nothing to compare against fails before the scenarios spend minutes running.
if [[ "$MODE" == compare && ! -f "$BASELINE" ]]; then
    echo "bench.sh: no baseline at $BASELINE; record one with scripts/bench.sh --record" >&2
    exit 1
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
BENCH_TMP_ROOT="$REPO_ROOT/.build/bench-tmp"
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

# Run every requested scenario RUNS times, leaving one report per run under $WORK/reports.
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
            "$bin" run "$name" --out "$WORK/reports/$name.$run.json" >&2 || internal_error "scenario $name failed on run $run"
        done
    done
}

if [[ -n "$MEASUREMENTS" ]]; then
    [[ -d "$MEASUREMENTS" ]] || usage_error "no such measurements folder: $MEASUREMENTS"
    REPORTS_DIR="$MEASUREMENTS"
else
    measure
    REPORTS_DIR="$WORK/reports"
fi

# Per scenario: the median of the runs' medians, the gate class, and the budget with the median of the runs'
# figures for its statistic and the verdict on it. Reports in a format this script does not know, or without
# the keys the gate reads, are refused rather than skipped.
REPORT_FILES=()
while IFS= read -r file; do REPORT_FILES+=("$file"); done < <(find "$REPORTS_DIR" -type f -name '*.json' | sort)
[[ ${#REPORT_FILES[@]} -gt 0 ]] || internal_error "no reports under $REPORTS_DIR"

MEASURED="$WORK/measured.json"
jq -s --argjson format "$REPORT_FORMAT" '
    def middle($values):
        ($values | sort) as $sorted
        | ($sorted | length) as $count
        | if $count % 2 == 1 then $sorted[($count - 1) / 2]
          else (($sorted[$count / 2 - 1] + $sorted[$count / 2]) / 2 | floor) end;
    def statisticKey: {median: "medianNanoseconds", p95: "p95Nanoseconds", p99: "p99Nanoseconds"}[.statistic];
    def wellFormed:
        .formatVersion == $format
        and (.scenario | type == "string")
        and (.medianNanoseconds | type == "number")
        and (.gateClass == "gating" or .gateClass == "reporting")
        and (
            if .budget == null then .gateClass == "gating"
            else
                (.budget.limitNanoseconds | type == "number")
                and (.budget | statisticKey) != null
                and (.[.budget | statisticKey] | type == "number")
            end);
    if all(.[]; wellFormed)
    then
        group_by(.scenario)
        | map(
            . as $runs
            | $runs[0] as $first
            | if all($runs[]; .gateClass == $first.gateClass and .budget == $first.budget) | not
              then error("reports of \($first.scenario) disagree on gateClass or budget") else . end
            | ($first.budget) as $budget
            | {
                key: $first.scenario,
                value: {
                    medianNanoseconds: middle($runs | map(.medianNanoseconds)),
                    runs: ($runs | length),
                    gateClass: $first.gateClass,
                    budget: (
                        if $budget == null then null
                        else
                            middle($runs | map(.[$budget | statisticKey])) as $measured
                            | $budget + {
                                measuredNanoseconds: $measured,
                                verdict: (if $measured > $budget.limitNanoseconds then "OVER BUDGET" else "within budget" end)
                            }
                        end)
                }
            })
        | from_entries
    else error("a report is not formatVersion \($format) with scenario, medianNanoseconds, gateClass and a budget its statistic can be read for") end
' "${REPORT_FILES[@]}" > "$MEASURED" || internal_error "cannot read the reports under $REPORTS_DIR"

# Prints one line per budgeted scenario and returns 1 when a gating scenario is over its budget. A reporting
# scenario over its budget is printed with "(reported)" and does not change the result.
report_budgets() {
    jq -r 'to_entries[] | select(.value.budget != null) | .key as $name | .value | .budget as $budget
        | "\($name)\tbudget \($budget.statistic) \($budget.limitNanoseconds) ns\tmeasured \($budget.measuredNanoseconds) ns\t\($budget.verdict)\(if $budget.verdict != "within budget" and .gateClass == "reporting" then " (reported)" else "" end)"' "$MEASURED"
    jq -e 'all(.[]; .gateClass == "reporting" or .budget == null or .budget.verdict == "within budget")' "$MEASURED" >/dev/null
}

record() {
    if ! report_budgets; then
        echo "bench.sh: gate failed: a gating scenario exceeds its budget; nothing was recorded" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$BASELINE")" || internal_error "cannot create $(dirname "$BASELINE")"
    local previous="$WORK/previous.json"
    if [[ -f "$BASELINE" ]]; then
        cp "$BASELINE" "$previous"
    else
        echo '{"scenarios": {}}' > "$previous"
    fi
    jq -S --slurpfile measured "$MEASURED" --arg host "$HOST" --argjson format "$BASELINE_FORMAT" '
        {
            formatVersion: $format,
            host: $host,
            scenarios: ((.scenarios // {}) + ($measured[0] | map_values({medianNanoseconds})))
        }' "$previous" > "$WORK/baseline.json" || internal_error "cannot build the baseline"
    mv "$WORK/baseline.json" "$BASELINE" || internal_error "cannot write $BASELINE"
    echo "bench.sh: recorded $(jq 'length' "$MEASURED") scenario(s) in $BASELINE"
}

# Compares each measured scenario with the baseline and its budget: a table on standard output, and a
# non-zero exit when a gating scenario is more than TOLERANCE_PERCENT above its baseline, has none, or
# exceeds its budget. Reporting scenarios are printed with "(reported)" and never fail.
compare() {
    [[ -f "$BASELINE" ]] || {
        echo "bench.sh: no baseline at $BASELINE; record one with scripts/bench.sh --record" >&2
        exit 1
    }
    jq -e --argjson format "$BASELINE_FORMAT" '.formatVersion == $format and (.scenarios | type == "object")' "$BASELINE" >/dev/null \
        || internal_error "$BASELINE is not a formatVersion $BASELINE_FORMAT baseline"
    local verdicts="$WORK/verdicts.json"
    jq --slurpfile baseline "$BASELINE" --argjson tolerance "$TOLERANCE_PERCENT" '
        to_entries
        | map(
            .key as $name
            | .value.medianNanoseconds as $measured
            | .value.gateClass as $class
            | ($baseline[0].scenarios[$name].medianNanoseconds // null) as $base
            | (
                if $base == null then "no baseline"
                elif $measured * 100 > $base * (100 + $tolerance) then "REGRESSION"
                else "ok" end) as $verdict
            | {
                scenario: $name,
                measured: $measured,
                baseline: $base,
                gateClass: $class,
                verdict: $verdict,
                label: (if $verdict != "ok" and $class == "reporting" then "\($verdict) (reported)" else $verdict end),
                changePercent: (if $base == null or $base == 0 then null else ((($measured - $base) * 1000 / $base) | round / 10) end)
            })
    ' "$MEASURED" > "$verdicts" || internal_error "cannot compare against $BASELINE"
    jq -r '.[] | "\(.scenario)\tbaseline \(.baseline // "none") ns\tmeasured \(.measured) ns\t\(.changePercent // "n/a")%\t\(.label)"' "$verdicts"
    local within_budget=0
    report_budgets || within_budget=1
    if [[ $within_budget -eq 0 ]] && jq -e 'all(.[]; .gateClass == "reporting" or .verdict == "ok")' "$verdicts" >/dev/null; then
        return 0
    fi
    echo "bench.sh: gate failed: a gating scenario is more than ${TOLERANCE_PERCENT}% above its baseline, has none, or exceeds its budget" >&2
    exit 1
}

case "$MODE" in
    record) record ;;
    compare) compare ;;
esac
