"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    asyncio.get_running_loop().call_later(1.0, peer.stop)
    return {}
