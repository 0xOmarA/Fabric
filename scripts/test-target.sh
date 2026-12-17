#!/usr/bin/env bash
# Build and run only the test targets named on the command line.
exec "$(dirname "$0")/test.sh" targets "$@"
