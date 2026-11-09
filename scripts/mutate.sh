#!/usr/bin/env bash
# The breakage runner of PLAN W15.1 (docs/TRACE.md section 14): samples mutants of Sources files, runs the owning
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
#   --test-command CMD    shell command that runs the owning tests (default: `swift test --skip-build --filter
#                         '^(<Target>Tests)\.'`, the target's own test target)
#   --scratch-path DIR    SwiftPM build folder of the default commands (inside the repository)
#   --timeout SECONDS     limit of one build or test command (default 1800); a mutant's tests get at most three
#                         times its target's baseline plus 60 s (at least 120 s), and a mutant they outlast is a hang
#   --no-baseline         skip the unmutated build and test run per target
#   --report FILE         the JSON report (default .build/mutate/report.json; inside the repository)
#   --restore             put back every file a killed run left changed, then exit
#   --root DIR            the repository to mutate (default: the one this script is in)
#
# Each command runs in the repository root with MUTATE_FILE (the mutated file, repository-relative), MUTATE_TARGET,
# MUTATE_TEST_TARGETS, MUTATE_RUNNER_PID and MUTATE_ROOT set, and TMPDIR inside .build/mutate/tmp. Exit 0 when no
# mutant survived, 1 when one did (the survivors are listed), 2 when a target's tests failed unmutated (its mutants did
# not run), 64 for a bad argument or a path outside the repository's Sources/, 70 for an internal error; a signal ends
# the run with 128 plus its number after the files are back.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 70
PYTHON="${FABRIC_PYTHON:-/usr/bin/python3}"
[[ -x "$PYTHON" ]] || { echo "mutate: internal error: no python at $PYTHON" >&2; exit 70; }
exec "$PYTHON" -I "$SCRIPT_DIR/mutate.py" "$@"
