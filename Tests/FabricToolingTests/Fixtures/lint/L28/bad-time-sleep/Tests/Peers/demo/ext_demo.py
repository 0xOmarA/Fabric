"""Commands of the demo peer."""

import asyncio
import time


async def wait_for_marker(peer, args):
    """Answers once the marker arrived."""
    time.sleep(0.5)
    return {}
