#!/usr/bin/env bash
# cost runs each bundle serially (`--no-parallel`); nothing else does.
COST_SERIAL=(--no-parallel)
run_suite() {
    case "$1" in
        unit) swift test --filter Unit ;;
        cost) swift test "${COST_SERIAL[@]}" ;;  # --no-parallel through COST_SERIAL only
    esac
}
