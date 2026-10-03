#!/usr/bin/env bash
# The benchmark gate (BB 9.1 Law 22, ES 1.10): runs each FabricBench scenario several times in release mode,
# takes the median of the runs' medians and compares it with the committed baseline of this host.
#
# Usage: scripts/bench.sh [--compare | --record] [options]
#
#   --compare            fail when a scenario's median is more than 10% above its baseline, or has no
#                        baseline (the default)
#   --record             write the measured medians into the baseline file; the change is committed in a
#                        reviewed diff, never by an automated run
#   --scenario NAME      measure only NAME (repeatable); the default is every scenario FabricBench lists
#   --runs N             FabricBench runs per scenario (default 5)
#   --baseline FILE      the baseline file (default .build/benchmarks/baselines/<host>.json)
#   --measurements DIR   do not build or run anything: read the FabricBench reports (*.json, any depth) under
#                        DIR instead; the tests of the gate itself use this
#   --scratch-path DIR   SwiftPM build folder (the FABRIC_SCRATCH_PATH environment value does the same)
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
REPORT_FORMAT=1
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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/fabric-bench.XXXXXX")" || internal_error "cannot create a work folder"
trap 'rm -rf "$WORK"' EXIT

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

# The median of the runs' medians per scenario, as {"name": {"medianNanoseconds": N, "runs": R}}. Reports in a
# format this script does not know, or without the keys the gate reads, are refused rather than skipped.
REPORT_FILES=()
while IFS= read -r file; do REPORT_FILES+=("$file"); done < <(find "$REPORTS_DIR" -type f -name '*.json' | sort)
[[ ${#REPORT_FILES[@]} -gt 0 ]] || internal_error "no reports under $REPORTS_DIR"

MEASURED="$WORK/measured.json"
jq -s --argjson format "$REPORT_FORMAT" '
    if all(.[]; .formatVersion == $format and (.scenario | type == "string") and (.medianNanoseconds | type == "number"))
    then
        group_by(.scenario)
        | map(
            (map(.medianNanoseconds) | sort) as $medians
            | ($medians | length) as $count
            | {
                key: .[0].scenario,
                value: {
                    medianNanoseconds: (
                        if $count % 2 == 1 then $medians[($count - 1) / 2]
                        else (($medians[$count / 2 - 1] + $medians[$count / 2]) / 2 | floor) end),
                    runs: $count
                }
            })
        | from_entries
    else error("a report is not formatVersion \($format) with scenario and medianNanoseconds") end
' "${REPORT_FILES[@]}" > "$MEASURED" || internal_error "cannot read the reports under $REPORTS_DIR"

record() {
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

# Compares each measured scenario with the baseline: a table on standard output, and a non-zero exit when
# any scenario is more than TOLERANCE_PERCENT above its baseline or has none.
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
            | ($baseline[0].scenarios[$name].medianNanoseconds // null) as $base
            | {
                scenario: $name,
                measured: $measured,
                baseline: $base,
                verdict: (
                    if $base == null then "no baseline"
                    elif $measured * 100 > $base * (100 + $tolerance) then "REGRESSION"
                    else "ok" end),
                changePercent: (if $base == null or $base == 0 then null else ((($measured - $base) * 1000 / $base) | round / 10) end)
            })
    ' "$MEASURED" > "$verdicts" || internal_error "cannot compare against $BASELINE"
    jq -r '.[] | "\(.scenario)\tbaseline \(.baseline // "none") ns\tmeasured \(.measured) ns\t\(.changePercent // "n/a")%\t\(.verdict)"' "$verdicts"
    if jq -e 'all(.[]; .verdict == "ok")' "$verdicts" >/dev/null; then
        return 0
    fi
    echo "bench.sh: gate failed: a scenario is more than ${TOLERANCE_PERCENT}% above its baseline or has none" >&2
    exit 1
}

case "$MODE" in
    record) record ;;
    compare) compare ;;
esac
