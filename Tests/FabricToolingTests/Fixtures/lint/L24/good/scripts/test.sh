#!/usr/bin/env bash
# The runner no longer exports the server cap.
export FABRIC_SCRATCH_PATH="$PWD/.build"
exec swift test
