"""Unit checks of a listener's virtual long poll (``Listener._long_poll``) against a scripted server.

The server is a stand-in for ``Listener._forward``: each ask the listener makes is recorded and waits for the test to
answer it, so "the server holds the request" and "the server answered at once" are steps the test takes. The
listener's clock is virtual with a scripted wall, so nothing reads or waits on real time (lint L28). Every wait ends
when the listener does something else instead (asks, answers the poll, or waits for a ``timeout=0`` answer rather than
parking), so a listener that goes wrong fails a check instead of leaving it waiting. Run by FabricToolingTests
(``ProxyUnitCheckTests``) with the shared venv's Python, which has aiohttp.
"""

import asyncio
import json
import types
import unittest

import longpoll
from clock import VirtualClock
from fault_proxy import Catalog, ControlLoop, Listener, ProxyHost

SYNC = "/_matrix/client/v3/sync"
PRESENCE = "/_matrix/client/v3/presence/@alice:x/status"
KEYS_UPLOAD = "/_matrix/client/v3/keys/upload"
MESSAGES = "/_matrix/client/v3/rooms/!r:x/messages"
UPSTREAM = "http://127.0.0.1:9"
# Alice's own device-list change, the news her sign-in's key uploads write for her parked polls (CR-W13-161).
DEVICE_LIST_NEWS = {"next_batch": "s2", "device_lists": {"changed": ["@alice:x"]}}
# How many turns of the event loop a wait lets pass without its condition before it gives up: every step of the
# listener between two of the test's takes fewer than ten.
IDLE_TURNS = 1_000


async def loop_turns(count):
    """Returns after ``count`` turns of the running event loop: each turn runs every callback that was ready."""
    loop = asyncio.get_running_loop()
    for _ in range(count):
        turn = loop.create_future()
        loop.call_soon(turn.set_result, None)
        await turn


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

    async def forward(self, request, context, body, target, strip_ranges=False, query=None, waits_for_news=False):
        answer = asyncio.get_running_loop().create_future()
        ask = dict(query) if query is not None else {"forwarded": f"{context.method} {context.path}"}
        self.asks.append(ask)
        self._answers.append(answer)
        self.listener.changes.notify()
        try:
            return await answer
        except asyncio.CancelledError:
            ask["cancelled"] = True
            raise

    def answer(self, index, document, status=200):
        self._answers[index].set_result((status, {"Content-Type": "application/json"}, json.dumps(document).encode()))

    async def asked(self, count):
        await self.listener.wait_until(lambda: len(self.asks) >= count)

    def waits_on_a_check(self):
        """Whether an ask with ``timeout=0`` is out and unanswered: the listener waits for the server, not the test."""
        return any(ask.get("timeout") == "0" and not answer.done() for ask, answer in zip(self.asks, self._answers))


class VirtualLongPollTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.host = ProxyHost(Catalog(None))
        self.listener = Listener(self.host, 1, UPSTREAM, "virtual", 100, None, ("virtual", None))
        self.listener.clock = VirtualClock(self.listener.changes.notify, wall=ScriptedWall())
        self.server = ScriptedServer(self.listener)
        self.listener._forward = self.server.forward

    def poll(self, since="s1", timeout=30_000, sync_filter=None):
        query = {"timeout": str(timeout)} if since is None else {"since": since, "timeout": str(timeout)}
        if sync_filter is not None:
            query["filter"] = sync_filter
        context = types.SimpleNamespace(method="GET", path=SYNC, query=query, token="t")
        return asyncio.ensure_future(self.listener._long_poll(None, context, b"", UPSTREAM + SYNC, timeout))

    def request(self, method, path):
        """A request of the client's other than ``/sync`` through the listener, as a task: a key upload (a write) or a
        read of a room's messages."""
        context = types.SimpleNamespace(method=method, path=path, query={}, token="t")
        return asyncio.ensure_future(self.listener._ask_upstream(None, context, b"{}", UPSTREAM + path, None))

    def other_listener(self, tenant):
        """Another listener of the same process in front of the same upstream, opened for ``tenant``."""
        return Listener(self.host, 2, UPSTREAM, "virtual", 100, tenant, ("virtual", None))

    async def until(self, condition, poll):
        """Returns once ``condition()`` holds at a change of the listener, ``poll`` ended, or the event loop ran
        ``IDLE_TURNS`` turns without either. The listener's next step takes a few turns, so a listener that stops (one
        that never asks again, never parks or never answers) fails the test's assertions instead of leaving it waiting.
        The loop runs only this test's tasks, against a scripted server and a virtual clock, with no I/O, so the turns
        each step takes are the same on every run."""
        reached = asyncio.ensure_future(self.listener.wait_until(condition))
        idle = asyncio.ensure_future(loop_turns(IDLE_TURNS))
        await asyncio.wait({reached, idle, poll}, return_when=asyncio.FIRST_COMPLETED)
        for task in (reached, idle):
            task.cancel()
        await asyncio.gather(reached, idle, return_exceptions=True)

    async def parked(self, poll):
        """Returns once the listener counts one request parked, ``poll`` ended or the listener waits for a
        ``timeout=0`` answer instead (``until``)."""
        await self.until(lambda: self.listener.parked == 1 or self.server.waits_on_a_check(), poll)

    def parks(self):
        """Whether the listener counts a request parked: a long poll answered with news never is."""
        return self.listener.parked > 0

    def first_ask_waited(self):
        """Whether the long poll's first ask let the server hold it (a ``timeout`` other than 0): a listener that asks
        so makes fewer asks than a test counting on its first ``timeout=0`` ask waits for."""
        return bool(self.server.asks) and self.server.asks[0].get("timeout") != "0"

    async def timer_registered(self):
        """Returns once the long poll's timer is a sleeper on the listener's clock."""
        await self.listener.wait_until(lambda: len(self.listener.clock.waiting()) == 1)

    async def asked_unless_answered(self, count, poll, unless=lambda: False):
        """Returns once the listener made ``count`` asks, ``poll`` ended or ``unless()`` holds at a change of the
        listener (``until``), so a listener that answers without asking again, parks where it should not or stops
        asking fails the test's assertions instead of leaving it waiting."""
        await self.until(lambda: len(self.server.asks) >= count or unless(), poll)

    def answer_if_asked(self, index, document):
        """Answers ask ``index`` when the listener made it."""
        if len(self.server.asks) > index:
            self.server.answer(index, document)

    async def told_no_news(self, poll, next_batch="s1"):
        """Answers the long poll's first ask with nothing for the client and returns once the listener asked again or
        the poll ended."""
        await self.server.asked(1)
        self.server.answer(0, {"next_batch": next_batch})
        await self.asked_unless_answered(2, poll)

    async def answer_of(self, poll, asks, unless=lambda: False):
        """The poll's answer, or ``None`` when the listener made ``asks`` asks (or ``unless()`` held) before the poll
        ended: a listener that keeps asking (or swallows news) fails the test's assertions instead of leaving it
        waiting."""
        await self.asked_unless_answered(asks, poll, unless)
        return poll.result() if poll.done() else None

    async def test_long_poll_counts_as_parked_only_once_the_server_answered_its_first_ask_with_no_news(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        await self.timer_registered()
        parked_while_asked = self.listener.parked

        # Act
        self.server.answer(0, {"next_batch": "s1"})
        await self.asked_unless_answered(2, poll)

        # Assert
        self.assertEqual(parked_while_asked, 0)
        self.assertEqual(self.listener.parked, 1)
        self.assertEqual(self.server.asks, [{"since": "s1", "timeout": "0"}, {"since": "s1", "timeout": "90000"}])
        self.assertEqual(self.listener.clock.waiting(), [{"remaining_milliseconds": 30_000}])

    async def test_news_the_server_had_when_the_poll_came_goes_to_the_client_from_its_first_ask(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        await self.timer_registered()
        news = {"next_batch": "s2", "device_lists": {"changed": ["@alice:x"]}}

        # Act
        self.server.answer(0, news)
        answer = await self.answer_of(poll, 2)

        # Assert
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 200)
        self.assertEqual(json.loads(answer[2]), news)
        self.assertEqual(self.server.asks, [{"since": "s1", "timeout": "0"}])
        self.assertEqual(self.listener.clock.waiting(), [])

    async def test_error_answering_the_first_ask_goes_to_the_client_at_once(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)

        # Act
        self.server.answer(0, {"errcode": "M_UNKNOWN_POS", "error": "unknown position"}, status=400)
        answer = await self.answer_of(poll, 2)

        # Assert
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 400)
        self.assertEqual(self.server.asks, [{"since": "s1", "timeout": "0"}])

    async def test_answer_with_news_ends_the_park_before_its_torn_answer_is_asked_again(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)
        whole = untorn_unban(next_batch="s3")

        # Act
        self.server.answer(1, torn_unban(next_batch="s2"))
        await self.asked_unless_answered(3, poll)
        parked_while_asked_again = self.listener.parked
        self.answer_if_asked(2, whole)
        answer = await self.answer_of(poll, 4)

        # Assert
        self.assertEqual(parked_while_asked_again, 0)
        self.assertIsNotNone(answer)
        self.assertEqual(json.loads(answer[2]), whole)
        self.assertEqual(
            self.server.asks,
            [{"since": "s1", "timeout": "0"}, {"since": "s1", "timeout": "90000"}, {"since": "s1", "timeout": "0"}],
        )

    async def test_write_answered_while_the_poll_is_parked_ends_its_park_and_the_news_asked_for_again_goes_to_the_client(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)
        upload = self.request("POST", KEYS_UPLOAD)
        await self.server.asked(3)

        # Act
        self.server.answer(2, {"one_time_key_counts": {}})
        await upload
        parked_once_the_write_was_answered = self.listener.parked
        await self.asked_unless_answered(4, poll)
        self.answer_if_asked(3, DEVICE_LIST_NEWS)
        answer = await self.answer_of(poll, 5)

        # Assert
        self.assertEqual(parked_once_the_write_was_answered, 0)
        self.assertIsNotNone(answer)
        self.assertEqual(json.loads(answer[2]), DEVICE_LIST_NEWS)
        self.assertEqual(self.server.asks, [
            {"since": "s1", "timeout": "0"},
            {"since": "s1", "timeout": "90000", "cancelled": True},
            {"forwarded": "POST " + KEYS_UPLOAD},
            {"since": "s1", "timeout": "0"},
        ])

    async def test_poll_whose_park_a_write_ended_parks_again_only_on_an_empty_answer_asked_after_the_write(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)
        upload = self.request("POST", KEYS_UPLOAD)
        await self.server.asked(3)
        self.server.answer(2, {"one_time_key_counts": {}})
        await upload
        await self.asked_unless_answered(4, poll)
        parked_while_asked_again = self.listener.parked

        # Act
        self.answer_if_asked(3, {"next_batch": "s1"})
        await self.parked(poll)

        # Assert
        self.assertEqual(parked_while_asked_again, 0)
        self.assertEqual(self.listener.parked, 1)
        self.assertFalse(poll.done())
        self.assertEqual(self.server.asks, [
            {"since": "s1", "timeout": "0"},
            {"since": "s1", "timeout": "90000"},
            {"forwarded": "POST " + KEYS_UPLOAD},
            {"since": "s1", "timeout": "0"},
        ])

    async def test_empty_first_answer_with_a_write_answered_while_it_was_out_is_asked_again_before_the_poll_parks(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        upload = self.request("POST", KEYS_UPLOAD)
        await self.server.asked(2)
        self.server.answer(1, {"one_time_key_counts": {}})
        await upload

        # Act
        self.server.answer(0, {"next_batch": "s1"})
        await self.asked_unless_answered(3, poll)
        parked_after_the_first_answer = self.listener.parked
        self.answer_if_asked(2, {"next_batch": "s1"})
        await self.asked_unless_answered(4, poll)

        # Assert
        self.assertEqual(parked_after_the_first_answer, 0)
        self.assertEqual(self.listener.parked, 1)
        self.assertEqual(self.server.asks, [
            {"since": "s1", "timeout": "0"},
            {"forwarded": "POST " + KEYS_UPLOAD},
            {"since": "s1", "timeout": "0"},
            {"since": "s1", "timeout": "90000"},
        ])

    async def test_read_answered_while_the_poll_is_parked_leaves_its_park(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)
        read = self.request("GET", MESSAGES)
        await self.server.asked(3)

        # Act
        self.server.answer(2, {"chunk": []})
        await read

        # Assert
        self.assertEqual(self.listener.parked, 1)
        self.assertEqual(
            self.server.asks,
            [{"since": "s1", "timeout": "0"}, {"since": "s1", "timeout": "90000"}, {"forwarded": "GET " + MESSAGES}])

    async def test_write_the_test_noted_at_another_listener_of_the_server_makes_the_parked_poll_ask_again(self):
        # Arrange
        other = self.other_listener(tenant=None)
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)

        # Act
        await ControlLoop(self.host).cmd_note_write(other, {})
        parked_once_noted = self.listener.parked
        await self.asked_unless_answered(3, poll)

        # Assert
        self.assertEqual(parked_once_noted, 0)
        self.assertEqual(self.server.asks[2:], [{"since": "s1", "timeout": "0"}])

    async def test_write_noted_at_a_listener_of_another_tenant_leaves_the_park(self):
        # Arrange
        other = self.other_listener(tenant="another-tenant")
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)

        # Act
        await ControlLoop(self.host).cmd_note_write(other, {})

        # Assert
        self.assertEqual(self.listener.parked, 1)
        self.assertEqual(self.server.asks, [{"since": "s1", "timeout": "0"}, {"since": "s1", "timeout": "90000"}])

    async def test_presence_a_client_filtered_out_is_no_news_and_never_reaches_it(self):
        # Arrange
        poll = self.poll(sync_filter=AGENT_LIVE_FILTER)
        await self.server.asked(1)
        self.server.answer(0, own_presence(next_batch="s2"))
        await self.asked_unless_answered(2, poll)
        await self.parked(poll)
        parked = self.parks()

        # Act
        self.listener.clock.advance(30)
        await self.asked_unless_answered(3, poll)
        self.answer_if_asked(2, own_presence(next_batch="s3"))
        answer = await self.answer_of(poll, 4)

        # Assert
        self.assertTrue(parked)
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 200)
        self.assertEqual(json.loads(answer[2]), {"next_batch": "s1"})
        self.assertEqual(
            [(ask["since"], ask["timeout"]) for ask in self.server.asks], [("s1", "0"), ("s1", "90000"), ("s1", "0")])

    async def test_presence_a_client_filtered_out_answering_its_long_ask_leaves_the_poll_parked(self):
        # Arrange: tuwunel 1.9.3 refreshed Alice's presence at the first ask, so the long ask from the client's own
        # since gets that presence at once (the token is older than the refresh and the answer is not empty).
        poll = self.poll(sync_filter=AGENT_LIVE_FILTER)
        await self.server.asked(1)
        self.server.answer(0, own_presence(next_batch="s2"))
        await self.asked_unless_answered(2, poll)
        await self.parked(poll)

        # Act
        self.answer_if_asked(1, own_presence(next_batch="s2"))
        await self.asked_unless_answered(3, poll)
        await self.parked(poll)
        ended_by_the_long_ask = poll.done()
        parked = self.parks()
        self.listener.clock.advance(30)
        await self.asked_unless_answered(4, poll)
        self.answer_if_asked(3, own_presence(next_batch="s2"))
        answer = await self.answer_of(poll, 5)

        # Assert
        self.assertFalse(ended_by_the_long_ask)
        self.assertTrue(parked)
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 200)
        self.assertEqual(json.loads(answer[2]), {"next_batch": "s1"})
        self.assertEqual(
            [(ask["since"], ask["timeout"]) for ask in self.server.asks],
            [("s1", "0"), ("s1", "90000"), ("s2", "90000"), ("s1", "0")])

    async def test_asks_of_a_poll_parked_at_one_listener_carry_the_presence_the_token_chose_at_another(self):
        # Arrange: the agent's poll (offline, no presence in its filter), abandoned when it yielded, stays parked at its
        # listener; the app, which syncs with the same token through a listener of its own, sets the user online.
        app_listener = self.other_listener(tenant=None)
        app_listener._forward = self.server.forward
        agent_query = {"since": "s1", "timeout": "30000", "set_presence": "offline", "filter": AGENT_LIVE_FILTER}
        poll = asyncio.ensure_future(
            self.listener._ask_upstream(None, self.sync_context(agent_query), b"", UPSTREAM + SYNC, 30_000))
        await self.told_no_news(poll)
        await self.parked(poll)
        app_sync = asyncio.ensure_future(
            app_listener._ask_upstream(None, self.sync_context({"since": "s1", "timeout": "0"}), b"", UPSTREAM + SYNC, None))
        await self.server.asked(3)

        # Act
        self.server.answer(2, own_presence(next_batch="s2"))
        await app_sync
        await self.asked_unless_answered(4, poll)

        # Assert
        self.assertEqual(self.server.asks[1:], [
            {"since": "s1", "timeout": "90000", "set_presence": "offline", "filter": AGENT_LIVE_FILTER},
            {"forwarded": "GET " + SYNC},
            {"since": "s1", "timeout": "0", "set_presence": "online", "filter": AGENT_LIVE_FILTER},
        ])

    async def test_presence_a_client_keeps_goes_to_it_from_the_first_ask(self):
        # Arrange
        poll = self.poll(sync_filter=LIVE_FILTER)
        await self.server.asked(1)

        # Act
        self.server.answer(0, own_presence(next_batch="s2"))
        answer = await self.answer_of(poll, 2)

        # Assert
        self.assertIsNotNone(answer)
        self.assertEqual(json.loads(answer[2]), own_presence(next_batch="s2"))
        self.assertEqual(len(self.server.asks), 1)

    async def test_held_poll_answers_at_the_virtual_timeout_with_the_client_since(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)
        self.listener.clock.advance(29.999)
        early = poll.done()

        # Act
        self.listener.clock.advance(0.001)
        await self.asked_unless_answered(3, poll)
        self.answer_if_asked(2, {"next_batch": "s7", "rooms": {"join": {}}})
        answer = await self.answer_of(poll, 4)

        # Assert
        self.assertFalse(early)
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 200)
        self.assertEqual(json.loads(answer[2]), {"next_batch": "s1", "rooms": {"join": {}}})
        self.assertEqual(
            self.server.asks,
            [
                {"since": "s1", "timeout": "0"},
                {"since": "s1", "timeout": "90000", "cancelled": True},
                {"since": "s1", "timeout": "0"},
            ],
        )
        self.assertEqual(self.listener.clock.waiting(), [])

    async def test_empty_wakeup_is_swallowed_and_news_after_it_is_answered_from_the_client_since(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        self.server.answer(1, {"next_batch": "s2"})
        await self.asked_unless_answered(3, poll)
        swallowed = poll.done()
        news = {"next_batch": "s3", "rooms": {"leave": {"!r:x": {"timeline": {"events": [{"type": "m.room.member"}]}}}},
                "to_device": {"events": [{"type": "m.dummy", "content": {}}]}}

        # Act
        self.answer_if_asked(2, {"next_batch": "s3", "to_device": {"events": [{"type": "m.dummy", "content": {}}]}})
        await self.asked_unless_answered(4, poll)
        asks = list(self.server.asks)
        self.answer_if_asked(3, news)
        answer = await self.answer_of(poll, 5)

        # Assert
        self.assertFalse(swallowed)
        self.assertEqual(
            asks,
            [
                {"since": "s1", "timeout": "0"},
                {"since": "s1", "timeout": "90000"},
                {"since": "s2", "timeout": "90000"},
                {"since": "s1", "timeout": "0"},
            ],
        )
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 200)
        self.assertEqual(json.loads(answer[2]), news)
        self.assertEqual(self.listener.clock.waiting(), [])

    async def test_news_to_the_client_since_goes_to_the_client_as_the_server_sent_it(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        news = {"next_batch": "s2", "to_device": {"events": [{"type": "m.dummy", "content": {}}]}}

        # Act
        self.server.answer(1, news)
        answer = await self.answer_of(poll, 3)

        # Assert
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 200)
        self.assertEqual(json.loads(answer[2]), news)
        self.assertEqual(self.server.asks, [{"since": "s1", "timeout": "0"}, {"since": "s1", "timeout": "90000"}])
        self.assertEqual(self.listener.clock.waiting(), [])

    async def test_news_at_the_timeout_keeps_the_server_token(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)
        news = {"next_batch": "s4", "rooms": {"join": {"!r:x": {"timeline": {"events": [{"type": "m.room.message"}]}}}}}

        # Act
        self.listener.clock.advance(30)
        await self.asked_unless_answered(3, poll)
        self.answer_if_asked(2, news)
        answer = await self.answer_of(poll, 4)

        # Assert
        self.assertIsNotNone(answer)
        self.assertEqual(json.loads(answer[2]), news)

    async def test_server_answering_every_ask_at_once_is_asked_a_bounded_number_of_times(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        for index in range(1, longpoll.EMPTY_ANSWER_LIMIT + 1):
            await self.asked_unless_answered(index + 1, poll, unless=self.first_ask_waited)
            self.answer_if_asked(index, {"next_batch": "s1"})
        await self.parked(poll)
        asks_while_waiting = len(self.server.asks)

        # Act
        self.listener.clock.advance(30)
        await self.asked_unless_answered(longpoll.EMPTY_ANSWER_LIMIT + 2, poll, unless=self.first_ask_waited)
        self.answer_if_asked(longpoll.EMPTY_ANSWER_LIMIT + 1, {"next_batch": "s5"})
        answer = await self.answer_of(poll, longpoll.EMPTY_ANSWER_LIMIT + 3, unless=self.first_ask_waited)

        # Assert
        self.assertEqual(asks_while_waiting, longpoll.EMPTY_ANSWER_LIMIT + 1)
        self.assertEqual(self.server.asks[-1], {"since": "s1", "timeout": "0"})
        self.assertIsNotNone(answer)
        self.assertEqual(json.loads(answer[2]), {"next_batch": "s1"})

    async def test_error_from_the_server_goes_to_the_client_at_once(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)

        # Act
        self.server.answer(1, {"errcode": "M_UNKNOWN_POS", "error": "unknown position"}, status=400)
        answer = await self.answer_of(poll, 3)

        # Assert
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 400)
        self.assertEqual(json.loads(answer[2])["errcode"], "M_UNKNOWN_POS")
        self.assertEqual(len(self.server.asks), 2)

    async def test_initial_sync_asks_again_as_an_initial_sync_and_keeps_the_server_token_at_the_timeout(self):
        # Arrange
        poll = self.poll(since=None)
        await self.told_no_news(poll, next_batch="s6")
        self.answer_if_asked(1, {"next_batch": "s6"})
        await self.asked_unless_answered(3, poll)
        await self.parked(poll)

        # Act
        self.listener.clock.advance(30)
        await self.asked_unless_answered(4, poll)
        self.answer_if_asked(3, {"next_batch": "s8"})
        answer = await self.answer_of(poll, 5)

        # Assert
        self.assertEqual(
            self.server.asks,
            [{"timeout": "0"}, {"timeout": "90000"}, {"timeout": "90000", "cancelled": True}, {"timeout": "0"}],
        )
        self.assertIsNotNone(answer)
        self.assertEqual(json.loads(answer[2]), {"next_batch": "s8"})

    async def test_torn_answer_to_the_client_since_is_asked_again_and_the_whole_one_goes_to_the_client(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        whole = untorn_unban(next_batch="s3")

        # Act
        self.server.answer(0, torn_unban(next_batch="s2"))
        await self.asked_unless_answered(2, poll)
        self.answer_if_asked(1, whole)
        answer = await self.answer_of(poll, 3)

        # Assert
        self.assertIsNotNone(answer)
        self.assertEqual(answer[0], 200)
        self.assertEqual(json.loads(answer[2]), whole)
        self.assertEqual(self.server.asks, [{"since": "s1", "timeout": "0"}, {"since": "s1", "timeout": "0"}])

    async def test_torn_answer_at_the_timeout_is_asked_again_from_the_client_since(self):
        # Arrange
        poll = self.poll()
        await self.told_no_news(poll)
        await self.parked(poll)
        self.listener.clock.advance(30)
        await self.asked_unless_answered(3, poll)
        whole = untorn_unban(next_batch="s5")

        # Act
        self.answer_if_asked(2, torn_unban(next_batch="s4"))
        await self.asked_unless_answered(4, poll)
        self.answer_if_asked(3, whole)
        answer = await self.answer_of(poll, 5)

        # Assert
        self.assertIsNotNone(answer)
        self.assertEqual(json.loads(answer[2]), whole)
        self.assertEqual(self.server.asks[2:], [{"since": "s1", "timeout": "0"}, {"since": "s1", "timeout": "0"}])

    async def test_catch_up_answer_that_is_torn_is_asked_again_with_the_client_query(self):
        # Arrange
        context = types.SimpleNamespace(
            method="GET", path=SYNC, query={"since": "s1", "timeout": "0", "filter": "f"}, token="t")
        torn = json.dumps(torn_unban(next_batch="s2")).encode()
        whole = untorn_unban(next_batch="s3")
        settled = asyncio.ensure_future(
            self.listener._untorn(None, context, b"", "http://127.0.0.1:9" + SYNC, 200, {}, torn))

        # Act
        await self.asked_unless_answered(1, settled)
        self.answer_if_asked(0, whole)
        _, _, payload = await settled

        # Assert
        self.assertEqual(json.loads(payload), whole)
        self.assertEqual(self.server.asks, [{"since": "s1", "timeout": "0", "filter": "f"}])

    async def test_catch_up_answer_missing_a_timeline_power_level_under_fabrics_live_filter_is_asked_again(self):
        # Arrange
        query = {"since": "s1", "timeout": "0", "filter": LIVE_FILTER}
        context = types.SimpleNamespace(method="GET", path=SYNC, query=query, token="t")
        torn = json.dumps(power_levels_answer(next_batch="s2", state_after={})).encode()
        whole = power_levels_answer(next_batch="s3", state_after={"events": [POWER_LEVELS]})
        settled = asyncio.ensure_future(
            self.listener._untorn(None, context, b"", "http://127.0.0.1:9" + SYNC, 200, {}, torn))

        # Act
        await self.asked_unless_answered(1, settled)
        self.answer_if_asked(0, whole)
        _, _, payload = await settled

        # Assert
        self.assertEqual(json.loads(payload), whole)
        self.assertEqual(self.server.asks, [query])

    async def test_catch_up_answer_missing_a_timeline_power_level_under_a_filter_id_goes_to_the_client(self):
        # Arrange
        query = {"since": "s1", "timeout": "0", "filter": "f"}
        context = types.SimpleNamespace(method="GET", path=SYNC, query=query, token="t")
        answer = power_levels_answer(next_batch="s2", state_after={})

        # Act
        _, _, payload = await self.listener._untorn(
            None, context, b"", "http://127.0.0.1:9" + SYNC, 200, {}, json.dumps(answer).encode())

        # Assert
        self.assertEqual(json.loads(payload), answer)
        self.assertEqual(self.server.asks, [])

    def sync_context(self, query):
        return types.SimpleNamespace(method="GET", path=SYNC, query=query, token="t")

    def presence_put(self, presence):
        """``PUT /presence/{userId}/status`` choosing ``presence`` through the listener, as Fabric's command does."""
        context = types.SimpleNamespace(method="PUT", path=PRESENCE, query={}, token="t")
        body = json.dumps({"presence": presence, "status_msg": "In a meeting"}).encode()
        return asyncio.ensure_future(self.listener._ask_upstream(None, context, body, "http://127.0.0.1:9" + PRESENCE, None))

    async def test_asks_after_the_user_chose_away_carry_the_choice_and_not_the_long_polls_online(self):
        # Arrange
        query = {"since": "s1", "timeout": "30000", "set_presence": "online"}
        poll = asyncio.ensure_future(
            self.listener._ask_upstream(None, self.sync_context(query), b"", "http://127.0.0.1:9" + SYNC, 30_000))
        await self.told_no_news(poll)
        chosen = self.presence_put("unavailable")
        await self.server.asked(3)
        self.server.answer(2, {})
        await chosen
        await self.asked_unless_answered(4, poll)
        self.answer_if_asked(3, {"next_batch": "s1"})
        await self.parked(poll)

        # Act
        self.answer_if_asked(1, {"next_batch": "s2"})
        await self.asked_unless_answered(5, poll)
        await self.parked(poll)
        self.listener.clock.advance(30)
        await self.asked_unless_answered(6, poll)
        self.answer_if_asked(5, {"next_batch": "s3"})
        await self.answer_of(poll, 7)

        # Assert
        self.assertEqual(self.server.asks, [
            {"since": "s1", "timeout": "0", "set_presence": "online"},
            {"since": "s1", "timeout": "90000", "set_presence": "online"},
            {"forwarded": "PUT " + PRESENCE},
            {"since": "s1", "timeout": "0", "set_presence": "unavailable"},
            {"since": "s2", "timeout": "90000", "set_presence": "unavailable", "cancelled": True},
            {"since": "s1", "timeout": "0", "set_presence": "unavailable"},
        ])

    async def test_torn_answer_asked_again_after_the_user_chose_away_carries_the_choice(self):
        # Arrange
        query = {"since": "s1", "timeout": "0"}
        catch_up = asyncio.ensure_future(
            self.listener._ask_upstream(None, self.sync_context(query), b"", "http://127.0.0.1:9" + SYNC, None))
        await self.server.asked(1)
        chosen = self.presence_put("unavailable")
        await self.server.asked(2)
        self.server.answer(1, {})
        await chosen

        # Act
        self.server.answer(0, torn_unban(next_batch="s2"))
        await self.asked_unless_answered(3, catch_up)
        self.answer_if_asked(2, untorn_unban(next_batch="s3"))
        await catch_up

        # Assert
        self.assertEqual(self.server.asks[2], {"since": "s1", "timeout": "0", "set_presence": "unavailable"})

    async def test_choice_the_server_refused_is_not_carried_by_later_asks(self):
        # Arrange
        query = {"since": "s1", "timeout": "30000", "set_presence": "online"}
        poll = asyncio.ensure_future(
            self.listener._ask_upstream(None, self.sync_context(query), b"", "http://127.0.0.1:9" + SYNC, 30_000))
        await self.told_no_news(poll)
        refused = self.presence_put("unavailable")
        await self.server.asked(3)
        self.server.answer(2, {"errcode": "M_FORBIDDEN"}, status=403)
        await refused
        await self.asked_unless_answered(4, poll)
        self.answer_if_asked(3, {"next_batch": "s1"})
        await self.parked(poll)

        # Act
        self.answer_if_asked(1, {"next_batch": "s2"})
        await self.asked_unless_answered(5, poll)
        await self.parked(poll)
        self.listener.clock.advance(30)
        await self.asked_unless_answered(6, poll)
        self.answer_if_asked(5, {"next_batch": "s3"})
        await self.answer_of(poll, 7)

        # Assert
        self.assertEqual(self.server.asks[3:], [
            {"since": "s1", "timeout": "0", "set_presence": "online"},
            {"since": "s2", "timeout": "90000", "set_presence": "online", "cancelled": True},
            {"since": "s1", "timeout": "0", "set_presence": "online"},
        ])

    async def test_server_answering_torn_every_time_is_asked_a_bounded_number_of_times(self):
        # Arrange
        poll = self.poll()
        await self.server.asked(1)
        self.server.answer(0, torn_unban(next_batch="s2"))

        # Act
        for index in range(1, longpoll.TORN_ANSWER_LIMIT + 2):
            await self.asked_unless_answered(index + 1, poll, unless=self.parks)
            self.answer_if_asked(index, torn_unban(next_batch="s2"))
        answer = await self.answer_of(poll, longpoll.TORN_ANSWER_LIMIT + 2, unless=self.parks)

        # Assert
        self.assertEqual(len(self.server.asks), longpoll.TORN_ANSWER_LIMIT + 1)
        self.assertIsNotNone(answer)
        self.assertEqual(json.loads(answer[2]), torn_unban(next_batch="s2"))


class RewriteRemovalTests(unittest.TestCase):
    def setUp(self):
        self.listener = Listener(ProxyHost(Catalog(None)), 1, "http://127.0.0.1:9", "virtual", 100, None, ("virtual", None))
        self.context = types.SimpleNamespace(
            method="GET", path=SYNC, query={"since": "s1"}, since="present", token="t", user_agent="test")
        self.rule = self.listener.rules.add({}, {"kind": "rewrite", "rules": [{"op": "set", "path": "next_batch", "value": "x"}]}, None)
        self.faults = self.listener.rules.take_matching(self.context)

    def test_answer_whose_rewrite_rule_is_still_there_is_rewritten(self):
        # Arrange
        payload = json.dumps({"next_batch": "s2"}).encode()

        # Act
        rewritten = self.listener._rewrite(self.context, self.faults, {"Content-Type": "application/json"}, payload)

        # Assert
        self.assertEqual(json.loads(rewritten), {"next_batch": "x"})

    def test_answer_whose_rewrite_rule_was_removed_while_its_request_was_in_flight_is_not_rewritten(self):
        # Arrange
        payload = json.dumps({"next_batch": "s2"}).encode()
        self.listener.rules.remove(self.rule)

        # Act
        rewritten = self.listener._rewrite(self.context, self.faults, {"Content-Type": "application/json"}, payload)

        # Assert
        self.assertEqual(json.loads(rewritten), {"next_batch": "s2"})


class TornAnswerTests(unittest.TestCase):
    def test_state_after_holding_the_state_a_timeline_event_replaces_is_torn(self):
        # Arrange
        answer = torn_unban(next_batch="s2")

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertTrue(verdict)

    def test_state_after_holding_the_timeline_event_itself_is_whole(self):
        # Arrange
        answer = untorn_unban(next_batch="s2")

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertFalse(verdict)

    def test_left_room_whose_state_after_still_shows_the_join_a_kick_replaced_is_torn(self):
        # Arrange
        kick = member_event("$kick", "@me:x", "leave", replaces="$join")
        answer = {"next_batch": "s2", "rooms": {"leave": {"!r:x": {
            "timeline": {"events": [kick]}, "state_after": {"events": [member_event("$join", "@me:x", "join")]}}}}}

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertTrue(verdict)

    def test_left_room_whose_state_after_lists_no_change_for_the_ban_is_torn(self):
        # Arrange
        ban = member_event("$ban", "@me:x", "ban", replaces="$join")
        answer = {"next_batch": "s2", "rooms": {"leave": {"!r:x": {
            "timeline": {"events": [ban]}, "state_after": {"events": []}}}}}

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertTrue(verdict)

    def test_left_room_whose_state_after_is_an_empty_object_under_an_unban_is_torn(self):
        # Arrange
        unban = member_event("$unban", "@me:x", "leave", replaces="$ban")
        answer = {"next_batch": "s2", "rooms": {"leave": {"!r:x": {"timeline": {"events": [unban]}, "state_after": {}}}}}

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertTrue(verdict)

    def test_new_room_whose_state_after_lacks_a_member_of_its_timeline_is_torn(self):
        # Arrange
        create = {"type": "m.room.create", "state_key": "", "event_id": "$create", "content": {}}
        join = member_event("$join", "@me:x", "join")
        answer = {"next_batch": "s2", "rooms": {"join": {"!r:x": {
            "timeline": {"events": [create, join]}, "state_after": {"events": [create]}}}}}

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertTrue(verdict)

    def test_state_type_a_filter_left_out_of_state_after_is_whole(self):
        # Arrange
        topic = {"type": "org.example.custom", "state_key": "", "event_id": "$custom", "content": {}}
        answer = {"next_batch": "s2", "rooms": {"join": {"!r:x": {
            "timeline": {"events": [topic]}, "state_after": {"events": []}}}}}

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertFalse(verdict)

    def test_power_level_left_out_of_state_after_under_a_filter_keeping_every_type_is_torn(self):
        # Arrange
        answer = power_levels_answer(next_batch="s2", state_after={"events": []})

        # Act
        verdict = longpoll.torn(answer, every_state_type=True)

        # Assert
        self.assertTrue(verdict)

    def test_canonical_alias_under_an_empty_state_after_object_of_a_filter_keeping_every_type_is_torn(self):
        # Arrange
        alias = {"type": "m.room.canonical_alias", "state_key": "", "event_id": "$alias", "content": {"alias": "#a:x"}}
        answer = {"next_batch": "s2", "rooms": {"join": {"!r:x": {"timeline": {"events": [alias]}, "state_after": {}}}}}

        # Act
        verdict = longpoll.torn(answer, every_state_type=True)

        # Assert
        self.assertTrue(verdict)

    def test_power_level_in_state_after_under_a_filter_keeping_every_type_is_whole(self):
        # Arrange
        answer = power_levels_answer(next_batch="s2", state_after={"events": [POWER_LEVELS]})

        # Act
        verdict = longpoll.torn(answer, every_state_type=True)

        # Assert
        self.assertFalse(verdict)

    def test_answer_without_state_after_is_whole(self):
        # Arrange
        answer = {"next_batch": "s2", "rooms": {"join": {"!r:x": {
            "timeline": {"events": [member_event("$unban", "@bob:x", "leave", replaces="$ban")]},
            "state": {"events": [member_event("$ban", "@bob:x", "ban")]}}}}}

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertFalse(verdict)

    def test_replaced_state_of_another_state_key_is_whole(self):
        # Arrange
        unban = member_event("$unban", "@bob:x", "leave", replaces="$ban")
        answer = {"next_batch": "s2", "rooms": {"join": {"!r:x": {
            "timeline": {"events": [unban]},
            "state_after": {"events": [member_event("$ban", "@carol:x", "ban"), member_event("$unban", "@bob:x", "leave")]}}}}}

        # Act
        verdict = longpoll.torn(answer)

        # Assert
        self.assertFalse(verdict)


class PresenceQueryTests(unittest.TestCase):
    def test_ask_carries_a_choice_other_than_the_clients_set_presence(self):
        # Arrange
        client = {"since": "s1", "timeout": "30000", "set_presence": "online"}

        # Act
        asked = longpoll.upstream_query(client, "s2", 90000, "unavailable")

        # Assert
        self.assertEqual(asked, {"set_presence": "unavailable", "since": "s2", "timeout": "90000"})

    def test_ask_of_a_client_without_set_presence_keeps_its_query_while_the_choice_is_online(self):
        # Arrange
        client = {"since": "s1", "timeout": "30000"}

        # Act
        asked = longpoll.upstream_query(client, "s1", 0, "online")

        # Assert
        self.assertEqual(asked, {"since": "s1", "timeout": "0"})


class StateFilterTests(unittest.TestCase):
    def test_fabrics_live_filter_keeps_every_state_type(self):
        # Arrange
        query = {"since": "s1", "timeout": "30000", "filter": LIVE_FILTER}

        # Act
        verdict = longpoll.keeps_every_state_type(query)

        # Assert
        self.assertTrue(verdict)

    def test_request_without_a_filter_keeps_every_state_type(self):
        # Arrange
        query = {"since": "s1"}

        # Act
        verdict = longpoll.keeps_every_state_type(query)

        # Assert
        self.assertTrue(verdict)

    def test_filter_listing_state_types_does_not_keep_every_type(self):
        # Arrange
        query = {"filter": json.dumps({"room": {"state": {"types": ["m.room.name"], "lazy_load_members": True}}})}

        # Act
        verdict = longpoll.keeps_every_state_type(query)

        # Assert
        self.assertFalse(verdict)

    def test_filter_excluding_a_sender_does_not_keep_every_type(self):
        # Arrange
        query = {"filter": json.dumps({"room": {"state": {"not_senders": ["@bot:x"]}}})}

        # Act
        verdict = longpoll.keeps_every_state_type(query)

        # Assert
        self.assertFalse(verdict)

    def test_filter_id_does_not_keep_every_type(self):
        # Arrange
        query = {"filter": "0"}

        # Act
        verdict = longpoll.keeps_every_state_type(query)

        # Assert
        self.assertFalse(verdict)


class PresenceFilterTests(unittest.TestCase):
    def test_a_filter_whose_presence_types_match_no_presence_event_excludes_presence(self):
        # Arrange
        filters = [
            AGENT_LIVE_FILTER,
            json.dumps({"presence": {"types": ["m.room.message"]}}),
            json.dumps({"presence": {"not_types": ["m.*"]}}),
            LIVE_FILTER,
            json.dumps({"presence": {"types": ["m.pres*"]}}),
            json.dumps({"presence": {"not_types": []}}),
            json.dumps({"room": {}}),
            "0",
            None,
        ]

        # Act
        verdicts = [longpoll.excludes_presence({} if text is None else {"filter": text}) for text in filters]

        # Assert
        self.assertEqual(verdicts, [True, True, True, False, False, False, False, False, False])


# Fabric's live filter of the agent role, as ``SyncFilter.live(.agent)`` sends it inline: no presence, no typing.
AGENT_LIVE_FILTER = json.dumps({
    "room": {"timeline": {"limit": 20}, "state": {"lazy_load_members": False}, "ephemeral": {"not_types": ["m.typing"]},
             "account_data": {}},
    "presence": {"types": []}, "account_data": {},
})


def own_presence(next_batch):
    """An answer holding nothing but Alice's own presence: what tuwunel 1.9.3 sends after it refreshed her presence at a
    ``/sync`` once her last write was 30 s old in real time, whatever her filter asked for."""
    return {"next_batch": next_batch, "presence": {"events": [
        {"type": "m.presence", "sender": "@alice:x", "content": {"presence": "online", "currently_active": True}}]}}


# Fabric's live filter of the app role, as ``SyncFilter.live(.app).text`` sends it inline.
LIVE_FILTER = json.dumps({
    "room": {"timeline": {"limit": 20}, "state": {"lazy_load_members": False}, "ephemeral": {}, "account_data": {}},
    "presence": {}, "account_data": {},
})
# A room's power levels as a timeline event and as ``state_after`` lists it once the room's state is set.
POWER_LEVELS = {"type": "m.room.power_levels", "state_key": "", "event_id": "$levels", "content": {"users": {"@bob:x": 50}}}


def power_levels_answer(next_batch, state_after):
    """An answer whose timeline raises a power level, with ``state_after`` as given."""
    return {"next_batch": next_batch, "rooms": {"join": {"!r:x": {
        "timeline": {"events": [POWER_LEVELS]}, "state_after": state_after}}}}


def member_event(event_id, user, membership, replaces=None):
    """An ``m.room.member`` event for ``user``, replacing the state event ``replaces`` when it is given."""
    event = {"type": "m.room.member", "state_key": user, "event_id": event_id, "content": {"membership": membership}}
    if replaces is not None:
        event["unsigned"] = {"replaces_state": replaces}
    return event


def torn_unban(next_batch):
    """The answer tuwunel built in the window after appending Bob's unban: the unban in the timeline, the ban it
    replaced still in ``state_after``."""
    return {"next_batch": next_batch, "rooms": {"join": {"!r:x": {
        "timeline": {"events": [member_event("$unban", "@bob:x", "leave", replaces="$ban")]},
        "state_after": {"events": [member_event("$ban", "@bob:x", "ban")]}}}}}


def untorn_unban(next_batch):
    """The answer once the room's state is set: the unban in the timeline and in ``state_after``."""
    return {"next_batch": next_batch, "rooms": {"join": {"!r:x": {
        "timeline": {"events": [member_event("$unban", "@bob:x", "leave", replaces="$ban")]},
        "state_after": {"events": [member_event("$unban", "@bob:x", "leave")]}}}}}


if __name__ == "__main__":
    unittest.main()
