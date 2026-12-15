"""Remove debug and local symbols from the staging copies before bundle.sh signs them."""

import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import check  # noqa: E402


def trim(app: Path) -> int:
    if not app.parent.name.startswith(".staging.") or app.suffix != ".app":
        print("trim.py: expected a bundle.sh staging directory", file=sys.stderr)
        return 64

    # Both inspections use private symbol names. Check these on the complete
    # inputs as well as running the usual preview checks on the signed bundle.
    check.check_debug_only(app)
    check.check_k1(app, HERE.parents[1])
    if check.failures:
        return 1

    for name in ("MacOS/Fabric", "Helpers/fabric-mcp"):
        subprocess.run(["/usr/bin/xcrun", "strip", "-S", "-x", str(app / "Contents" / name)], check=True)
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(64)
    sys.exit(trim(Path(sys.argv[1]).resolve()))
