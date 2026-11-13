#!/bin/bash
# Installs Synapse for the test harness into .tools/synapse/venv, a Python environment of its own (the peers' .tools/venv
# is left alone). Synapse is a test counterpart only (docs/REQUIREMENTS.md, "Tests may use Element servers"); nothing of
# it reaches the app.
#
#   scripts/install-synapse.sh            install exactly scripts/synapse/requirements.lock (hash-checked)
#   scripts/install-synapse.sh --relock   recompile the lock from scripts/synapse/requirements.in first
#
# The interpreter is the Python 3.13 uv keeps in .tools/uv-python, and uv's cache is .tools/uv-cache, so nothing is
# written outside the tools folder. The harness finds the server at .tools/synapse/venv/bin/python
# (FABRIC_SYNAPSE_PYTHON overrides it).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="$(cd "$ROOT/.tools" && pwd -P)"
HERE="$ROOT/scripts/synapse"
VENV="$TOOLS/synapse/venv"
export UV_CACHE_DIR="$TOOLS/uv-cache"
export UV_PYTHON_INSTALL_DIR="$TOOLS/uv-python"
export UV_PYTHON_PREFERENCE=only-managed
export UV_NO_CONFIG=1

if [[ "${1:-}" == "--relock" ]]; then
    uv pip compile --quiet --python 3.13 --python-platform aarch64-apple-darwin --generate-hashes \
        --output-file "$HERE/requirements.lock" "$HERE/requirements.in"
fi

[[ -d "$VENV" ]] || uv venv --quiet --python 3.13 "$VENV"
# PyPI has no macOS wheel of Synapse, so uv builds it from the source distribution (whose hash the lock holds): Rust,
# through maturin, with the rustup stable toolchain. The build is kept inside the tools folder and away from the
# machine's own cargo settings, which it would otherwise inherit from ~/.cargo/config.toml (cargo reads it as an
# ancestor of the uv cache): a shared target folder outside the repository and an sccache wrapper.
export CARGO_HOME="$TOOLS/cargo-home"
export CARGO_TARGET_DIR="$TOOLS/synapse/target"
export RUSTC_WRAPPER=""
export CARGO_BUILD_RUSTC_WRAPPER=""
export RUSTUP_TOOLCHAIN=stable
uv pip sync --quiet --python "$VENV/bin/python" --require-hashes "$HERE/requirements.lock"
# This Mac's linker leaves the symbol string table of a library with an odd number of indirect symbols 4 bytes off the
# 8-byte alignment dyld demands, and Synapse's extension is such a library ("mis-aligned LINKEDIT string pool" at
# import); align-linkedit.py moves the table and signs the library again. It leaves an aligned library alone.
for library in "$VENV"/lib/python3.13/site-packages/synapse/*.so; do
    /usr/bin/python3 -I "$HERE/align-linkedit.py" "$library"
done
"$VENV/bin/python" -c 'import synapse, authlib; print("synapse", synapse.__version__)'
