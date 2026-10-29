"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    loop = asyncio.get_running_loop()
    started = loop.time()
    await peer.next_event()
    return {"waited": loop.time() - started}
