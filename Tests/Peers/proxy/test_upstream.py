"""Unit checks of a connection the server turned away (``upstream.py``) through a listener's own forwarding
(``Listener._forward``) against a scripted server.

The server is a stand-in for the proxy's upstream session: each request the listener sends is recorded and either
turned away at its connect (the ``ClientConnectorError`` aiohttp raises for a refused or reset connect) or held until
the test answers it. Nothing reads or waits on real time (lint L28): every wait ends on the listener's next step or
after a fixed number of event-loop turns. Run by FabricToolingTests (``ProxyUnitCheckTests``) with the shared venv's
Python, which has aiohttp.
"""

import asyncio
import errno
import types
import unittest

import aiohttp
from aiohttp.client_reqrep import ConnectionKey

from fault_proxy import Catalog, Listener, ProxyHost
from upstream import WRITES_PER_ORIGIN

UPSTREAM = "http://127.0.0.1:9"
OTHER_UPSTREAM = "http://127.0.0.1:10"
SYNC = "/_matrix/client/v3/sync"
# How many turns of the event loop a check lets pass before it looks: every step of the forwarding takes fewer than ten.
IDLE_TURNS = 100


async def loop_turns(count):
    """Returns after ``count`` turns of the running event loop: each turn runs every callback that was ready."""
    loop = asyncio.get_running_loop()
    for _ in range(count):
        turn = loop.create_future()
        loop.call_soon(turn.set_result, None)
        await turn


def connector_error(code):
    """The error aiohttp raises for a connect to ``127.0.0.1:9`` that failed with ``code``."""
    key = ConnectionKey("127.0.0.1", 9, False, True, None, None, None, None)
    return aiohttp.ClientConnectorError(key, OSError(code, "Connect call failed"))


class ScriptedResponse:
    def __init__(self, status, payload):
        self.status = status
        self.headers = {"Content-Type": "application/json"}
        self._payload = payload

    async def read(self):
        return self._payload


class ScriptedExchange:
    """One request the listener sent: turned away at its connect, or held until the test answers it."""

    def __init__(self, session, method, url, outcome):
        self.session = session
        self.method = method
        self.url = url
        self.outcome = outcome

    async def __aenter__(self):
        if isinstance(self.outcome, BaseException):
            raise self.outcome
        return await self.outcome

    async def __aexit__(self, *exc):
        return False


class ScriptedSession:
    """Stands in for the proxy's upstream session: the next requests' connects are turned away as the test says, the
    others wait for the test's answer, or are answered at once with ``answer_at_once`` once the test sets it."""

    def __init__(self):
        self.sent = []
        self.turn_away = []
        self.held = []
        self.answer_at_once = None

    def request(self, method, url, **_):
        self.sent.append(f"{method} {url}")
        if self.turn_away:
            return ScriptedExchange(self, method, url, self.turn_away.pop(0))
        answer = asyncio.get_running_loop().create_future()
        if self.answer_at_once is not None:
            answer.set_result(ScriptedResponse(200, self.answer_at_once))
        else:
            self.held.append(answer)
        return ScriptedExchange(self, method, url, answer)

    def answer(self, index, status=200, payload=b"{}"):
        self.held[index].set_result(ScriptedResponse(status, payload))


class UpstreamRefusalTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.host = ProxyHost(Catalog(None))
        self.session = ScriptedSession()
        self.host.session = self.session
        self.listener = Listener(self.host, 1, UPSTREAM, "virtual", 100, None, ("virtual", None))

    def forward(self, path, upstream=UPSTREAM, waits_for_news=False, method="GET", listener=None):
        """A request of the client's forwarded to ``upstream`` through the listener, as a task."""
        context = types.SimpleNamespace(method=method, path=path, query={}, token="t", user_agent="")
        request = types.SimpleNamespace(method=method, headers={})
        long_ask = {"waits_for_news": True} if waits_for_news else {}
        return asyncio.ensure_future((listener or self.listener)._forward(request, context, b"", upstream + path, **long_ask))

    async def test_writes_share_fifo_admission_across_listeners_to_one_upstream(self):
        second_listener = Listener(self.host, 2, UPSTREAM, "virtual", 100, None, ("virtual", None))
        active = [self.forward(f"/held/{index}", method="POST") for index in range(WRITES_PER_ORIGIN)]
        cancelled = self.forward("/cancelled", method="PUT", listener=second_listener)
        first = self.forward("/first", method="DELETE", listener=second_listener)
        second = self.forward("/second", method="POST")
        read = self.forward("/read")
        other = self.forward("/other", upstream=OTHER_UPSTREAM, method="POST")
        await loop_turns(IDLE_TURNS)

        self.assertEqual(len(self.session.sent), 18)
        self.assertEqual(self.session.sent[-2:], [f"GET {UPSTREAM}/read", f"POST {OTHER_UPSTREAM}/other"])
        cancelled.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await cancelled
        self.session.answer(0)
        await loop_turns(IDLE_TURNS)
        self.assertEqual(self.session.sent[18:], [f"DELETE {UPSTREAM}/first"])
        self.session.answer(18)
        await loop_turns(IDLE_TURNS)
        self.assertEqual(self.session.sent[19:], [f"POST {UPSTREAM}/second"])
        for index in [*range(1, 18), 19]:
            self.session.answer(index)
        outcomes = await asyncio.gather(*active, first, second, read, other)
        self.assertEqual([status for status, _, _ in outcomes], [200] * 20)

    async def test_a_refused_connection_is_asked_again_once_another_exchange_with_the_server_ends(self):
        other = self.forward("/other")
        await loop_turns(IDLE_TURNS)
        self.session.turn_away.append(connector_error(errno.ECONNREFUSED))
        refused = self.forward("/keys/upload")
        await loop_turns(IDLE_TURNS)
        waited = not refused.done()

        self.session.answer_at_once = b'{"one_time_key_counts":{}}'
        self.session.answer(0)
        outcome, _ = await asyncio.gather(refused, other, return_exceptions=True)

        self.assertTrue(waited)
        self.assertEqual(outcome, (200, {"Content-Type": "application/json"}, b'{"one_time_key_counts":{}}'))
        self.assertEqual(
            self.session.sent, [f"GET {UPSTREAM}/other", f"GET {UPSTREAM}/keys/upload", f"GET {UPSTREAM}/keys/upload"])

    async def test_a_connection_reset_during_its_connect_is_asked_again_too(self):
        other = self.forward("/other")
        await loop_turns(IDLE_TURNS)
        self.session.turn_away.append(connector_error(errno.ECONNRESET))
        reset = self.forward("/sync")
        await loop_turns(IDLE_TURNS)

        self.session.answer_at_once = b"{}"
        self.session.answer(0)
        outcome, _ = await asyncio.gather(reset, other, return_exceptions=True)

        self.assertEqual(outcome, (200, {"Content-Type": "application/json"}, b"{}"))
        self.assertEqual(len(self.session.sent), 3)

    async def test_a_refused_connection_with_no_other_exchange_underway_fails_at_once(self):
        self.session.turn_away.append(connector_error(errno.ECONNREFUSED))

        with self.assertRaises(aiohttp.ClientConnectorError):
            await self.forward("/sync")
        self.assertEqual(self.session.sent, [f"GET {UPSTREAM}/sync"])

    async def test_a_long_ask_waiting_for_news_is_not_an_exchange_a_refused_request_waits_on(self):
        self.forward("/sync", waits_for_news=True)
        await loop_turns(IDLE_TURNS)
        self.session.turn_away.append(connector_error(errno.ECONNREFUSED))

        with self.assertRaises(aiohttp.ClientConnectorError):
            await self.forward("/keys/upload")

    async def test_a_virtual_long_polls_long_ask_is_not_counted_underway(self):
        context = types.SimpleNamespace(
            method="GET", path=SYNC, query={"since": "s1", "timeout": "30000"}, token="t", user_agent="")
        request = types.SimpleNamespace(method="GET", headers={})
        self.listener._long_ask(request, context, b"", UPSTREAM + SYNC, "s1")
        await loop_turns(IDLE_TURNS)

        self.assertEqual(len(self.session.sent), 1)
        self.assertEqual(self.host.exchanges.underway(UPSTREAM), 0)

    async def test_an_exchange_with_another_server_is_not_one_a_refused_request_waits_on(self):
        self.forward("/other", upstream=OTHER_UPSTREAM)
        await loop_turns(IDLE_TURNS)
        self.session.turn_away.append(connector_error(errno.ECONNREFUSED))

        with self.assertRaises(aiohttp.ClientConnectorError):
            await self.forward("/keys/upload")

    async def test_a_connect_that_failed_otherwise_is_not_asked_again(self):
        self.forward("/other")
        await loop_turns(IDLE_TURNS)
        self.session.turn_away.append(connector_error(errno.EHOSTUNREACH))

        with self.assertRaises(aiohttp.ClientConnectorError):
            await self.forward("/keys/upload")
        self.assertEqual(len(self.session.sent), 2)

    async def test_requests_refused_together_end_once_the_last_exchange_underway_is_refused_too(self):
        last = self.forward("/last")
        await loop_turns(IDLE_TURNS)
        self.session.turn_away.extend([connector_error(errno.ECONNREFUSED), connector_error(errno.ECONNREFUSED)])
        first, second = self.forward("/first"), self.forward("/second")
        await loop_turns(IDLE_TURNS)
        waiting = self.host.exchanges.waiting(UPSTREAM)
        self.session.held[0].set_exception(connector_error(errno.ECONNREFUSED))
        self.session.turn_away.extend([connector_error(errno.ECONNREFUSED)] * 3)
        outcomes = await asyncio.gather(last, first, second, return_exceptions=True)

        self.assertEqual(waiting, 2)
        self.assertTrue(all(isinstance(outcome, aiohttp.ClientConnectorError) for outcome in outcomes))
        self.assertEqual(self.host.exchanges.underway(UPSTREAM), 0)
        self.assertEqual(self.host.exchanges.waiting(UPSTREAM), 0)

    async def test_a_refused_request_asks_again_only_after_an_exchange_ended_never_in_a_loop(self):
        other = self.forward("/other")
        await loop_turns(IDLE_TURNS)
        self.session.turn_away.extend([connector_error(errno.ECONNREFUSED), connector_error(errno.ECONNREFUSED)])
        first, second = self.forward("/first"), self.forward("/second")
        await loop_turns(IDLE_TURNS)
        sent_while_waiting = len(self.session.sent)

        self.session.answer_at_once = b"{}"
        self.session.answer(0)
        outcomes = await asyncio.gather(first, second, other, return_exceptions=True)

        self.assertEqual(sent_while_waiting, 3)
        self.assertEqual([outcome[0] if isinstance(outcome, tuple) else outcome for outcome in outcomes], [200, 200, 200])
        self.assertEqual(len(self.session.sent), 5)


if __name__ == "__main__":
    unittest.main()
