"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    await asyncio.wait_for(peer.next_event(), 5)
    return {}
