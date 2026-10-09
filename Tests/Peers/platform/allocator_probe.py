"""Allocator probe for platform fact F-PN33 (PN 0.2, 1.15): what the system allocator does with memory a process frees.

It reads its own physical footprint with ``/usr/bin/footprint`` (the measure backbone 9.1's footprint budgets name),
allocates 16 MB in 8,000 blocks of 2,000 bytes filled with random bytes (so every page is dirty; CPython hands blocks
over 512 bytes to the system ``malloc``), reads the footprint with the blocks held, frees them all, and reads it
again. It prints the three readings in bytes on one line:

    <before> <held> <after>

``FabricSystemTests`` runs it once in the allocator's default mode and once with ``MallocSpaceEfficient=1``, the
launch-agent plist's setting for the agent role, and compares how much of the 16 MB each keeps after the free.
"""

import os
import subprocess


def footprint():
    """This process's physical footprint in bytes, as ``footprint --pid`` reports it."""
    report = subprocess.run(
        ["/usr/bin/footprint", "--pid", str(os.getpid()), "-f", "bytes", "--noCategories"],
        capture_output=True, text=True, check=True).stdout
    return int(report.split("Footprint: ")[1].split(" ")[0])


def main():
    before = footprint()
    blocks = [os.urandom(2000) for _ in range(8000)]
    held = footprint()
    del blocks
    after = footprint()
    print(before, held, after)


if __name__ == "__main__":
    main()
