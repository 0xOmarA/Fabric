"""Unit checks of a listener's virtual long poll (``Listener._long_poll``) against a scripted server.

The server is a stand-in for ``Listener._forward``: each ask the listener makes is recorded and waits for the test to
answer it, so "the server holds the request" and "the server answered at once" are steps the test takes. The
listener's clock is virtual with a scripted wall, so nothing reads or waits on real time (lint L28). Run by
FabricToolingTests (``ProxyUnitCheckTests``) with the shared venv's Python, which has aiohttp.
"""

import asyncio
import json
import types
import unittest

import longpoll
from clock import VirtualClock
from fault_proxy import Catalog, Listener, ProxyHost

SYNC = "/_matrix/client/v3/sync"


class ScriptedWall:
    """A wall clock that moves only to enter the next millisecond."""

    def __init__(self):
        self.milliseconds = 1_000

    def now_milliseconds(self):
        return self.milliseconds

    def enter_next_millisecond(self):
        self.milliseconds += 1
        return self.milliseconds


class ScriptedServer:
    """Stands in for the listener's forwarding: records every ask and answers it when the test says."""

    def __init__(self, listener):
        self.listener = listener
        self.asks = []
        self._answers = []

    async def forward(self, request, context, body, target, strip_ranges=False, query=None):
        answer = asyncio.get_running_loop().create_future()
        self.asks.append(dict(query))
        self._answers.append(answer)
        self.listener.changes.notify()
        try:
            return await answer
        except asyncio.CancelledError:
            self.asks[-1]["cancelled"] = True
            raise

    def answer(self, index, document, status=200):
        self._answers[index].set_result((status, {"Content-Type": "application/json"}, json.dumps(document).encode()))

    async def asked(self, count):
        await self.listener.wait_until(lambda: len(self.asks) >= count)


class VirtualLongPollTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        host = ProxyHost(Catalog(None))
        self.listener = Listener(host, 1, "http://127.0.0.1:9", "virtual", 100, None, ("virtual", None))
        self.listener.clock = VirtualClock(self.listener.changes.notify, wall=ScriptedWall())
        self.server = ScriptedServer(self.listener)
        self.listener._forward = self.server.forward

    def poll(self, since="s1", timeout=30_000):
        query = {"timeout": str(timeout)} if since is None else {"since": since, "timeout": str(timeout)}
        context = types.SimpleNamespace(method="GET", path=SYNC, query=query, token="t")
        return asyncio.ensure_future(self.listener._long_poll(None, context, b"", "http://127.0.0.1:9" + SYNC, timeout))

    async def parked(self):
        await self.listener.wait_until(lambda: len(self.listener.clock.waiting()) == 1)

    async def test_held_poll_answers_at_the_virtual_timeout_with_the_client_since(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        await self.parked()
        self.listener.clock.advance(29.999)
        early = poll.done()

        # Act
        self.listener.clock.advance(0.001)
        await self.server.asked(2)
        self.server.answer(1, {"next_batch": "s7", "rooms": {"join": {}}})
        status, _, payload = await poll

        # Assert
        self.assertFalse(early)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(payload), {"next_batch": "s1", "rooms": {"join": {}}})
        self.assertEqual(
            self.server.asks,
            [{"since": "s1", "timeout": "90000", "cancelled": True}, {"since": "s1", "timeout": "0"}],
        )
        self.assertEqual(self.listener.clock.waiting(), [])

    async def test_empty_wakeup_is_swallowed_and_news_after_it_is_answered_from_the_client_since(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        self.server.answer(0, {"next_batch": "s2"})
        await self.server.asked(2)
        swallowed = poll.done()
        news = {"next_batch": "s3", "rooms": {"leave": {"!r:x": {"timeline": {"events": [{"type": "m.room.member"}]}}}},
                "to_device": {"events": [{"type": "m.dummy", "content": {}}]}}
        third_ask = asyncio.ensure_future(self.server.asked(3))

        # Act
        self.server.answer(1, {"next_batch": "s3", "to_device": {"events": [{"type": "m.dummy", "content": {}}]}})
        await asyncio.wait({poll, third_ask}, return_when=asyncio.FIRST_COMPLETED)
        third_ask.cancel()
        asks = list(self.server.asks)
        if not poll.done():
            self.server.answer(2, news)
        status, _, payload = await poll

        # Assert
        self.assertFalse(swallowed)
        self.assertEqual(
            asks, [{"since": "s1", "timeout": "90000"}, {"since": "s2", "timeout": "90000"}, {"since": "s1", "timeout": "0"}]
        )
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(payload), news)
        self.assertEqual(self.listener.clock.waiting(), [])

    async def test_news_to_the_client_since_goes_to_the_client_as_the_server_sent_it(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        news = {"next_batch": "s2", "to_device": {"events": [{"type": "m.dummy", "content": {}}]}}

        # Act
        self.server.answer(0, news)
        status, _, payload = await poll

        # Assert
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(payload), news)
        self.assertEqual(self.server.asks, [{"since": "s1", "timeout": "90000"}])
        self.assertEqual(self.listener.clock.waiting(), [])

    async def test_news_at_the_timeout_keeps_the_server_token(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        await self.parked()

        # Act
        self.listener.clock.advance(30)
        await self.server.asked(2)
        news = {"next_batch": "s4", "rooms": {"join": {"!r:x": {"timeline": {"events": [{"type": "m.room.message"}]}}}}}
        self.server.answer(1, news)
        _, _, payload = await poll

        # Assert
        self.assertEqual(json.loads(payload), news)

    async def test_server_answering_every_ask_at_once_is_asked_a_bounded_number_of_times(self):
        # Arrange
        poll = self.poll()
        for index in range(longpoll.EMPTY_ANSWER_LIMIT):
            await self.server.asked(index + 1)
            self.server.answer(index, {"next_batch": "s1"})
        await self.parked()
        asks_while_waiting = len(self.server.asks)

        # Act
        self.listener.clock.advance(30)
        await self.server.asked(longpoll.EMPTY_ANSWER_LIMIT + 1)
        self.server.answer(longpoll.EMPTY_ANSWER_LIMIT, {"next_batch": "s5"})
        _, _, payload = await poll

        # Assert
        self.assertEqual(asks_while_waiting, longpoll.EMPTY_ANSWER_LIMIT)
        self.assertEqual(self.server.asks[-1], {"since": "s1", "timeout": "0"})
        self.assertEqual(json.loads(payload), {"next_batch": "s1"})

    async def test_error_from_the_server_goes_to_the_client_at_once(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)

        # Act
        self.server.answer(0, {"errcode": "M_UNKNOWN_POS", "error": "unknown position"}, status=400)
        status, _, payload = await poll

        # Assert
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(payload)["errcode"], "M_UNKNOWN_POS")
        self.assertEqual(len(self.server.asks), 1)

    async def test_initial_sync_asks_again_as_an_initial_sync_and_keeps_the_server_token_at_the_timeout(self):
        # Arrange
        poll = self.poll(since=None)
        await self.server.asked(1)
        self.server.answer(0, {"next_batch": "s6"})
        await self.server.asked(2)
        await self.parked()

        # Act
        self.listener.clock.advance(30)
        await self.server.asked(3)
        self.server.answer(2, {"next_batch": "s8"})
        _, _, payload = await poll

        # Assert
        self.assertEqual(self.server.asks[0], {"timeout": "90000"})
        self.assertEqual(self.server.asks[1], {"timeout": "90000", "cancelled": True})
        self.assertEqual(self.server.asks[2], {"timeout": "0"})
        self.assertEqual(json.loads(payload), {"next_batch": "s8"})


if __name__ == "__main__":
    unittest.main()
