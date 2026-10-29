"""The proxy's clocks."""

import asyncio
import time


class RealClock:
    """Wall-clock waiting."""

    def now(self):
        return time.monotonic()

    async def sleep(self, seconds):
        await asyncio.sleep(seconds)
