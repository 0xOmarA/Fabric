"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    # asyncio.sleep(1) and time.monotonic() in a comment never count.
    note = "asyncio.sleep(0.1) and loop.time() in a string"
    """A docstring that names time.time() and
    asyncio.get_running_loop().time() over two lines."""
    await peer.clock.sleep(args["seconds"])
    peer.time_left = peer.clock.now()
    event = await peer.next_event()
    return {"event": event, "note": note}
