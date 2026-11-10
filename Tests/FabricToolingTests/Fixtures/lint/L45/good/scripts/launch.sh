#!/usr/bin/env bash
# open -n "$app" in a comment opens nothing.
open -g -n "$1"
echo "cannot open $1"
exec 6>>"$1.lock" || echo "cannot open $1.lock"
