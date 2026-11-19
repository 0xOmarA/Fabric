"""The proxy's exchanges with each upstream server, and the second ask of a request whose connection the server refused.

A loaded Mac can make a live server refuse or reset a new connection: the system suite's tests share one server per
configuration, and when the server's process gets no processor for a moment, its queue of connections not yet
accepted fills and the kernel turns the next ones away (``ECONNREFUSED``, or ``ECONNRESET`` during the connect). The
request never left the proxy, so nothing reached the server, yet aiohttp's error used to become the listener's 500, a
server error no test armed. A client on a manual clock then waits out its retry backoff until the test moves the clock,
and a test that reads the outcome at a settle reads it before the retry (2026-11-13: every system run of the day had 6
to 27 such refusals, and one left a fresh account's cross-signing bootstrap not started when its test looked).

``UpstreamExchanges.exchange`` asks again instead, on an event and never on the real clock (lint L28): a request whose
connection was turned away waits until another exchange with the same server ends, and then asks once more, as often
as that happens. When no other exchange with the server is underway, nothing would end the wait, and the refusal stands
as it did before: a server that is down, or a port nobody listens on, still fails at once. A long ask of a virtual long
poll (``waits_for_news``) does not count as underway: the server ends it only when news arrives for its user or after
``longpoll.UPSTREAM_TIMEOUT_MILLISECONDS``, so a request that waited on it could wait for the server's own timer.

An exchange that ends wakes every request waiting on its server, except one turned away while another is still underway
(that one waits in turn, so refused requests never wake each other in a loop). The last exchange underway always wakes
them: answered, failed, or turned away with nothing left underway. A request waiting to ask again is open and not parked
at its listener, so a test's settle waits for its answer.
"""

import asyncio
import errno
from contextlib import nullcontext
from urllib.parse import urlsplit

import aiohttp

# The errors of a connect that the server turned away: the request was never sent, so asking again sends it once.
TURNED_AWAY = frozenset({errno.ECONNREFUSED, errno.ECONNRESET})
# Match the direct HarnessSessions cap. Each proxy host shares it across every listener to the same server.
WRITES_PER_ORIGIN = 16


def origin_of(url):
    """The server ``url`` names, as ``scheme://host:port``."""
    parts = urlsplit(url)
    return f"{parts.scheme}://{parts.netloc}"


def turned_away(error):
    """Whether ``error`` is a connect the server refused or reset, before any byte of the request went out."""
    return isinstance(error, aiohttp.ClientConnectorError) and error.os_error.errno in TURNED_AWAY


class UpstreamExchanges:
    """The exchanges underway with each server, by origin, and the requests waiting for one of them to end."""

    def __init__(self):
        self._underway = {}
        self._waiting = {}
        self._write_slots = {}

    def admission(self, origin, method):
        """An upstream write's slot, held only while sending and reading its answer. Reads take no slot."""
        if method == "GET":
            return nullcontext()
        if origin not in self._write_slots:
            self._write_slots[origin] = asyncio.Semaphore(WRITES_PER_ORIGIN)
        return self._write_slots[origin]

    def underway(self, origin):
        """How many exchanges with ``origin`` are underway, long asks not counted."""
        return self._underway.get(origin, 0)

    def waiting(self, origin):
        """How many requests to ``origin`` wait for an exchange with it to end before they ask again."""
        return sum(1 for ended in self._waiting.get(origin, []) if not ended.done())

    async def exchange(self, origin, method, send, waits_for_news=False):
        """``send()``'s answer; ``send`` makes one request to ``origin``. A connect the server turned away is asked again
        once another exchange with ``origin`` ends, while one is underway; otherwise its error is raised."""
        while True:
            async with self.admission(origin, method):
                counted = not waits_for_news
                if counted:
                    self._underway[origin] = self.underway(origin) + 1
                try:
                    return await send()
                except aiohttp.ClientConnectorError as error:
                    if counted:
                        self._underway[origin] -= 1
                        counted = False
                    if not turned_away(error) or self.underway(origin) == 0:
                        self._wake(origin)
                        raise
                    ended = asyncio.get_running_loop().create_future()
                    self._waiting.setdefault(origin, []).append(ended)
                finally:
                    if counted:
                        self._underway[origin] -= 1
                        self._wake(origin)
            await ended

    def _wake(self, origin):
        """Lets every request waiting on ``origin`` ask again."""
        for ended in self._waiting.pop(origin, []):
            if not ended.done():
                ended.set_result(None)
