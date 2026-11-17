"""Row F6's check that each send went out from the store's writer of that moment (`rows_f6.held_store_when_sent`), over
made-up store readings: each lists the writers of one moment between the start and the end of its lsof call, which
takes seconds on a busy Mac. And the proxy's sends of a message are those whose body is that message's text exactly
(`rows_f6.SendProxy.sends_of`)."""

from __future__ import annotations

import threading
import unittest

import rows_f6

AGENT = 66171
APP = 73015


class SenderHeldStore(unittest.TestCase):
    def test_a_hand_over_during_a_slow_reading_is_the_new_owners_send(self) -> None:
        # The app took the store at 3.5 and sent at 3.9; the reading under way from 1.2 to 4.0 listed the agent as it
        # was at its start, and the next one, started at 4.2, lists the app.
        spans = [(0.0, 1.0, {AGENT: "Fabric"}), (1.2, 4.0, {AGENT: "Fabric"}), (4.2, 4.5, {APP: "Fabric"})]

        self.assertTrue(rows_f6.held_store_when_sent(spans, 3.9, APP))

    def test_a_process_no_reading_around_the_send_lists_is_a_stranger(self) -> None:
        spans = [(0.0, 1.0, {AGENT: "Fabric"}), (1.2, 4.0, {AGENT: "Fabric"}), (4.2, 4.5, {AGENT: "Fabric"})]

        self.assertFalse(rows_f6.held_store_when_sent(spans, 3.9, APP))

    def test_a_writer_that_gave_the_store_up_before_the_send_is_a_stranger(self) -> None:
        # The agent last held the store in a reading that ended at 1.0; the readings from 1.2 on list the app alone.
        spans = [(0.0, 1.0, {AGENT: "Fabric"}), (1.2, 1.5, {APP: "Fabric"}), (1.7, 2.0, {APP: "Fabric"}),
                 (2.2, 2.5, {APP: "Fabric"})]

        self.assertFalse(rows_f6.held_store_when_sent(spans, 2.1, AGENT))

    def test_the_owner_of_the_readings_before_and_after_sent(self) -> None:
        spans = [(0.0, 1.0, {APP: "Fabric"}), (1.2, 1.5, {APP: "Fabric"})]

        self.assertTrue(rows_f6.held_store_when_sent(spans, 1.1, APP))


class SendsOfOneMessage(unittest.TestCase):
    def test_a_message_whose_text_starts_with_anothers_is_not_its_send(self) -> None:
        proxy = rows_f6.SendProxy.__new__(rows_f6.SendProxy)
        proxy.lock = threading.Lock()
        proxy.sends = [{"body": "F6 just before the launch", "pid": APP, "status": 200},
                       {"body": "F6 just before the launch after the kill", "pid": 75140, "status": 200}]

        sends = proxy.sends_of("F6 just before the launch")

        self.assertEqual([s["pid"] for s in sends], [APP])


if __name__ == "__main__":
    unittest.main()
