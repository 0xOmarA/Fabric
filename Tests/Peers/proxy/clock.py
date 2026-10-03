"""Clocks of the fault proxy.

Faults that wait (a first-byte delay of 90 seconds, a held response) wait on a clock. The real clock
sleeps; the virtual clock only moves when the test calls ``advance``, so a test can prove that a response
is withheld for 90 seconds without taking 90 seconds.
"""

import asyncio
import heapq
import itertools
import time


class RealClock:
    """Wall-clock waiting."""

    kind = "real"

    def now(self):
        return time.monotonic()

    async def sleep(self, seconds):
        if seconds > 0:
            await asyncio.sleep(seconds)

    def advance(self, seconds):
        raise ValueError("the real clock cannot be advanced; start the proxy with --clock virtual")

    def waiting(self):
        return []


class VirtualClock:
    """A clock that moves only through ``advance``."""

    kind = "virtual"

    def __init__(self):
        self._now = 0.0
        self._sequence = itertools.count()
        self._waiters = []

    def now(self):
        return self._now

    async def sleep(self, seconds):
        if seconds <= 0:
            return
        future = asyncio.get_running_loop().create_future()
        heapq.heappush(self._waiters, (self._now + seconds, next(self._sequence), future))
        await future

    def advance(self, seconds):
        self._now += seconds
        while self._waiters and self._waiters[0][0] <= self._now:
            _, _, future = heapq.heappop(self._waiters)
            if not future.done():
                future.set_result(None)

    def waiting(self):
        return [
            {"remaining_milliseconds": round(max(deadline - self._now, 0.0) * 1000)}
            for deadline, _, future in sorted(self._waiters)
            if not future.done()
        ]
