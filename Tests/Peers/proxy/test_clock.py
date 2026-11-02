"""Unit checks of the virtual clock's server time: the checkpoint table behind virtual ages and the virtual ``Date``.

Run by FabricToolingTests (``ProxyUnitCheckTests``) with the shared venv's Python: ``python -I -m unittest discover``.
The wall clock is a scripted one, so nothing here reads or waits on real time (lint L28).
"""

import unittest

from clock import VirtualClock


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


if __name__ == "__main__":
    unittest.main()
