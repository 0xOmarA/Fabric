#!/usr/bin/env bash
# open -n "$app" in a comment opens nothing.
open -g -n "$1"
echo "cannot open $1"
exec 6>>"$1.lock" || echo "cannot open $1.lock"
[[ -d "$1" ]] && open -g "$1"
if [[ -n "$2" ]]; then open -gn "$2"; fi
