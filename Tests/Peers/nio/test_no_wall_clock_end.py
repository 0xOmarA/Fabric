"""Unit checks that no SAS verification of a peer ends by the wall clock (``peer.NO_WALL_CLOCK_END``): nio drops a flow
with no event for a minute, or older than five, at every sync and tells the other side ``m.timeout``; the tests move
time themselves, and on a busy Mac a minute of real time passed between two steps of a flow (23 November, 01:28).
Importing the peer lifts those limits; a flow begun and last moved at the earliest time Python knows is still live and
kept.

Run by FabricToolingTests (``NioPeerUnitCheckTests``) with the shared venv's Python. Nothing here waits or reads
the clock: the flow's times are set back to ``datetime.min`` instead.
"""

import types
import unittest
from datetime import datetime

import peer  # noqa: F401 - importing the peer is what lifts nio's limits
from nio.crypto.device import OlmDevice
from nio.crypto.olm_machine import Olm
from nio.crypto.sas import Sas


def aged_flow():
    """A SAS of the peer with the Mac begun and last moved at ``datetime.min``, older than any limit of nio's."""
    mac = OlmDevice("@alice:example.org", "MACDEVICE", {"ed25519": "macsigningkey", "curve25519": "macidentitykey"})
    flow = Sas("@alice:example.org", "PEERDEVICE", "peersigningkey", mac, transaction_id="txn-aged")
    flow.creation_time = datetime.min
    flow._last_event_time = flow.creation_time
    return flow


class NoWallClockEndChecks(unittest.TestCase):
    def test_a_flow_without_an_event_for_ages_has_not_timed_out(self):
        flow = aged_flow()

        timed_out = flow.timed_out

        self.assertFalse(timed_out)
        self.assertFalse(flow.canceled)

    def test_a_sync_keeps_the_aged_flow_and_cancels_nothing(self):
        flow = aged_flow()
        olm = types.SimpleNamespace(
            key_verifications={"txn-aged": flow}, outgoing_to_device_messages=[], user_id="@alice:example.org",
            _max_sas_life=Olm._max_sas_life)

        expired = Olm.clear_verifications(olm)

        self.assertEqual(expired, [])
        self.assertEqual(list(olm.key_verifications), ["txn-aged"])
        self.assertEqual(olm.outgoing_to_device_messages, [])


if __name__ == "__main__":
    unittest.main()
