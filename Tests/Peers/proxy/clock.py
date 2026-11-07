"""Clocks of the fault proxy's listeners.

Faults that wait (a first-byte delay of 90 seconds, a throttled body, a held response polling the server) wait on
their listener's clock. The real clock sleeps; the virtual clock only moves when the test calls ``advance``, so a
test can prove that a response is withheld for 90 seconds without taking 90 seconds. This file is the only place of
the Python peers that reads or waits on real time (lint L28, docs/TESTING.md section 3).

Waits are deadlines (``sleep_until``), not durations: a loop that waits for step k at ``start + k * step`` is due
at once when the clock is already past it, so one ``advance`` releases every step that came due during it, where a
loop of relative sleeps would release one step per advance.

**Server time on the virtual clock.** A listener may answer the times a server's answers carry from its virtual clock
(``set_server_time``): the ``Date`` header (``http_date``: the whole second the listener opened at plus the virtual
seconds since) and ``unsigned.age`` (``age_milliseconds``). An event's age is the virtual time that passed since it
was sent, found through a **checkpoint table**: every advance records the wall-clock millisecond from which it counts
(its boundary) and the virtual time it reached. An event whose ``origin_server_ts`` (the server's wall clock, the same
machine's) is before the first boundary was sent at virtual time 0; otherwise at the virtual time of the last
checkpoint whose boundary is not after it. Real time between advances counts as zero, so an event held for 90 virtual
seconds is 90 seconds old however long the machine took. An advance waits for the wall clock to enter the next
millisecond before it records its boundary (at most one millisecond, the only real wait of the proxy that is not a
``RealClock`` sleep), so an event the server stamped before the advance began is before the boundary and one it
stamped after the advance was answered is not, even within the millisecond the advance began in.

**Parked sleepers.** A sleeper may carry ``parks``, a test of whether it is parked (waiting on something only the test
ends) right now; ``parked`` counts the live sleepers whose test holds, and a sleeper without one always counts. The
virtual long poll's timer carries one: it is live from the poll's start, so its deadline is among the clock's
deadlines, but it counts as parked only while the server has said it has no news (``longpoll.Park``).
"""

import asyncio
import bisect
import email.utils
import heapq
import itertools
import time


class WallClock:
    """The machine's wall clock in whole milliseconds, which tuwunel stamps ``origin_server_ts`` with."""

    def now_milliseconds(self):
        return time.time_ns() // 1_000_000

    def enter_next_millisecond(self):
        """Waits until the wall clock is in the millisecond after the current one and returns that millisecond."""
        boundary = time.time_ns() // 1_000_000 + 1
        while True:
            remaining = boundary * 1_000_000 - time.time_ns()
            if remaining <= 0:
                return boundary
            time.sleep(remaining / 1_000_000_000)


class RealClock:
    """Wall-clock waiting."""

    kind = "real"

    def __init__(self, on_change=None):
        self._on_change = on_change

    def now(self):
        return time.monotonic()

    def http_date(self):
        """The ``Date`` a server would send now."""
        return email.utils.formatdate(time.time(), usegmt=True)

    def age_milliseconds(self, origin_server_ts):
        raise ValueError("ages from the clock need the virtual clock; open the listener with clock virtual")

    async def sleep(self, seconds):
        await self.sleep_until(self.now() + seconds)

    async def sleep_until(self, deadline, parks=None):
        """Sleeps until ``deadline``; ``parks`` is the virtual clock's, which no real sleeper needs."""
        remaining = deadline - self.now()
        if remaining > 0:
            await asyncio.sleep(remaining)

    def advance(self, seconds):
        raise ValueError("the real clock cannot be advanced; open the listener with clock virtual")

    def waiting(self):
        return []

    def parked(self):
        """The real clock has no sleepers a test could release, so none is parked."""
        return 0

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

    def __init__(self, on_change=None, wall=None):
        self._now = 0
        self._sequence = itertools.count()
        self._waiters = []
        self._on_change = on_change or (lambda: None)
        self._wall = wall or WallClock()
        # The whole second the clock started at, which ``http_date`` counts from.
        self._epoch_seconds = self._wall.now_milliseconds() // 1000
        # The checkpoint table: the boundaries of the advances in increasing order and the virtual times they reached.
        self._boundaries = []
        self._reached = []

    def now(self):
        return self._now / 1000

    async def sleep(self, seconds):
        await self.sleep_until(self.now() + seconds)

    async def sleep_until(self, deadline, parks=None):
        """Sleeps until the clock reaches ``deadline``. ``parks`` tells whether the sleeper is parked now (``parked``);
        without it the sleeper is parked until its deadline comes."""
        due = round(deadline * 1000)
        if due <= self._now:
            return
        future = asyncio.get_running_loop().create_future()
        heapq.heappush(self._waiters, (due, next(self._sequence), future, parks))
        self._on_change()
        try:
            await future
        finally:
            if not future.done():
                future.cancel()
            self._on_change()

    def advance(self, seconds):
        """Moves the clock, records the advance's checkpoint (none for a zero step, which moves nothing) and releases,
        in (deadline, registration) order, every sleeper whose deadline came."""
        step = round(seconds * 1000)
        if step < 0:
            raise ValueError("the virtual clock cannot go back")
        if step > 0:
            self._now += step
            self._boundaries.append(self._wall.enter_next_millisecond())
            self._reached.append(self._now)
        while self._waiters and self._waiters[0][0] <= self._now:
            _, _, future, _ = heapq.heappop(self._waiters)
            if not future.done():
                future.set_result(None)
        self._on_change()

    def _live(self):
        return [due for due, _, future, _ in sorted(self._waiters) if not future.done()]

    def waiting(self):
        return [{"remaining_milliseconds": max(due - self._now, 0)} for due in self._live()]

    def parked(self):
        """How many live sleepers are parked now: those without a ``parks`` test and those whose test holds."""
        return sum(1 for _, _, future, parks in self._waiters if not future.done() and (parks is None or parks()))

    def next_deadline(self):
        """Milliseconds from now to the earliest sleeper's deadline, ``None`` when nothing sleeps."""
        live = self._live()
        return max(live[0] - self._now, 0) if live else None

    def http_date(self):
        """The ``Date`` of now on this clock: the second it started at plus the whole virtual seconds since."""
        return email.utils.formatdate(self._epoch_seconds + self._now // 1000, usegmt=True)

    def sent_at(self, origin_server_ts):
        """The virtual time, in milliseconds, at which an event stamped ``origin_server_ts`` was sent."""
        index = bisect.bisect_right(self._boundaries, origin_server_ts)
        return self._reached[index - 1] if index else 0

    def age_milliseconds(self, origin_server_ts):
        """The virtual time that passed since an event stamped ``origin_server_ts`` was sent."""
        return self._now - self.sent_at(origin_server_ts)

    def checkpoints(self):
        """The checkpoint table, oldest first: how many advances it holds is how many moved the clock."""
        return [
            {"boundary_milliseconds": boundary, "virtual_milliseconds": reached}
            for boundary, reached in zip(self._boundaries, self._reached)
        ]
