"""Commands of the demo peer."""

from time import monotonic


def started():
    """When the peer started."""
    return monotonic()
