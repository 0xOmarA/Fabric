"""B30 reads a send frame by frame and fails on each way a send can redraw the list, and its proxy forces each order.

The judgment runs on ticks as `axdrive rows-record` prints them, with no app: a clean send passes; the message leaving
the list for a tick, showing twice, drawing no text, an older message remade or configured again, and older messages
moving twice (down and back up) each fail with the tick named. The proxy's hold runs on its own threads with no server:
in "event first" the send's answer waits for the event's sync answer, in "answer first" the other way round.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b30_send_rows.py
"""

from __future__ import annotations

import copy
import sys
import threading
import time
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b30 as b30  # noqa: E402

OLDER = ["older 28 ab", "older 29 ab", "older 30 ab"]
TEXT = "sent event first ab"


def row(label: str, view: str, y: float, configurations: int = 1, text: bool = True, height: float = 40) -> Dict[str, Any]:
    return {"label": f"Bob, {label}, 10:15 PM", "view": view, "configurations": configurations, "kind": "timeline.message",
            "text": text, "frame": [0.0, y, 800.0, height], "shown": True, "window": 1}


def clean(count: int = 10, arrives: int = 3) -> List[Dict[str, Any]]:
    """`count` ticks of a send whose row arrives at tick `arrives` and pushes the older rows up once."""
    ticks = []
    for number in range(count):
        shift = 40.0 if number >= arrives else 0.0
        rows = [row(words, f"v{i}", 100 + i * 40 + shift) for i, words in enumerate(OLDER)]
        if number >= arrives:
            rows.append(row(TEXT, "vs", 60))
        ticks.append({"tick": number, "at": number / 60, "rows": rows})
    return ticks


class JudgeTests(unittest.TestCase):
    def test_a_clean_send_passes(self) -> None:
        problems, summary = b30.judge(clean(), OLDER, TEXT)
        self.assertEqual(problems, [])
        self.assertIn("moved 1 time", summary)

    def test_the_message_leaving_the_list_for_a_tick_fails(self) -> None:
        ticks = clean()
        ticks[5]["rows"] = [r for r in ticks[5]["rows"] if TEXT not in r["label"]]
        problems, _ = b30.judge(ticks, OLDER, TEXT)
        self.assertTrue(any("tick 5" in p and "is 0 rows" in p for p in problems), problems)

    def test_the_message_twice_fails(self) -> None:
        ticks = clean()
        ticks[4]["rows"].append(row(TEXT, "vt", 100))
        problems, _ = b30.judge(ticks, OLDER, TEXT)
        self.assertTrue(any("tick 4" in p and "is 2 rows" in p for p in problems), problems)

    def test_the_message_without_text_fails(self) -> None:
        ticks = clean()
        ticks[6]["rows"][-1] = row(TEXT, "vs", 60, text=False)
        problems, _ = b30.judge(ticks, OLDER, TEXT)
        self.assertTrue(any("tick 6" in p and "draws no text" in p for p in problems), problems)

    def test_an_older_message_remade_or_configured_again_fails(self) -> None:
        remade, configured = clean(), clean()
        remade[7]["rows"][0] = row(OLDER[0], "other", remade[7]["rows"][0]["frame"][1])
        configured[8]["rows"][1] = row(OLDER[1], "v1", configured[8]["rows"][1]["frame"][1], configurations=2)
        self.assertTrue(any("got another row view" in p for p in b30.judge(remade, OLDER, TEXT)[0]))
        self.assertTrue(any("configured again" in p for p in b30.judge(configured, OLDER, TEXT)[0]))

    def test_older_messages_moving_down_and_back_fail(self) -> None:
        ticks = clean()
        for tick in ticks[5:7]:
            for one in tick["rows"]:
                one["frame"][1] -= 40
        problems, _ = b30.judge(ticks, OLDER, TEXT)
        self.assertTrue(any("moved 3 times" in p for p in problems), problems)

    def test_a_message_that_never_shows_fails(self) -> None:
        ticks = clean(arrives=99)
        problems, _ = b30.judge(ticks, OLDER, TEXT)
        self.assertIn("the sent message never showed", problems)


