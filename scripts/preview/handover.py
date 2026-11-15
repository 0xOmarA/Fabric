"""Writes the head of the note that goes with a build for the owner (HANDOVER.md, scripts/preview.sh).

Usage: /usr/bin/python3 -I scripts/preview/handover.py APP CHANNEL COMMIT OUT [--proof]

The note starts with what the bundle is, read from the bundle itself: its channel, display name and bundle identifier,
its version and build ID, and the commit it was built from. The lead's own text follows below it. It refuses (exit 1,
writing nothing) a bundle whose identifier or display name is not CHANNEL's (Packaging/Identity.plist beside this
script's checkout), so a note never names one app while the bundle is another.

Exit status: 0 written, 1 refused, 64 bad arguments.
"""

from __future__ import annotations

import plistlib
import sys
from pathlib import Path
from typing import List

REPO = Path(__file__).resolve().parent.parent.parent
# The real channels a note may name, and what the owner calls each.
CHANNELS = {"release": "the owner's app", "development": "the development app, not the owner's"}


def expected_names(channel: str) -> tuple:
    """The bundle identifier and display name Packaging/Identity.plist gives `channel`."""
    with open(REPO / "Packaging" / "Identity.plist", "rb") as handle:
        entry = plistlib.load(handle)["Bundles"][channel]
    return entry["BundleIdentifier"], entry["DisplayName"]


def head(info: dict, channel: str, commit: str, proof: bool) -> str:
    """The note's first lines for a bundle of `info` built as `channel` from `commit`."""
    title = "NOT FOR USE: a proof of the build pipeline" if proof else f"Fabric for the owner: {info.get('CFBundleDisplayName')}"
    return "\n".join([
        f"# {title}",
        "",
        f"- Channel: **{channel}** ({CHANNELS[channel]})",
        f"- Name: **{info.get('CFBundleDisplayName')}**",
        f"- Bundle identifier: `{info.get('CFBundleIdentifier')}`",
        f"- Version {info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')}), build ID {info.get('FabricBuildID')}",
        f"- Commit `{commit}`",
        "",
    ])


def main(argv: List[str]) -> int:
    proof = "--proof" in argv
    argv = [argument for argument in argv if argument != "--proof"]
    if len(argv) != 4 or argv[1] not in CHANNELS:
        print(__doc__, file=sys.stderr)
        return 64
    app, channel, commit, out = Path(argv[0]), argv[1], argv[2], Path(argv[3])
    with open(app / "Contents" / "Info.plist", "rb") as handle:
        info = plistlib.load(handle)
    identifier, display = expected_names(channel)
    if info.get("CFBundleIdentifier") != identifier or info.get("CFBundleDisplayName") != display:
        print(f"handover.py: the bundle is {info.get('CFBundleIdentifier')} ({info.get('CFBundleDisplayName')!r}), not the "
              f"{channel} channel's {identifier} ({display!r}); no note written", file=sys.stderr)
        return 1
    out.write_text(head(info, channel, commit, proof))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
