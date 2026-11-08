#!/usr/bin/env bash
# The runner.
export FABRIC_SCRATCH_PATH="$PWD/.build"
export FABRIC_MAX_SERVERS=4
exec swift test
