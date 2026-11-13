#!/usr/bin/env bash
# Runs rows of docs/ACCEPTANCE.md against the real Fabric.app built from this folder: each row starts its own tuwunel,
# launches the bundle on its own data root, drives it by process id through Accessibility, checks the result from an
# independent side and removes everything it started.
#
# Usage: scripts/acceptance.sh [--only ROW...] [--instance N] [--no-build] [--keep] [--record] [--list]
#
# Run it directly, not inside `q run`: it queues its own bundle build through the machine limiter. Runs with different
# --instance numbers can run at the same time; rows that need notification permission take turns machine-wide.
# Exit status: 0 every row passed, 1 a row failed, 2 the runner could not set up.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PYTHON=/usr/bin/python3
exec "$PYTHON" "$SCRIPT_DIR/acceptance/run.py" "$@"
