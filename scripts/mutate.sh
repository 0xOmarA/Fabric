#!/usr/bin/env bash
# The breakage runner of PLAN W15.1 (docs/TRACE.md section 15): samples mutants of Sources files, runs the owning
# tests on each mutant and lists every survivor. The work is done by scripts/mutate.py under the system python.
#
# Usage: scripts/mutate.sh [options] [PATH...]
#
#   PATH                  Swift files or folders under Sources/ to sample (every named file is sampled; a folder
#                         gives --files-per-target of its files)
#   --target T            sample the Sources target T (repeatable)
#   --all-targets         sample every target under Sources/
#   --files-per-target N  files sampled per target (default 2)
#   --per-file N          mutants sampled per file, the operators taken in turn (default 1)
#   --seed S              the sampling seed (default 1); the same seed on the same tree picks the same mutants
#   --operators LIST      comma separated operators (default all): delete-statement, negate-condition,
#                         swap-comparison, return-early-or-default, drop-write, skip-cancellation, reorder-awaits
#   --list                print the sampled mutants and exit; nothing is changed, built or run
#   --build-command CMD   shell command that builds a mutant (default: `swift build --build-tests`)
#   --test-command CMD    shell command that runs the owning tests. By default a file of a target with its own
#                         <Target>Tests is owned by that test target, in the suite of scripts/test.sh that runs it;
#                         any other file by what `scripts/affected.py --paths <file>` selects for a change of it.
#                         A `unit` selection runs as `swift test --skip-build --filter <pattern>`, the other suites
#                         as `scripts/test.sh <suite> -- --filter <pattern>`, one after another while they pass; a
#                         file whose tests only an opt-in suite runs is not run, with that reason in the report
#   --scratch-path DIR    SwiftPM build folder of the default commands (inside the repository)
#   --timeout SECONDS     limit of one build or test command (default 1800); a mutant's tests get at most three
#                         times its target's baseline plus 60 s (at least 120 s), and a mutant they outlast is a hang
#   --no-baseline         skip the unmutated build and test run per target
#   --report FILE         the JSON report (default .build/mutate/report.json; inside the repository)
#   --list                (above) refuses while the journal holds a file: run --restore first
#   --restore             put back every file a killed run left with its mutant in it, then exit
#   --root DIR            the repository to mutate (default: the one this script is in)
#
# Each command runs in the repository root with MUTATE_FILE (the mutated file, repository-relative), MUTATE_TARGET,
# MUTATE_SELECTION (the default selection as suite:pattern words, empty with --test-command), MUTATE_RUNNER_PID and
# MUTATE_ROOT set, and TMPDIR inside .build/mutate/tmp.
#
# The journal (.build/mutate/journal/) holds the original of the file a mutant is in, with the mutant's digest. A run,
# --restore, and a signal put a file back only while it still holds that mutant; a file that changed since (edited,
# checked out, merged or deleted) is left as it is and named with its journalled original, and the run stops with 3.
#
# Exit 0 when no mutant survived, 1 when one did (the survivors are listed), 2 when a target's tests failed unmutated
# (its mutants did not run), 3 when the journal holds a file the runner will not touch, 64 for a bad argument or a path
# outside the repository's Sources/, 70 for an internal error; a signal ends the run with 128 plus its number after
# the files are back.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 70
PYTHON="${FABRIC_PYTHON:-/usr/bin/python3}"
[[ -x "$PYTHON" ]] || { echo "mutate: internal error: no python at $PYTHON" >&2; exit 70; }
exec "$PYTHON" -I "$SCRIPT_DIR/mutate.py" "$@"
