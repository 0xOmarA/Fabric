#!/bin/bash
# Check source before building. Run from the tree to be tested. A commit hook
# must supply a checkout of the index if the working tree differs from it.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
failed=0

# Keep the candidate check's existing rule for public descriptions.
if git grep --untracked -n -E 'String\(describing: [a-zA-Z.]*\), privacy: \.public' -- Sources; then
    echo "check-source: use a cases: interpolation for a public description" >&2
    failed=1
elif [[ $? -ne 1 ]]; then
    echo "check-source: could not scan Sources" >&2
    failed=1
fi

scripts/gen-strings.rb --check || failed=1
/usr/bin/python3 -I -B scripts/acceptance/rowcheck.py || failed=1
/usr/bin/python3 -I -B scripts/lib/test-read-guard.py tree --no-write || failed=1

exit "$failed"
