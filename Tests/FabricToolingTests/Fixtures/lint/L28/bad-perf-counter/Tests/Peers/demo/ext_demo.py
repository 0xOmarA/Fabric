"""Commands of the demo peer."""

import time


async def measure(peer, args):
    """Answers with how long the marker took."""
    started = time.perf_counter()
    await peer.marker()
    return {"took_ns": time.perf_counter_ns() - int(started * 1e9)}
