#!/usr/bin/env bash
# open -n "$1" in a comment opens nothing.
open -n "$1"
open -g -n "$1"
echo "cannot open $1"
exec /usr/bin/open -a Terminal "$2"
run open "$3"
cd "$4" && open "$5"
if [[ -n "$6" ]]; then open "$6"; fi
