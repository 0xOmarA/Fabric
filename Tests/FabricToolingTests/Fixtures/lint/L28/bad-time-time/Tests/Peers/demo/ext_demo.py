"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    return {"now_ms": int(time.time() * 1000)}
