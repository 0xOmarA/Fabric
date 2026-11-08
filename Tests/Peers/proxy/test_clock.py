"""Unit checks of the proxy's clocks: the virtual clock's checkpoint table behind virtual ages and the virtual ``Date``,
and the real clock's waits.

Run by FabricToolingTests (``ProxyUnitCheckTests``) with the shared venv's Python: ``python -I -m unittest discover``.
The wall clock is a scripted one, and the real clock's monotonic clock and sleep are replaced inside ``clock`` by
scripted ones that record what the clock asked for, so nothing here reads or waits on real time (lint L28).
"""

import asyncio
import types
import unittest
from unittest import mock

import clock as clock_module
from clock import RealClock, VirtualClock


class ScriptedWall:
    """A wall clock that stands where the test puts it; entering the next millisecond moves it there."""

    def __init__(self, milliseconds):
        self.milliseconds = milliseconds
        self.entered = 0

    def now_milliseconds(self):
        return self.milliseconds

    def enter_next_millisecond(self):
        self.milliseconds += 1
        self.entered += 1
        return self.milliseconds


class CheckpointTableTests(unittest.TestCase):
    def test_event_stamped_before_an_advance_ages_by_it_and_one_stamped_after_does_not(self):
        # Arrange
        wall = ScriptedWall(1_700_000_000_500)
        clock = VirtualClock(wall=wall)
        before = wall.milliseconds

        # Act
        clock.advance(90)
        after = wall.milliseconds
        clock.advance(30)

        # Assert
        self.assertEqual(clock.age_milliseconds(before), 120_000)
        self.assertEqual(clock.age_milliseconds(after), 30_000)
        self.assertEqual(wall.entered, 2)

    def test_event_stamped_in_the_millisecond_an_advance_began_counts_as_before_it(self):
        # Arrange
        wall = ScriptedWall(2_000)
        clock = VirtualClock(wall=wall)
        stamped_in_the_same_millisecond = wall.milliseconds

        # Act
        clock.advance(10)

        # Assert
        self.assertEqual(clock.age_milliseconds(stamped_in_the_same_millisecond), 10_000)
        self.assertEqual(clock.age_milliseconds(wall.milliseconds), 0)

    def test_real_time_between_advances_counts_as_zero(self):
        # Arrange
        wall = ScriptedWall(5_000)
        clock = VirtualClock(wall=wall)
        clock.advance(1)
        sent = wall.milliseconds + 40_000

        # Act
        wall.milliseconds += 60_000
        clock.advance(2)

        # Assert
        self.assertEqual(clock.age_milliseconds(sent), 2_000)

    def test_event_stamped_before_the_clock_started_was_sent_at_virtual_zero(self):
        # Arrange
        wall = ScriptedWall(9_000)
        clock = VirtualClock(wall=wall)

        # Act
        clock.advance(7)

        # Assert
        self.assertEqual(clock.age_milliseconds(1), 7_000)

    def test_zero_advance_records_no_checkpoint_and_waits_for_no_millisecond(self):
        # Arrange
        wall = ScriptedWall(3_000)
        clock = VirtualClock(wall=wall)

        # Act
        clock.advance(0)
        clock.advance(0.5)

        # Assert
        self.assertEqual(clock.checkpoints(), [{"boundary_milliseconds": 3_001, "virtual_milliseconds": 500}])
        self.assertEqual(wall.entered, 1)


class VirtualDateTests(unittest.TestCase):
    def test_date_is_the_starting_second_plus_whole_virtual_seconds(self):
        # Arrange
        wall = ScriptedWall(1_767_225_600_999)
        clock = VirtualClock(wall=wall)
        start = clock.http_date()

        # Act
        clock.advance(20.9)

        # Assert
        self.assertEqual(start, "Thu, 01 Jan 2026 00:00:00 GMT")
        self.assertEqual(clock.http_date(), "Thu, 01 Jan 2026 00:00:20 GMT")


class ParkedSleeperTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.changed = asyncio.get_running_loop().create_future()
        self.clock = VirtualClock(self.change, wall=ScriptedWall(1_000))

    def change(self):
        if not self.changed.done():
            self.changed.set_result(None)

    async def sleeping(self, deadline, parks=None):
        """Starts a sleeper until ``deadline`` and returns it once the clock registered it (its first change)."""
        sleeper = asyncio.ensure_future(self.clock.sleep_until(deadline, parks))
        await self.changed
        return sleeper

    async def test_sleeper_whose_park_does_not_hold_waits_without_counting_as_parked(self):
        # Arrange
        told_no_news = []
        sleeper = await self.sleeping(30, parks=lambda: bool(told_no_news))
        parked_before = self.clock.parked()

        # Act
        told_no_news.append(True)
        parked_after = self.clock.parked()

        # Assert
        self.assertEqual(parked_before, 0)
        self.assertEqual(parked_after, 1)
        self.assertEqual(self.clock.waiting(), [{"remaining_milliseconds": 30_000}])
        self.assertEqual(self.clock.next_deadline(), 30_000)
        self.assertFalse(sleeper.done())

    async def test_sleeper_without_a_park_counts_as_parked_until_its_deadline_comes(self):
        # Arrange
        sleeper = await self.sleeping(10)
        parked_before = self.clock.parked()

        # Act
        self.clock.advance(10)
        await sleeper

        # Assert
        self.assertEqual(parked_before, 1)
        self.assertEqual(self.clock.parked(), 0)
        self.assertEqual(self.clock.waiting(), [])


class ScriptedMonotonic:
    """A monotonic clock that answers the scripted readings in order, then stays at the last one."""

    def __init__(self, *readings):
        self.readings = list(readings)

    def monotonic(self):
        if len(self.readings) > 1:
            return self.readings.pop(0)
        return self.readings[0]


class RecordedSleeps:
    """A sleep that returns at once and records each duration it was asked for."""

    def __init__(self):
        self.durations = []

    async def sleep(self, seconds):
        self.durations.append(seconds)


def real_clock_waits(monotonic, wait):
    """The durations the real clock slept for while ``wait`` ran on it, with ``monotonic`` as its clock."""
    sleeps = RecordedSleeps()
    with mock.patch.object(clock_module, "time", types.SimpleNamespace(monotonic=monotonic.monotonic)), \
            mock.patch.object(clock_module, "asyncio", types.SimpleNamespace(sleep=sleeps.sleep)):
        asyncio.run(wait(RealClock()))
    return sleeps.durations


class RealClockTests(unittest.TestCase):
    def test_sleep_waits_exactly_the_duration_it_was_given(self):
        # Arrange
        monotonic = ScriptedMonotonic(1_000.0)

        # Act
        durations = real_clock_waits(monotonic, lambda clock: clock.sleep(0.375))

        # Assert
        self.assertEqual(durations, [0.375])

    def test_sleep_waits_only_what_is_left_when_time_passed_before_the_wait(self):
        # Arrange
        monotonic = ScriptedMonotonic(10.0, 10.25)

        # Act
        durations = real_clock_waits(monotonic, lambda clock: clock.sleep(1.0))

        # Assert
        self.assertEqual(durations, [0.75])

    def test_sleep_of_zero_or_less_returns_without_waiting(self):
        # Arrange
        monotonic = ScriptedMonotonic(50.0)

        # Act
        zero = real_clock_waits(monotonic, lambda clock: clock.sleep(0))
        negative = real_clock_waits(monotonic, lambda clock: clock.sleep(-2.5))

        # Assert
        self.assertEqual(zero, [])
        self.assertEqual(negative, [])

    def test_deadline_already_passed_returns_without_waiting(self):
        # Arrange
        monotonic = ScriptedMonotonic(80.0)

        # Act
        durations = real_clock_waits(monotonic, lambda clock: clock.sleep_until(79.5))

        # Assert
        self.assertEqual(durations, [])


if __name__ == "__main__":
    unittest.main()
