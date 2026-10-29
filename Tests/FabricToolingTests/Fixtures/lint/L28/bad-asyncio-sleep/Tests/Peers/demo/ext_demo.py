"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    while not peer.seen(args["marker"]):
        await asyncio.sleep(0.1)
    return {}
