"""Clocks of the fault proxy's listeners.

Faults that wait (a first-byte delay of 90 seconds, a throttled body, a held response polling the server) wait on
their listener's clock. The real clock sleeps; the virtual clock only moves when the test calls ``advance``, so a
test can prove that a response is withheld for 90 seconds without taking 90 seconds. This file is the only place of
the Python peers that reads or waits on real time (lint L28, docs/TESTING.md section 3).

Waits are deadlines (``sleep_until``), not durations: a loop that waits for step k at ``start + k * step`` is due
at once when the clock is already past it, so one ``advance`` releases every step that came due during it, where a
loop of relative sleeps would release one step per advance.
"""

import asyncio
import heapq
import itertools
import time


class RealClock:
    """Wall-clock waiting."""

    kind = "real"

    def __init__(self, on_change=None):
        self._on_change = on_change

    def now(self):
        return time.monotonic()

    async def sleep(self, seconds):
        await self.sleep_until(self.now() + seconds)

    async def sleep_until(self, deadline):
        remaining = deadline - self.now()
        if remaining > 0:
            await asyncio.sleep(remaining)

    def advance(self, seconds):
        raise ValueError("the real clock cannot be advanced; open the listener with clock virtual")

    def waiting(self):
        return []

    def next_deadline(self):
        """The real clock has no sleepers a test could release: ``None``."""
        return None


class VirtualClock:
    """A clock that moves only through ``advance``.

    Time is kept in whole milliseconds (every duration the proxy waits is one), so deadlines computed as
    ``start + k * step`` compare exactly with the time several advances reached and no step is missed by a rounding
    error. ``on_change`` is called whenever the set of sleepers changes (one registers, one is released or cancelled),
    so the listener wakes the commands that wait on its pending state (``await_pending``, ``await_parked``).
    """

    kind = "virtual"

    def __init__(self, on_change=None):
        self._now = 0
        self._sequence = itertools.count()
        self._waiters = []
        self._on_change = on_change or (lambda: None)

    def now(self):
        return self._now / 1000

    async def sleep(self, seconds):
        await self.sleep_until(self.now() + seconds)

    async def sleep_until(self, deadline):
        due = round(deadline * 1000)
        if due <= self._now:
            return
        future = asyncio.get_running_loop().create_future()
        heapq.heappush(self._waiters, (due, next(self._sequence), future))
        self._on_change()
        try:
            await future
        finally:
            if not future.done():
                future.cancel()
            self._on_change()

    def advance(self, seconds):
        """Moves the clock and releases, in (deadline, registration) order, every sleeper whose deadline came."""
        step = round(seconds * 1000)
        if step < 0:
            raise ValueError("the virtual clock cannot go back")
        self._now += step
        while self._waiters and self._waiters[0][0] <= self._now:
            _, _, future = heapq.heappop(self._waiters)
            if not future.done():
                future.set_result(None)
        self._on_change()

    def _live(self):
        return [due for due, _, future in sorted(self._waiters) if not future.done()]

    def waiting(self):
        return [{"remaining_milliseconds": max(due - self._now, 0)} for due in self._live()]

    def next_deadline(self):
        """Milliseconds from now to the earliest sleeper's deadline, ``None`` when nothing sleeps."""
        live = self._live()
        return max(live[0] - self._now, 0) if live else None
