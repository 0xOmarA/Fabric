"""Key commands."""

import time


def deadline(args):
    """The end of the wait."""
    return time.monotonic() + args["timeout_s"]
