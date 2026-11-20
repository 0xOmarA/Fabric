"""Remove a dead acceptance runner's agent job while holding its instance lock."""

from __future__ import annotations

import fcntl
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Optional

# An instance's agent job label, the only label the guard may remove.
INSTANCE_LABEL = re.compile(r"app\.fabric\.acceptance\.[0-9]+\.agent")
# The real runner always uses the system launchctl.
LAUNCHCTL = "/bin/launchctl"
# `launchctl print` returns this status for a service absent from the target domain.
SERVICE_NOT_FOUND = 113
# Seconds between ownership or unload checks and the bound for bootout and its probes together.
POLL = 0.2
UNLOAD_TIMEOUT = 15.0


def unload_job(label: str) -> None:
    """Request bootout once and confirm that launchd no longer has the label before the deadline."""
    target = f"gui/{os.getuid()}/{label}"
    deadline = time.monotonic() + UNLOAD_TIMEOUT
    try:
        bootout = subprocess.run([LAUNCHCTL, "bootout", target], capture_output=True, timeout=UNLOAD_TIMEOUT)
        while time.monotonic() < deadline:
            probe = subprocess.run([LAUNCHCTL, "print", target], capture_output=True,
                                   timeout=max(0, deadline - time.monotonic()))
            if probe.returncode == SERVICE_NOT_FOUND:
                return
            if probe.returncode != 0:
                raise RuntimeError(f"could not confirm unload of {target}: launchctl print exited {probe.returncode}: "
                                   f"{os.fsdecode(probe.stderr).strip()}")
            time.sleep(max(0, min(POLL, deadline - time.monotonic())))
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"could not confirm unload of {target} within {UNLOAD_TIMEOUT:g} s: launchctl timed out") from None
    raise RuntimeError(f"could not confirm unload of {target} within {UNLOAD_TIMEOUT:g} s: the job was still loaded "
                       f"(bootout exited {bootout.returncode}: {os.fsdecode(bootout.stderr).strip()})")


def watch_instance(label: str, token_file: Path, token: str, looks: Optional[Path]) -> None:
    """Wait for the runner's lock to be released, then unload its job if this guard still owns the token."""
    if not INSTANCE_LABEL.fullmatch(label):
        raise RuntimeError(f"refusing to guard {label!r}: not an instance's agent label")

    def owns_token() -> bool:
        """Check whether the runner or a new instance owner has retired this guard."""
        try:
            return token_file.read_text() == token
        except FileNotFoundError:
            return False

    def mark(value: str) -> None:
        """Record a look or the start of cleanup for tests that set a marks file."""
        if looks is not None:
            with looks.open("a") as handle:
                handle.write(f"{value}\n")

    with token_file.with_suffix(".lock").open("rb") as lock:
        while True:
            mark("look")
            if not owns_token():
                return
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                time.sleep(POLL)
                continue
            if owns_token():
                mark("gone")
                unload_job(label)
            return


def main(label: str, token_file: str, token: str, looks: str) -> int:
    """Run the guard and report cleanup failures on the runner's stderr."""
    try:
        watch_instance(label, Path(token_file), token, Path(looks) if looks else None)
    except (OSError, RuntimeError) as error:
        print(f"instance guard: {label}: {error}", file=sys.stderr, flush=True)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
