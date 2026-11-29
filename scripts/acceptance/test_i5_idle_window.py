"""Row I5's start of an idle window (`rows_i4_i5.idle_window_opens`): the window opens only once the new owner's take-over
is behind it, with its own long poll open and no earlier owner's poll still held at the proxy. On develop e6cc887e9 the
window opened at the instant the agent took the account: the quit app's last long poll, still open at the proxy until
the server answered it, counted as the owner's, so the agent's take-over reads, its CPU and a second open poll fell
inside the window. Every exchange is made by hand with its arrival time; nothing waits on real time and no proxy runs.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_i5_idle_window.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_i4_i5  # noqa: E402
from rows_i4_i5 import LIST_REST_SECONDS, Exchange, QUIET_SECONDS, idle_window_opens, names_changed_lists  # noqa: E402

SYNC = "/_matrix/client/v3/sync"
TAKE_OVER = ["/_matrix/client/versions", "/_matrix/client/v3/capabilities", "/_matrix/client/v1/auth_metadata",
             "/_matrix/client/v1/media/config", "/_matrix/client/v3/room_keys/version"]


def exchange(path: str, arrived: float, answered: Optional[float] = None) -> Exchange:
    """A GET of `path` that arrived at `arrived` and, unless None, was answered at `answered`."""
    made = Exchange("GET", path)
    made.arrived = arrived
    made.answered = answered
    return made


def opens(exchanges: List[Exchange], owned_since: float, now: float) -> bool:
    """`idle_window_opens` over `exchanges` as the proxy would list them at `now`."""
    in_flight = [e for e in exchanges if e.arrived <= now and (e.answered is None or e.answered > now)]
    recent = [e for e in exchanges if now - QUIET_SECONDS <= e.arrived <= now]
    changed = [e.answered for e in exchanges if e.lists_changed and e.answered is not None and e.answered <= now]
    return idle_window_opens(in_flight, recent, owned_since, now, max(changed, default=None))


class IdleWindowStartTests(unittest.TestCase):
    def test_a_quit_apps_poll_held_at_the_proxy_keeps_the_window_shut_until_the_server_answers_it(self) -> None:
        # The app's last long poll went out at 90 and the app quit at 100; the agent took the account at 100 and its own
        # poll went out at 101. Until the server answers the app's poll at its 30 s timeout (120), it is not idle.
        dead = exchange(SYNC, 90.0, answered=120.0)
        own = exchange(SYNC, 101.0, answered=131.0)
        later = exchange(SYNC, 131.0)
        exchanges = [dead, own, later]
        self.assertFalse(opens(exchanges, owned_since=100.0, now=100.5))
        self.assertFalse(opens(exchanges, owned_since=100.0, now=119.0))
        self.assertTrue(opens(exchanges, owned_since=100.0, now=121.0))

    def test_the_take_over_reads_are_behind_the_window(self) -> None:
        # The agent took the account at 100, made its take-over reads at 101 to 103 and its first long poll at 101: the
        # window waits 20 s after the last of them, and never opens in the first 20 s of the ownership.
        exchanges = [exchange(path, 101.0 + index * 0.5, answered=101.2 + index * 0.5) for index, path in enumerate(TAKE_OVER)]
        exchanges.append(exchange(SYNC, 101.0))
        self.assertFalse(opens(exchanges, owned_since=100.0, now=110.0))
        self.assertFalse(opens(exchanges, owned_since=100.0, now=122.0))
        self.assertTrue(opens(exchanges, owned_since=100.0, now=123.1))

    def test_an_owner_with_only_its_own_poll_open_opens_the_window_twenty_seconds_after_taking_the_account(self) -> None:
        own = exchange(SYNC, 101.0)
        self.assertFalse(opens([own], owned_since=100.0, now=119.9))
        self.assertTrue(opens([own], owned_since=100.0, now=120.0))

    def test_no_window_without_a_long_poll_of_the_owner_open(self) -> None:
        answered = exchange(SYNC, 101.0, answered=105.0)
        self.assertFalse(opens([answered], owned_since=100.0, now=130.0))

    def test_a_sync_answer_that_changed_a_device_list_keeps_the_window_shut_until_its_key_query_is_due(self) -> None:
        # The frame helper's probe (1129-070913-5252): the agent owns from 100; a sync answered at 106 names alice in
        # device_lists.changed; the app rests her list, read under a minute before, and asks for her keys with the first
        # batch past the minute, about 62 s later. Without that answer the window would open at 126.
        own = exchange(SYNC, 101.0, answered=106.0)
        own.lists_changed = True
        later = exchange(SYNC, 106.0)
        exchanges = [own, later]
        self.assertFalse(opens(exchanges, owned_since=100.0, now=126.0))
        self.assertFalse(opens(exchanges, owned_since=100.0, now=106.0 + LIST_REST_SECONDS - 0.5))
        self.assertTrue(opens(exchanges, owned_since=100.0, now=106.0 + LIST_REST_SECONDS))
        self.assertGreater(LIST_REST_SECONDS, 62.0)

    def test_a_sync_answer_names_changed_lists_only_when_it_names_someone(self) -> None:
        self.assertTrue(names_changed_lists(b'{"next_batch": "s2", "device_lists": {"changed": ["@alice:localhost"]}}'))
        self.assertFalse(names_changed_lists(b'{"next_batch": "s2", "device_lists": {"changed": [], "left": ["@bob:localhost"]}}'))
        self.assertFalse(names_changed_lists(b'{"next_batch": "s2"}'))
        self.assertFalse(names_changed_lists(b"not json"))

    def test_the_settle_step_waits_on_this_rule(self) -> None:
        source = Path(rows_i4_i5.__file__).read_text()
        self.assertIn("return idle_window_opens(proxy.in_flight(), proxy.since(now - QUIET_SECONDS), since, now, proxy.lists_changed_at())",
                      source)
        self.assertIn("exchange.lists_changed = exchange.is_sync and status == 200 and names_changed_lists(payload)", source)


if __name__ == "__main__":
    unittest.main()