class ProxyOrderTests(unittest.TestCase):
    """The proxy's hold and hand-over, driven by threads standing in for the app's requests."""

    def proxy(self, order: str) -> b30.SendOrderProxy:
        proxy = object.__new__(b30.SendOrderProxy)
        proxy.lock = threading.Condition()
        proxy.order, proxy.event, proxy.text, proxy.delivered = None, None, None, {}
        proxy.expect(order)
        return proxy

    def run_order(self, order: str) -> Dict[str, float]:
        proxy = self.proxy(order)
        answer = b'{"event_id": "$e1"}'
        sync = b'{"rooms": {"join": {"!r": {"timeline": {"events": [{"event_id": "$e1"}]}}}}}'

        def send() -> None:
            proxy.hold("PUT", "/_matrix/client/v3/rooms/!r/send/m.room.message/t1", 200, answer)
            proxy.handed("PUT", "/_matrix/client/v3/rooms/!r/send/m.room.message/t1", answer)

        def synced() -> None:
            with proxy.lock:
                proxy.lock.wait_for(lambda: proxy.event is not None, 5)
            proxy.hold("GET", "/_matrix/client/v3/sync", 200, sync)
            proxy.handed("GET", "/_matrix/client/v3/sync", sync)

        threads = [threading.Thread(target=send), threading.Thread(target=synced)]
        original = b30.HOLD
        b30.HOLD = 0.05
        try:
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join(10)
        finally:
            b30.HOLD = original
        return proxy.delivered

    def test_event_first_hands_the_event_before_the_answer(self) -> None:
        delivered = self.run_order("event first")
        self.assertLess(delivered["event"], delivered["answer"])

    def test_answer_first_hands_the_answer_before_the_event(self) -> None:
        delivered = self.run_order("answer first")
        self.assertLess(delivered["answer"], delivered["event"])

    def test_a_sync_that_carries_the_event_before_the_send_answer_is_read_by_its_text(self) -> None:
        # The server's long-poll sync answers as soon as the event is stored, and can pass through the proxy before the
        # send's answer does: it is the only sync that carries the event.
        for order in ("answer first", "event first"):
            proxy = self.proxy(order)
            proxy.text = "sent " + order + " ab12"
            answer = b'{"event_id": "$e1"}'
            sync = ('{"rooms": {"join": {"!r": {"timeline": {"events": [{"event_id": "$e1", "content": {"body": "sent '
                    + order + ' ab12"}}]}}}}}').encode()
            synced = threading.Event()

            def early_sync() -> None:
                proxy.hold("GET", "/_matrix/client/v3/sync", 200, sync)
                proxy.handed("GET", "/_matrix/client/v3/sync", sync)
                synced.set()

            def send() -> None:
                time.sleep(0.1)
                proxy.hold("PUT", "/_matrix/client/v3/rooms/!r/send/m.room.message/t1", 200, answer)
                proxy.handed("PUT", "/_matrix/client/v3/rooms/!r/send/m.room.message/t1", answer)

            threads = [threading.Thread(target=early_sync), threading.Thread(target=send)]
            original = b30.HOLD
            b30.HOLD = 0.05
            try:
                for thread in threads:
                    thread.start()
                for thread in threads:
                    thread.join(10)
            finally:
                b30.HOLD = original
            self.assertEqual(sorted(proxy.delivered), ["answer", "event"], order)
            first = min(proxy.delivered, key=proxy.delivered.get)
            self.assertEqual(first, order.split()[0], order)

    def test_without_an_order_nothing_is_held(self) -> None:
        proxy = self.proxy("event first")
        proxy.expect(None)
        started = time.monotonic()
        proxy.hold("PUT", "/_matrix/client/v3/rooms/!r/send/m.room.message/t1", 200, b'{"event_id": "$e"}')
        self.assertLess(time.monotonic() - started, 0.5)
        self.assertEqual(proxy.delivered, {})


if __name__ == "__main__":
    unittest.main()
