"""One real-time site per alternative of every L28 pattern, one per line, so a pattern that loses an alternative
stops reporting its line."""

import asyncio
import time
from time import time
from time import time_ns
from time import monotonic
from time import monotonic_ns
from time import perf_counter
from time import perf_counter_ns
from time import sleep
from asyncio import sleep
from asyncio import wait_for
from asyncio import timeout
from asyncio import timeout_at


async def sites(peer, loop):
    """Every sleep, reading, bounded wait and scheduled callback on the real clock."""
    await asyncio.sleep(0.1)
    time.sleep(0.1)
    started = time.time()
    started_ns = time.time_ns()
    ticks = time.monotonic()
    ticks_ns = time.monotonic_ns()
    counter = time.perf_counter()
    counter_ns = time.perf_counter_ns()
    now = loop.time()
    own = peer._loop.time()
    running = asyncio.get_running_loop().time()
    current = asyncio.get_event_loop().time()
    await asyncio.wait_for(peer.next_event(), 5)
    async with asyncio.timeout(5):
        await peer.next_event()
    async with asyncio.timeout_at(running + 5):
        await peer.next_event()
    loop.call_later(1.0, peer.stop)
    loop.call_at(running + 1.0, peer.stop)
