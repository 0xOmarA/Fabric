#!/bin/bash
# Installs the peers' Python environment for the tests: matrix-nio, vodozemac, aiortc and the MCP Python SDK with what
# they need, exactly as Tests/Peers/requirements.lock pins them (hash-checked). The harness and the tests run it as
# .tools/venv/bin/python.
#
#   scripts/install-peers.sh                 install exactly Tests/Peers/requirements.lock into .tools/venv
#   scripts/install-peers.sh --venv DIR      the same into DIR (a scratch environment), leaving .tools/venv alone
#   scripts/install-peers.sh --relock        recompile the lock from Tests/Peers/requirements.in first
#
# `uv pip sync` makes the environment hold the lock's packages and nothing else, so a package installed by hand is
# removed. Rows and tests run from .tools/venv: rebuild it only when none is running. The interpreter is the Python 3.13
# uv keeps in .tools/uv-python, and uv's cache is .tools/uv-cache, so nothing is written outside the tools folder.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="$(cd "$ROOT/.tools" && pwd -P)"
HERE="$ROOT/Tests/Peers"
VENV="$TOOLS/venv"
RELOCK=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --venv) VENV="$2"; shift 2 ;;
        --relock) RELOCK=1; shift ;;
        *) echo "install-peers.sh: unknown argument $1" >&2; exit 2 ;;
    esac
done
export UV_CACHE_DIR="$TOOLS/uv-cache"
export UV_PYTHON_INSTALL_DIR="$TOOLS/uv-python"
export UV_PYTHON_PREFERENCE=only-managed
export UV_NO_CONFIG=1

if [[ $RELOCK -eq 1 ]]; then
    uv pip compile --quiet --python 3.13 --python-platform aarch64-apple-darwin --generate-hashes \
        --output-file "$HERE/requirements.lock" "$HERE/requirements.in"
fi

[[ -d "$VENV" ]] || uv venv --quiet --python 3.13 "$VENV"
uv pip sync --quiet --python "$VENV/bin/python" --require-hashes "$HERE/requirements.lock"
"$VENV/bin/python" -I -c 'import nio, vodozemac, aiortc, mcp, yaml; print("peers", nio.__name__, mcp.__name__)'
