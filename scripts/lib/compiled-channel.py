"""Prints the channel an executable was compiled as, read from its code (scripts/bundle.sh, after its build).

Usage: /usr/bin/python3 scripts/lib/compiled-channel.py EXECUTABLE SOURCE

SOURCE is the checkout the executable was built from. `BuildIdentity.channel`'s getter returns the case's index in the
`Channel` enum as a constant; the index is read with otool and named from the enum's cases in SOURCE, the way
scripts/preview/check.py reads the owner's build. Prints `absent` when the executable holds no such getter (a product
that does not link it), `unreadable` when the getter has another shape.
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "preview"))
import check  # noqa: E402  (its channel helpers; importing it starts nothing)


def main(argv: list) -> int:
    if len(argv) != 3:
        print(__doc__, file=sys.stderr)
        return 64
    executable, source = Path(argv[1]), Path(argv[2])
    symbols = subprocess.run(["/usr/bin/nm", "-U", "-j", str(executable)], capture_output=True, text=True,
                             stdin=subprocess.DEVNULL, check=False)
    if symbols.returncode != 0:
        print(f"compiled-channel.py: cannot read the symbols of {executable}: {symbols.stderr.strip()}", file=sys.stderr)
        return 1
    if check.CHANNEL_GETTER not in symbols.stdout.split():
        print("absent")
        return 0
    # `otool -p` disassembles from the getter to the end of the section (30 s on a debug app); only its first lines count.
    otool = subprocess.Popen(["/usr/bin/otool", "-tV", "-p", check.CHANNEL_GETTER, str(executable)],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, stdin=subprocess.DEVNULL)
    head = [line for _, line in zip(range(40), otool.stdout)]
    otool.kill()
    otool.wait()
    index = check.compiled_index("".join(head))
    cases = check.channel_cases(source)
    print(cases[index] if index is not None and 0 <= index < len(cases) else "unreadable")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
