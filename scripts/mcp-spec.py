"""Pins the MCP schemas agent access is tested against (AA 17, CR-W12-56).

Usage: python -I scripts/mcp-spec.py <folder>

The folder (.tools/mcp-spec) holds schema.json and schema.ts of the three revisions Fabric serves, taken from
specification commit 80041ab of modelcontextprotocol/modelcontextprotocol. A file that is missing is fetched from
that commit; every file must then have its pinned SHA-256, or the run fails naming it. Nothing else is written.
"""

import hashlib
import sys
import urllib.request
from pathlib import Path

COMMIT = "80041ab0a139a8f4fb3adbc99f7ae9113ea59671"
PINNED = {
    "2026-07-28/schema.json": "ef70b61f99b6d2e5e3b46863822eab08dff6a45bedc7a08914e0e5b133f40203",
    "2026-07-28/schema.ts": "742750af0bb8c716e7030c4977c992b55d1adc4407e9e66997db5846baedc2cd",
    "2025-11-25/schema.json": "268a5f82ba70fd7e4b6dc4aa1e64f116f74b4d0edcb69dc046829c79dd4e97e7",
    "2025-11-25/schema.ts": "e74b56e73b2e37bdb595f74ba22e428ad7f07aa3519355ba661d681298ed38ac",
    "2025-06-18/schema.json": "af845e7e5b9d27107d1690f0936022546177a1403e63ffb11470135b296a2e01",
    "2025-06-18/schema.ts": "7d7f4cc6f3adb76e3fd5e1eee6bab8b1e183cfaf719da66d2aa5661737ca9539",
}
SOURCE = "https://raw.githubusercontent.com/modelcontextprotocol/modelcontextprotocol/{commit}/schema/{name}"


def main():
    folder = Path(sys.argv[1])
    for name, digest in PINNED.items():
        path = folder / name
        if not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            try:
                with urllib.request.urlopen(SOURCE.format(commit=COMMIT, name=name), timeout=60) as response:
                    data = response.read()
            except OSError as error:
                print(f"mcp-spec: cannot fetch {name} at {COMMIT[:7]}: {error}", file=sys.stderr)
                return 1
            if hashlib.sha256(data).hexdigest() != digest:
                print(f"mcp-spec: {name} fetched at {COMMIT[:7]} does not have its pinned SHA-256", file=sys.stderr)
                return 1
            path.write_bytes(data)
        if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            print(f"mcp-spec: {path} does not have its pinned SHA-256", file=sys.stderr)
            return 1
    (folder / "COMMIT").write_text(COMMIT + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
