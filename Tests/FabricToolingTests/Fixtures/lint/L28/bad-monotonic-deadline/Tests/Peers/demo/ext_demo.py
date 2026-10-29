"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    deadline = time.monotonic() + args.get("timeout_ms", 30000) / 1000
    while time.monotonic() < deadline:
        await peer.next_event()
    return {}
