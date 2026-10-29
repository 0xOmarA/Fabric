#!/usr/bin/env bash
# A runner that runs a suite serially outside cost.
COST_SERIAL=(--no-parallel)
run_suite() {
    case "$1" in
        unit) swift test --filter Unit --no-parallel ;;
        cost) swift test "${COST_SERIAL[@]}" ;;
    esac
}
