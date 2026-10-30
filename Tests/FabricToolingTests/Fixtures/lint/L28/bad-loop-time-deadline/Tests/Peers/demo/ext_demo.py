"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    deadline = asyncio.get_running_loop().time() + float(args.get("timeout_s", 30))
    while not peer.seen(args["marker"]):
        if asyncio.get_running_loop().time() > deadline:
            raise TimeoutError("no marker")
        await peer.next_event()
    return {}
