#!/usr/bin/env bash
# The gate of a build in one command: the rows of gate-plan.txt in the plan's order, each run exactly as the lead
# runs a row, stopping at the first row whose output names the system's password list (scripts/acceptance/gate.py).
#
# Usage: scripts/acceptance/gate.sh [--dry] [--with-notifications] [--instance 9] [--keep]
# Never passes --may-come-forward: the three rows with a front part are run again by hand with it.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec /usr/bin/python3 "$SCRIPT_DIR/gate.py" "$@"
