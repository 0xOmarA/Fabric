"""Fault proxy host: one aiohttp process serving many reverse-proxy listeners, driven over JSON lines.

Standard input carries commands, standard output carries answers and events, standard error carries logs
(DC 20.3, ES 1.13.3). One process serves every test of a test process: each test opens a **listener** (its own port,
upstream, rules, profiles, counters, request log, guest rules and clock) and closes it at its end, so a test's proxy
costs a command, not a Python launch. The spec index and the guest list are read once per process (``Catalog``). The
process exits when standard input closes, so a crashed test process leaves no proxy behind.

    <- {"event": "ready", "data": {}}
    -> {"id": 1, "cmd": "open_listener", "args": {"upstream": "http://127.0.0.1:8008", "clock": "virtual"}}
    <- {"id": 1, "ok": true, "result": {"listener": 1, "port": 54321, "clock": "virtual"}}
    -> {"id": 2, "cmd": "add_rule", "args": {"listener": 1, "match": {...}, "fault": {...}, "times": 1}}
    <- {"id": 2, "ok": true, "result": {"rule": 1}}

Host commands: open_listener, close_listener, claim_tokens, shutdown. Listener commands (each takes ``listener``):
add_rule, remove_rule, clear_rules, set_profiles, counters, reset_counters, log, log_mark, pending, await_pending,
await_parked, await_change, await_finished, note_write, release, advance_clock, freeze, thaw, refuse, accept, recorded, guest_strict,
guest_upgrade, clear_guest_upgrade, guest_state, expire_access_token, expire_issued_access_tokens, expire_refresh_token,
set_server_time,
emulate_threepid, threepid_follow_link, threepid_state, capture_wire, wire. Commands run concurrently, so one test's
``await_*`` never delays another test's commands. See ``rules.py`` for rule matching and faults, ``guest_rules.py``
for the guest rules, ``threepid.py`` for the emulated password reset, ``wire.py`` for the kept request bytes and
``upstream.py`` for a connection the server turned away, which is asked again rather than answered 500.

**Server timers on the listener's clock.** No test waits for a timer of the server (docs/TESTING.md 2): a listener
emulates them on its clock. ``long_poll`` (an ``open_listener`` argument) says how ``/sync`` long polls end:
``upstream`` forwards them and the server ends them (an upstream no other test reaches: an exclusive server, a canned
upstream); ``virtual`` ends them on the listener's clock (``longpoll.py``), the mode of every tenant's listener on a
shared server; ``real`` forwards them to a shared server, whose other tenants could then end one, so the listener
refuses its ``counters`` (``SyncCountsRefused``). ``expire_access_token`` and ``expire_refresh_token`` make tokens
expire at an instant of the clock (``tokens.py``); ``set_server_time`` answers ``unsigned.age`` and the ``Date``
header from the virtual clock (``clock.py``, ``profiles.virtual_ages``); the ``rate_limit`` fault is a token bucket
on the clock (``rules.py``).

**Open and parked requests.** A listener counts the requests it has received and not yet fully written back (open)
and, among them, those parked: waiting on something only the test ends (a sleep on the virtual clock, a hold, a black
hole, a frozen listener). A request waiting for its upstream, reading its body or writing its answer is open but not
parked; a virtual long poll is parked only while the server's last empty answer to it was built after every write the
server had answered so far (``longpoll.Park``): the listeners of a tenant count the server's answers to requests that
may write (``longpoll.Writes``), and ``note_write`` counts one the test made straight at the server, so a write ends
every park it may have news for and the poll asks the server again. ``await_parked`` answers once every open request
is parked, which is when nothing more happens at the proxy until the test moves the clock, releases something or
writes at the server (the settle condition of ProcessRig, docs/TESTING.md 2). The
pending state also carries ``received``, the log's next index: a request that arrived and finished between two
readings leaves ``open`` as it was but moves it, so the timeline that compares two readings sees it. ``abandoned``
counts the open requests whose client closed its connection: a parked request stays open and parked until what parks
it ends (the handlers are never cancelled, so a forwarded request still reaches the server as it would), but its
client no longer has it in flight, and the timeline compares a host's exchanges with the open requests less these.

**Tenant guard.** A listener opened for a tenant refuses, with 500 and the ``foreign_token`` counter, a request
carrying an access token another tenant claimed (``claim_tokens``, or learned from a login, registration or refresh
answer through that tenant's listener), so a test that leaks another test's credentials fails itself.

**Stray requests.** A listener serves only the test's own requests: those whose ``Host`` is its own address,
``127.0.0.1:<port>``, and that carry no Fetch-metadata header (``Sec-Fetch-*``). Any local process can reach a loopback
port, and some probe new ones (Node's ``fetch`` of ``GET /`` for ``localhost:<port>``). The ``Host`` rule refuses
every probe that names another address; the header rule adds those that name the listener's own address from a client
that sends the headers on every request, browsers and Node's ``fetch`` (Electron's included), but not one from Deno's
or Bun's ``fetch``, which send none, or from curl. No client of a test sends them (URLSession, aiohttp, tuwunel's
reqwest, Python's ``http.client``). The listener answers a stray 421 at once, without logging, counting, matching,
parking or forwarding it, and counts it apart per ``METHOD path`` (the ``strays`` command, which no reset clears and
every listener answers), so a stray never shows in what a test asserts.

**Wire bytes.** ``capture_wire`` with ``on`` true makes a listener keep every request it serves as it arrived, before
any rule, profile or emulation sees it: the method, the request target exactly as sent (path and query, undecoded), the
HTTP version, every header in the client's order with its bytes, and the body. ``wire`` answers the kept requests from
the log index ``since`` on, the body in base64 (``wire.py``), so a test can compare the bytes two clients sent (BB-A18:
requests are byte-identical whatever the client's locale). Off by default: no other listener keeps a body.

**Stopping.** Closing a listener, or the process, cancels every request it still handles (black holes, holds and
sleeps included) and closes their connections at once: nothing waits for a shutdown grace.
"""

import argparse
import asyncio
import contextlib
import json
import re
import socket
import struct
import sys
from pathlib import Path

import aiohttp
from aiohttp import web

import longpoll
import profiles as profile_module
import ranges
import wire as wire_module
from clock import RealClock, VirtualClock
from counters import LOG_LIMIT, Counters
from guest_rules import GuestRuleError, GuestRules, load_guest_list
from jsonrewrite import apply_rules
from rules import RuleError, RuleSet
from spec_schema import SpecIndex
from threepid import ThreepidReset
from tokens import TokenExpiries
from upstream import UpstreamExchanges, origin_of

HOP_BY_HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authenticate"}
DROPPED_RESPONSE_HEADERS = HOP_BY_HOP | {"content-length", "content-encoding"}
DROPPED_REQUEST_HEADERS = HOP_BY_HOP | {"host", "content-length", "accept-encoding"}
# How long a connection cut after some body bytes (``drop_after_bytes``) stays open once those bytes left the proxy:
# a client library may drop bytes that arrive together with the connection's end. It runs on the listener's clock.
DELIVERY_GRACE_SECONDS = 0.3
# A throttled body is written in steps of a tenth of its rate, one step every 100 ms of the listener's clock.
THROTTLE_STEP_SECONDS = 0.1
TOKEN_ISSUING_PATH = re.compile(r"^/_matrix/client/(r0|v3)/(login|register|refresh)$")
FOREIGN_TOKEN = {"errcode": "M_UNKNOWN", "error": "fault proxy: the access token belongs to another tenant"}
PENDING_MEASURES = ("holds", "waiting", "black_holes", "open", "parked", "abandoned", "finishing")
# A stray request (not the test's own) is answered 421 and its connection closed.
MISDIRECTED_HEADERS = {"Connection": "close"}
# How a listener's /sync long polls end (see the module documentation).
LONG_POLL_MODES = ("upstream", "virtual", "real")
# Where the times of a listener's answers come from: the server's answer, or the listener's virtual clock.
SERVER_TIME_SOURCES = ("server", "virtual_clock")
RATE_LIMITED = {"errcode": "M_LIMIT_EXCEEDED", "error": "fault proxy: rate limited"}


class SyncCountsRefused(Exception):
    """A ``counters`` command on a listener whose shared server ends its long polls (``long_poll: real``): another
    tenant's activity could end one, so its ``/sync`` counts would not be the test's own."""


class ListenerClosed(Exception):
    """A command waited on a listener that was closed meanwhile."""


class Catalog:
    """What every listener reads and nobody changes: the spec index and the guest list, loaded once per process."""

    def __init__(self, spec_dir):
        self.spec_dir = spec_dir
        self._spec = None
        self._guest_entries = None

    @property
    def spec(self):
        if self._spec is None and self.spec_dir is not None:
            self._spec = SpecIndex(self.spec_dir)
        return self._spec

    def guest_entries(self):
        if self._guest_entries is None:
            if self.spec_dir is None:
                raise GuestRuleError("guest_strict needs --spec-dir")
            self._guest_entries = load_guest_list(self.spec_dir)
        return self._guest_entries


class Changes:
    """The condition a listener's waiting commands wait on: ``notify`` wakes every ``wait_for``, which checks its
    predicate again. It is an ``asyncio.Condition`` without the lock, because the notifiers (the clock, the request
    handlers' ``finally`` blocks) are synchronous code that could not take one."""

    def __init__(self):
        self._waiters = set()
        # Moves with every notification: a reading that carries it (``pending``'s ``version``) lets ``await_change``
        # wait for the next change after that reading, never missing one that came between the reading and the wait.
        self.version = 0

    def notify(self):
        self.version += 1
        waiters, self._waiters = self._waiters, set()
        for waiter in waiters:
            if not waiter.done():
                waiter.set_result(None)

    async def wait_for(self, predicate):
        while True:
            result = predicate()
            if result:
                return result
            waiter = asyncio.get_running_loop().create_future()
            self._waiters.add(waiter)
            try:
                await waiter
            finally:
                self._waiters.discard(waiter)


class RequestContext:
    """What rule matching and profiles need to know about one request."""

    def __init__(self, request, spec):
        self.method = request.method
        self.path = request.rel_url.raw_path
        self.query = dict(request.rel_url.query)
        self.token = _token(request)
        self.range = request.headers.get("Range")
        self.if_range = request.headers.get("If-Range")
        self.user_agent = request.headers.get("User-Agent", "")
        self.spec = spec

    @property
    def since(self):
        return "present" if "since" in self.query else "absent"


class Listener:
    """One test's proxy: a port in front of one upstream, with its own rules, counters, log, guest rules and clock."""

    def __init__(self, host, identifier, upstream, clock_kind, log_limit, tenant, long_poll):
        self.host = host
        self.id = identifier
        self.upstream = upstream.rstrip("/")
        self.tenant = tenant
        # How /sync long polls end, and why the server ends them on a shared server (``real``), else ``None``.
        self.long_poll, self.long_poll_reason = long_poll
        self.expiries = TokenExpiries()
        # Whether ``unsigned.age`` and the ``Date`` header come from the server or from the virtual clock.
        self.age_source = "server"
        self.date_source = "server"
        self.changes = Changes()
        self.clock = VirtualClock(self.changes.notify) if clock_kind == "virtual" else RealClock()
        # The answers to requests that may write at the server, shared with the tenant's other listeners
        # (``longpoll.Writes``): a parked virtual long poll stays parked only while this count stands still.
        self.writes = host.writes_for(tenant, self.upstream)
        self.writes.watch(self.changes.notify)
        self.rules = RuleSet()
        self.profiles = []
        # When set, profiles apply only to requests whose User-Agent starts with this prefix (a quirk face changes
        # Fabric's view of the server and leaves the counterparts' views alone).
        self.profile_clients = None
        self.counters = Counters(self.clock, log_limit)
        self.holds = {}
        self.recorded = []
        # The requests as they arrived (``wire.WireLog``), while ``capture_wire`` has it on; ``None`` while it is off.
        self.wire = None
        self.guests = GuestRules(host.catalog)
        self.threepid = None
        self.black_holes = 0
        # Requests received and not yet fully written back; kept apart from the counters, which a test may reset.
        self.open = 0
        # The connection of each open request, mapped to whether its client closed it (``abandoned``). A connection
        # carries one request at a time, so the connection names the request.
        self._connections = {}
        # The parks other than clock sleeps, each with the test that tells whether it still holds its request.
        self._parks = {}
        # ``await_finished`` commands waiting for entries still in flight: a test makes an entry finish only once the
        # proxy waits for it, which proves the command waits instead of answering with the entry in flight.
        self.finishing = 0
        self.foreign_token = 0
        # Stray requests answered 421 per ``METHOD path``; kept apart from the counters, which a test may reset.
        self.strays = {}
        self.previous = {}
        # The presence each access token last set, as the server applied it, shared with the tenant's other listeners
        # (``longpoll.PresenceChoices``): the asks a listener makes after a ``/sync`` request began carry it instead of
        # the request's own ``set_presence``.
        self.presence = host.presence_for(tenant, self.upstream)
        # The handler tasks of the requests this listener handles now, cancelled when it closes.
        self.tasks = set()
        # An event set at thaw while the listener is frozen, ``None`` while it is not.
        self.frozen = None
        self.closed = False
        self.runner = None
        self.site = None
        # What keeps the port taken while the listener refuses connections (``refuse``), ``None`` while it accepts.
        self.holder = None
        self.port = 0

    @property
    def session(self):
        return self.host.session

    @property
    def spec(self):
        return self.host.catalog.spec

    async def start(self, port):
        application = web.Application(client_max_size=1024**3)
        application.router.add_route("*", "/{tail:.*}", self.handle)
        # shutdown_timeout=0 is aiohttp's "no bound"; nothing is left to wait for, because ``close`` cancels every
        # handler and awaits its end before the runner shuts down.
        self.runner = web.AppRunner(application, handler_cancellation=False, access_log=None, shutdown_timeout=0)
        await self.runner.setup()
        self._watch_connections(self.runner.server)
        await self._listen(port)

    def _watch_connections(self, server):
        """Marks an open request abandoned when its client closes the connection. aiohttp tells its server of every
        lost connection (``Server.connection_lost``) and, with ``handler_cancellation=False``, nothing else: the handler
        goes on. The watch wraps that call on this listener's server only."""
        lost = server.connection_lost

        def connection_lost(handler, exc=None):
            lost(handler, exc)
            if handler in self._connections:
                self._connections[handler] = True
                self.changes.notify()

        server.connection_lost = connection_lost

    @property
    def abandoned(self):
        """The open requests whose client closed its connection."""
        return sum(1 for closed in self._connections.values() if closed)

    async def _listen(self, port):
        # SO_REUSEPORT lets ``refuse`` take the port with its holder while this socket still listens, and ``accept``
        # listen on it again while the holder still has it, so the port is never free in between.
        self.site = web.TCPSite(self.runner, "127.0.0.1", port, reuse_address=True, reuse_port=True)
        await self.site.start()
        self.port = self.site._server.sockets[0].getsockname()[1]

    async def refuse(self):
        """Stops listening and keeps the port taken, so a new connection is refused and no other listener can take the
        port before ``accept``; requests already received go on. Every connection the clients keep open is closed too,
        an idle one at once and a busy one once its request is answered, so no later request reaches the server over a
        kept-alive connection: a request made while the listener refuses is refused before any byte of it is written."""
        if self.site is not None:
            self.holder = _PortHolder(self.port)
            await self.site.stop()
            self.site = None
        for connection in self.runner.server.connections:
            # ``_connections`` holds the connections with a request open (one request per connection at a time).
            if connection in self._connections:
                connection.close()
            else:
                connection.force_close()

    async def accept(self):
        """Listens again on the port ``refuse`` kept, then lets the holder go."""
        if self.site is None:
            await self._listen(self.port)
            self.holder.close()
            self.holder = None

    async def close(self):
        """Stops listening, cancels every request still handled (its connection closes without an answer) and
        returns how many it cancelled."""
        self.closed = True
        self.writes.unwatch(self.changes.notify)
        if self.site is not None:
            await self.site.stop()
            self.site = None
        if self.holder is not None:
            self.holder.close()
            self.holder = None
        handlers = [task for task in self.tasks if not task.done()]
        for task in handlers:
            task.cancel()
        if handlers:
            await asyncio.gather(*handlers, return_exceptions=True)
        if self.runner is not None:
            await self.runner.cleanup()
            self.runner = None
        self.changes.notify()
        return len(handlers)

    # Parking: waits only the test ends.
    #
    # A request is parked from the moment it waits on something only the test ends until the test ended it, not until
    # its task next runs: a sleeper on the virtual clock counts while its deadline has not come, a hold until it is
    # released, a frozen request until the thaw, a black hole until the listener closes. A virtual long poll counts
    # only while the server's last empty answer to it was built after every write the server had answered so far
    # (``longpoll.Park``): before such an answer, or once a write was answered after it, the server may be sending news
    # no clock or release of the test ends. So right after an advance, a release or a write, the requests it woke count
    # as open and not parked, and ``await_parked`` waits for them to reach their next park or to finish instead of
    # answering with the state before they moved.

    @property
    def parked(self):
        sleeping = self.clock.parked()
        return sleeping + sum(1 for holds in self._parks.values() if holds())

    @contextlib.contextmanager
    def parking(self, holds):
        """Parks the current request while ``holds()`` is true (the test has not yet ended the wait)."""
        token = object()
        self._parks[token] = holds
        self.changes.notify()
        try:
            yield
        finally:
            del self._parks[token]
            self.changes.notify()

    async def sleep(self, seconds):
        await self.sleep_until(self.clock.now() + seconds)

    async def sleep_until(self, deadline, parks=None):
        """Waits on the listener's clock; a sleeper on the virtual clock is parked until its deadline comes, or, with
        ``parks``, while ``parks()`` holds (the virtual long poll's timer: ``longpoll.Park``)."""
        await self.clock.sleep_until(deadline, parks)

    async def _gate(self):
        """Waits, parked, while the listener is frozen."""
        while self.frozen is not None:
            thawed = self.frozen
            with self.parking(lambda: not thawed.is_set()):
                await thawed.wait()

    def freeze(self):
        if self.frozen is None:
            self.frozen = asyncio.Event()
        self.changes.notify()

    def thaw(self):
        if self.frozen is not None:
            thawed, self.frozen = self.frozen, None
            thawed.set()
        self.changes.notify()

    # Observation.

    def measure(self, measure, name=None):
        if measure == "holds":
            return sum(1 for hold in self.holds.values() if name is None or hold.name == name)
        if measure == "waiting":
            return len(self.clock.waiting())
        if measure == "black_holes":
            return self.black_holes
        if measure == "open":
            return self.open
        if measure == "parked":
            return self.parked
        if measure == "abandoned":
            return self.abandoned
        if measure == "finishing":
            return self.finishing
        raise RuleError(f"unknown pending measure {measure!r}; known: {', '.join(PENDING_MEASURES)}")

    def pending(self):
        return {
            "waiting": self.clock.waiting(),
            "holds": [hold.describe() for hold in self.holds.values()],
            "black_holes": self.black_holes,
            "open": self.open,
            "parked": self.parked,
            "abandoned": self.abandoned,
            "next_deadline_milliseconds": self.clock.next_deadline(),
            "frozen": self.frozen is not None,
            "finishing": self.finishing,
            "received": self.counters.next_index(),
            "version": self.changes.version,
        }

    async def wait_until(self, predicate):
        def checked():
            if self.closed:
                raise ListenerClosed(f"listener {self.id} was closed")
            return predicate()

        return await self.changes.wait_for(checked)

    # Requests.

    def profiles_for(self, context):
        """The profiles that apply to the request of ``context``."""
        return self.profiles_for_agent(context.user_agent)

    def profiles_for_agent(self, user_agent):
        """The profiles that apply to a request whose ``User-Agent`` is ``user_agent``."""
        if self.profile_clients is None or user_agent.startswith(self.profile_clients):
            return self.profiles
        return []

    def addressed(self, request):
        """Whether ``request`` is the test's own: it names this listener's own address, ``127.0.0.1:<port>`` (the only
        one its clients are given, ``FaultProxy.url``, and the authority every HTTP/1.1 client sends for it), and it
        carries no Fetch-metadata header, which no client of a test sends. Any local process can reach a loopback port,
        and some probe each new one (one asked ``GET /`` for ``localhost:<port>`` with Node's ``fetch``); such a request
        is not the test's and must not show in its log, counters, rules or open and parked counts."""
        if request.headers.get("Host") != f"127.0.0.1:{self.port}":
            return False
        return not any(name.lower().startswith("sec-fetch-") for name in request.headers)

    async def handle(self, request):
        if self.closed:
            request.transport.close()
            return web.Response(status=503)
        if not self.addressed(request):
            # Answered before anything counts, logs, matches a rule or parks it, and never forwarded.
            stray = f"{request.method} {request.rel_url.raw_path}"
            self.strays[stray] = self.strays.get(stray, 0) + 1
            return web.Response(status=421, text="fault proxy: not addressed to this listener", headers=MISDIRECTED_HEADERS)
        task = asyncio.current_task()
        self.tasks.add(task)
        entry = None
        try:
            context = RequestContext(request, self.spec)
            body = await request.read()
            entry = self.counters.begin(context, len(body))
            if self.wire is not None:
                self.wire.keep(entry.index, request, body)
            self.open += 1
            # A connection lost while the body was read is already gone: aiohttp cleared its transport.
            self._connections[request.protocol] = request.transport is None
            self.changes.notify()
            await self._gate()
            if self.threepid is not None:
                emulated = await self.threepid.handle(self, request, context, body)
                if emulated is not None:
                    return await self._write(request, entry, WritePlan(), *emulated)
            return await self._pipeline(request, context, body, entry)
        finally:
            if entry is not None:
                self.counters.end(entry)
                self.open -= 1
                self._connections.pop(request.protocol, None)
            self.tasks.discard(task)
            self.changes.notify()

    async def upstream_json(self, method, path, token=None, body=None):
        """One request of the proxy's own to the upstream (the upgrade emulation's operator calls): status and JSON. One
        that may write moves the write count when it ends (``longpoll.Writes``)."""
        headers = {"Authorization": f"Bearer {token}"} if token else {}
        data = json.dumps(body).encode("utf-8") if body is not None else None
        if data is not None:
            headers["Content-Type"] = "application/json"
        try:
            async with self.host.exchanges.admission(origin_of(self.upstream), method):
                async with self.session.request(method, self.upstream + path, headers=headers, data=data) as response:
                    payload = await response.read()
                    try:
                        return response.status, json.loads(payload)
                    except ValueError:
                        return response.status, {}
        finally:
            if longpoll.may_write(method, path):
                self.writes.answered()

    def now_milliseconds(self):
        """The listener clock's time in whole milliseconds."""
        return round(self.clock.now() * 1000)

    async def _pipeline(self, request, context, body, entry):
        json_headers = {"Content-Type": "application/json"}
        if self.host.is_foreign(self, context.token):
            self.foreign_token += 1
            entry.faults.append("foreign_token")
            return await self._write(request, entry, WritePlan(), 500, json_headers, json.dumps(FOREIGN_TOKEN).encode())
        expired = self.expiries.rejection(context.method, context.path, context.token, body, self.now_milliseconds())
        if expired is not None:
            entry.faults.append("token_expired")
            return await self._write(request, entry, WritePlan(), 401, json_headers, json.dumps(expired).encode("utf-8"))
        rejection = self.guests.rejection(context)
        if rejection is not None:
            entry.faults.append("guest_rule")
            status, document = rejection
            return await self._write(request, entry, WritePlan(), status, json_headers, json.dumps(document).encode("utf-8"))
        faults = self.rules.take_matching(context)
        entry.faults.extend(fault["kind"] for fault in faults)
        plan = WritePlan()
        for fault in faults:
            kind = fault["kind"]
            if kind == "delay" and fault.get("at", "request") == "request":
                await self.sleep(fault["milliseconds"] / 1000)
            elif kind == "black_hole":
                self.black_holes += 1
                with self.parking(lambda: True):
                    await asyncio.get_running_loop().create_future()
            elif kind == "replace" and fault.get("forward", "never") == "never":
                return await self._write(request, entry, plan, *_replacement(fault))
            elif kind == "rate_limit":
                retry = fault["bucket"].take(self.now_milliseconds())
                if retry is not None:
                    return await self._write(request, entry, plan, *_rate_limited(retry))
        range_faults = [fault for fault in faults if fault["kind"] == "serve_ranges"]
        routes = [fault["url"] for fault in faults if fault["kind"] == "forward"]
        target = routes[-1] if routes else self.upstream + context.path
        emulated = None
        if self.guests.is_upgrade(context, body):
            entry.faults.append("upgrade_emulation")
            emulated_status, document, forward_body = await self.guests.emulate(self, context, body)
            if forward_body is not None:
                body = forward_body
            else:
                emulated = (emulated_status, dict(json_headers), json.dumps(document).encode("utf-8"))
        long_poll = longpoll.timeout_of(context.method, context.path, context.query) if self.long_poll == "virtual" else None
        if emulated is not None:
            status, headers, payload = emulated
        elif routes:
            status, headers, payload = await self._forward_written(
                request, context, body, target, strip_ranges=bool(range_faults))
        else:
            if long_poll is not None:
                entry.faults.append("virtual_long_poll")
            status, headers, payload = await self._ask_upstream(
                request, context, body, target, long_poll, strip_ranges=bool(range_faults))
        self.host.learn_tokens(self, context, status, payload)
        payload = self._rewrite(context, faults, headers, payload)
        if TOKEN_ISSUING_PATH.match(context.path) is not None:
            self.expiries.issued(status, payload, self.now_milliseconds())
        for fault in range_faults:
            status, headers, payload = ranges.serve(fault, request.headers, status, headers, payload)
        for fault in faults:
            kind = fault["kind"]
            if kind == "delay" and fault.get("at") == "first_byte":
                await self.sleep(fault["milliseconds"] / 1000)
            elif kind == "hold":
                await self._hold(fault, context)
            elif kind == "drop_after_forward":
                entry.status = None
                request.transport.close()
                return web.Response(status=500)
            elif kind == "replace":
                status, replaced_headers, payload = _replacement(fault)
                headers.update(replaced_headers)
            elif kind == "duplicate":
                payload = self.previous.get((context.method, context.path), payload)
            elif kind == "delay" and fault.get("at") == "body":
                plan.body_delay = fault["milliseconds"] / 1000
            elif kind == "throttle":
                plan.bytes_per_second = fault["bytes_per_second"]
            elif kind == "truncate":
                plan.truncate_at = fault["at_byte"]
            elif kind == "drop_after_bytes":
                plan.truncate_at = fault["bytes"]
                plan.deliver_before_close = True
            elif kind == "record":
                self.recorded.append(
                    {"path": context.path, "status": status, "body": payload.decode("utf-8", errors="replace")}
                )
        self.previous[(context.method, context.path)] = payload
        self.guests.observe(context, status, payload)
        return await self._write(request, entry, plan, status, headers, payload)

    async def _ask_upstream(self, request, context, body, target, long_poll, strip_ranges=False):
        """The upstream's answer to a request no rule routed elsewhere: a long poll of ``long_poll`` milliseconds
        answered on the listener's clock (``_long_poll``), any other request forwarded, and a ``/sync`` answer that is
        torn asked again (``_untorn``). The presence the request sets is recorded as it goes to the server and taken
        back if the server refuses it (``longpoll.PresenceChoices``), so the listener's later asks for this or an
        older request carry it."""
        presence = self.presence.began(context, body)
        if long_poll is not None:
            status, headers, payload = await self._long_poll(request, context, body, target, long_poll)
        else:
            status, headers, payload = self._as_asked(context, await self._forward_written(
                request, context, body, target, strip_ranges=strip_ranges))
            if context.method == "GET" and longpoll.SYNC_PATH.search(context.path):
                status, headers, payload = await self._untorn(request, context, body, target, status, headers, payload)
        self.presence.answered(presence, status)
        return status, headers, payload

    async def _long_poll(self, request, context, body, target, timeout):
        """Answers a ``/sync`` long poll of ``timeout`` milliseconds on the listener's clock (``longpoll.py``): asks the
        server with ``timeout=0`` and passes on an answer with news or an error; after an empty one, asks it with a
        long upstream timeout, passes on an answer with news to the client's own ``since``, swallows an empty one and
        asks again from its ``next_batch`` (an initial sync asks again as one); news from such a later token, or the
        clock moving ``timeout`` past the moment the long poll began, makes it ask once more from the client's
        ``since`` with ``timeout=0`` and pass that answer on, an empty one with ``next_batch`` set to the client's
        ``since``. The request counts as parked only while the server's last empty answer to it was built after every
        write the server had answered so far (``longpoll.Park``): an empty ``timeout=0`` answer is asked again when a
        write was answered while it was out, and a write answered while the poll is parked makes it ask again with
        ``timeout=0``, passing on an answer with news; so news on its way to the client never counts as parked. Every
        answer is read as the client asked for it (``_as_asked``): presence its filter left out is removed before the
        listener looks for news."""
        since = context.query.get("since")
        park = longpoll.Park(self.writes, self.changes.notify)
        # The deadline is taken now, not when the timer's task first runs: an advance in between must count. The timer
        # is a sleeper from now on (its deadline is among the clock's), parked only while ``park`` holds.
        timer = asyncio.ensure_future(self.sleep_until(self.clock.now() + timeout / 1000, parks=park.holds))
        # The ``timeout=0`` ask out now and the write count its empty answer parks the poll at: the first ask is the
        # client's request, whose own write (its ``set_presence``) the server made before it built the answer.
        check = asyncio.ensure_future(
            self._forward_written(request, context, body, target, query=self._client_since_query(context, since)))
        basis = self.writes.count + (1 if longpoll.may_write(context.method, context.path) else 0)
        upstream = None
        doubt = None
        asked = since
        long_asks = 0
        answer = None
        try:
            while True:
                await asyncio.wait(
                    {task for task in (timer, check, upstream, doubt) if task is not None},
                    return_when=asyncio.FIRST_COMPLETED)
                if check is not None and check.done():
                    status, headers, payload = self._as_asked(context, check.result())
                    check = None
                    document = longpoll.document_of(status, payload)
                    if document is None or longpoll.has_news(document):
                        park.ended()
                        answer = await self._untorn(request, context, body, target, status, headers, payload)
                        break
                    if self.writes.count != basis:
                        # A write the server answered while the ask was out may be missing from its answer.
                        check, basis = self._check(request, context, body, target, since), self.writes.count
                        continue
                    park.confirm(basis)
                    doubt = asyncio.ensure_future(park.doubted())
                    if upstream is None and long_asks < longpoll.EMPTY_ANSWER_LIMIT and not timer.done():
                        upstream = self._long_ask(request, context, body, target, asked)
                elif upstream is not None and upstream.done():
                    status, headers, payload = self._as_asked(context, upstream.result())
                    upstream = None
                    long_asks += 1
                    document = longpoll.document_of(status, payload)
                    if document is None or longpoll.has_news(document):
                        park.ended()
                        if asked == since:
                            answer = await self._untorn(request, context, body, target, status, headers, payload)
                        # Else an answer the listener swallowed may have passed over an event the server had not
                        # finished writing when it built that answer; the final answer from the client's own token
                        # holds everything since.
                        break
                    next_batch = document.get("next_batch")
                    if since is not None and isinstance(next_batch, str):
                        asked = next_batch
                    if long_asks < longpoll.EMPTY_ANSWER_LIMIT and not timer.done():
                        upstream = self._long_ask(request, context, body, target, asked)
                elif doubt is not None and doubt.done():
                    # A write was answered after the park was confirmed: its news may be on its way to the long ask.
                    doubt = None
                    check, basis = self._check(request, context, body, target, since), self.writes.count
                elif timer.done():
                    break
        finally:
            waiting = [task for task in (timer, check, upstream, doubt) if task is not None]
            for task in waiting:
                task.cancel()
            await asyncio.gather(*waiting, return_exceptions=True)
        if answer is not None:
            return answer
        query = longpoll.upstream_query(context.query, since, 0, self.presence.current(context))
        last = await self._forward(request, context, body, target, query=query)
        status, headers, payload = await self._untorn(request, context, body, target, *self._as_asked(context, last))
        document = longpoll.document_of(status, payload)
        if since is not None and document is not None and not longpoll.has_news(document):
            payload = longpoll.with_next_batch(document, since)
        return status, headers, payload

    def _client_since_query(self, context, since):
        """The query of a ``timeout=0`` ask from the client's own ``since``, with the token's latest presence."""
        return longpoll.upstream_query(context.query, since, 0, self.presence.current(context))

    def _check(self, request, context, body, target, since):
        """A ``timeout=0`` ask of the long poll's own from the client's ``since``, started now: whether the server has
        news for the client after every write it answered before the ask went out."""
        query = self._client_since_query(context, since)
        return asyncio.ensure_future(self._forward(request, context, body, target, query=query))

    def _long_ask(self, request, context, body, target, asked):
        """A long upstream ask from ``asked``, started now: the server answers it once something for the user arrives
        (``longpoll.UPSTREAM_TIMEOUT_MILLISECONDS``)."""
        query = longpoll.upstream_query(
            context.query, asked, longpoll.UPSTREAM_TIMEOUT_MILLISECONDS, self.presence.current(context))
        return asyncio.ensure_future(self._forward(request, context, body, target, query=query, waits_for_news=True))

    async def _forward_written(self, request, context, body, target, strip_ranges=False, query=None):
        """``_forward`` for the client's own request (a long poll's first ask among them): when it may write
        (``longpoll.may_write``), the write count moves once it ended, answered or not, so every park it may have news
        for asks the server again."""
        try:
            return await self._forward(request, context, body, target, strip_ranges=strip_ranges, query=query)
        finally:
            if longpoll.may_write(context.method, context.path):
                self.writes.answered()

    async def _untorn(self, request, context, body, target, status, headers, payload):
        """The ``/sync`` answer to pass on in place of ``status, headers, payload``: the answer itself unless it is torn
        (``longpoll.torn``: built between the server's append of a state event and its update of the room's state),
        else the first of up to ``longpoll.TORN_ANSWER_LIMIT`` asks with the client's own query and ``timeout=0`` that
        is not torn, or the last of them."""
        every_state_type = longpoll.keeps_every_state_type(context.query)
        for _ in range(longpoll.TORN_ANSWER_LIMIT):
            document = longpoll.document_of(status, payload)
            if document is None or not longpoll.torn(document, every_state_type):
                break
            query = longpoll.upstream_query(context.query, context.query.get("since"), 0, self.presence.current(context))
            answer = await self._forward(request, context, body, target, query=query)
            status, headers, payload = self._as_asked(context, answer)
        return status, headers, payload

    def _as_asked(self, context, answer):
        """``answer`` (status, headers, payload) to a ``/sync`` ask of a virtual listener as a server that honours the
        client's presence filter gives it: without its ``presence`` when the client asked for none
        (``longpoll.excludes_presence``), so presence alone is no news for that client and none reaches it. tuwunel
        1.9.3 sends such a client presence anyway and writes the user's own again at a ``/sync`` once the last write is
        30 s old in real time; passed on, that would end a parked poll at a moment set by how long the run took. Every
        other answer, and every answer of another mode's listener, is returned as it is."""
        status, headers, payload = answer
        if self.long_poll != "virtual" or context.method != "GET" or longpoll.SYNC_PATH.search(context.path) is None:
            return answer
        if not longpoll.excludes_presence(context.query):
            return answer
        document = longpoll.document_of(status, payload)
        if document is None or "presence" not in document:
            return answer
        return status, headers, longpoll.without_presence(document)

    async def _forward(self, request, context, body, target, strip_ranges=False, query=None, waits_for_news=False):
        """Sends the request to ``target`` and returns the answer as it came: a redirect is the client's to follow
        (a browser keeps the cookies it sets and may be sent to a custom scheme no proxy can open), never the
        proxy's. ``query`` replaces the client's query (the virtual long poll's asks); profiles still rewrite it. A
        connection the server turned away is asked again once another exchange with it ends (``upstream.py``);
        ``waits_for_news`` marks a long ask, which the server may hold until news arrives."""
        query = profile_module.rewrite_request(
            self.profiles_for(context), context.method, context.path, context.query if query is None else query
        )
        dropped = DROPPED_REQUEST_HEADERS | ({"range", "if-range"} if strip_ranges else set())
        headers = {k: v for k, v in request.headers.items() if k.lower() not in dropped}
        headers["Accept-Encoding"] = "identity"

        async def send():
            async with self.session.request(
                request.method, target, params=query, headers=headers, data=body or None, allow_redirects=False
            ) as response:
                payload = await response.read()
                forwarded = {k: v for k, v in response.headers.items() if k.lower() not in DROPPED_RESPONSE_HEADERS}
                return response.status, forwarded, payload

        return await self.host.exchanges.exchange(origin_of(target), request.method, send, waits_for_news=waits_for_news)

    def _rewrite(self, context, faults, headers, payload):
        """The forwarded answer's body after the listener's server time, its profiles and the request's rewrite rules
        that are still in place (a rule removed while the request was in flight rewrites nothing more), and its
        ``Date`` header after the server time and the profiles (set in ``headers``)."""
        rewrite_rules = [
            rule for fault in faults if fault["kind"] == "rewrite" and self.rules.holds(fault) for rule in fault["rules"]
        ]
        profiles = self.profiles_for(context)
        ages = self.age_source == "virtual_clock"
        is_json = "json" in _header(headers, "Content-Type", "")
        if is_json and (profiles or rewrite_rules or ages):
            try:
                document = json.loads(payload)
            except ValueError:
                document = None
            if document is not None:
                if ages:
                    document = profile_module.virtual_ages(document, self.clock)
                document = profile_module.rewrite_document(profiles, context, document)
                document = apply_rules(document, rewrite_rules)
                payload = json.dumps(document, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        profile_module.rewrite_answer_date(headers, profiles, self.date_source, self.clock)
        return payload

    async def _hold(self, fault, context):
        hold = Hold(fault.get("name"), fault.get("until"), context)
        self.holds[hold.id] = hold
        self.changes.notify()
        try:
            await hold.wait(self)
        finally:
            self.holds.pop(hold.id, None)
            self.changes.notify()

    async def _write(self, request, entry, plan, status, headers, payload):
        """Writes the answer completely before the handler returns, so a request stops counting as open only once
        its last byte was handed to the connection. An answer the listener made up (a fault's, an expired token's)
        carries the virtual clock's ``Date`` when the listener answers server time from it."""
        await self._gate()
        undated = profile_module.undated(self.profiles_for_agent(request.headers.get("User-Agent", "")))
        if undated:
            headers = {name: value for name, value in headers.items() if name.lower() != "date"}
        elif self.date_source == "virtual_clock" and _header(headers, "Date", None) is None:
            headers = {**headers, "Date": self.clock.http_date()}
        entry.status = status
        entry.bytes_out = len(payload)
        if plan.plain:
            response = (UndatedResponse if undated else web.Response)(status=status, headers=headers, body=payload)
            await response.prepare(request)
            await response.write_eof()
            return response
        response = (UndatedStreamResponse if undated else web.StreamResponse)(status=status, headers=headers)
        response.content_length = len(payload)
        await response.prepare(request)
        if plan.body_delay is not None:
            await self.sleep(plan.body_delay)
        data = payload if plan.truncate_at is None else payload[: plan.truncate_at]
        # A streamed body counts only the bytes handed to the connection: a client that hangs up mid-body makes the
        # next write raise, so its entry keeps the bytes it was sent instead of the whole payload (BB-A24, BB-A33).
        entry.bytes_out = 0
        if plan.bytes_per_second is None:
            await response.write(data)
            entry.bytes_out = len(data)
        else:
            # Step k is due at a deadline counted from the body's start, so an advance past several steps releases
            # them all at once instead of one step per advance.
            step = max(1, plan.bytes_per_second // 10)
            started = self.clock.now()
            for number, offset in enumerate(range(0, len(data), step), start=1):
                chunk = data[offset : offset + step]
                await response.write(chunk)
                entry.bytes_out += len(chunk)
                await self.sleep_until(started + number * THROTTLE_STEP_SECONDS)
        if plan.truncate_at is not None:
            if plan.deliver_before_close:
                await self._deliver(request)
            request.transport.close()
            return response
        await response.write_eof()
        return response

    async def _deliver(self, request):
        """Waits until the bytes written so far have left the proxy (a write buffer limit of zero makes the
        writer's drain wait for an empty buffer), then for the delivery grace on the listener's clock, so a
        connection closed after them leaves the client holding exactly those bytes (``drop_after_bytes``)."""
        transport = request.transport
        if transport is not None and not transport.is_closing():
            transport.set_write_buffer_limits(high=0)
            await request.writer.drain()
        await self.sleep(DELIVERY_GRACE_SECONDS)


class _PortHolder:
    """Keeps a refusing listener's port taken without listening on it: a socket bound to the port and connected to an
    anchor socket of its own. A connection to the port then finds no listening socket and the kernel refuses it (the
    client's connect fails with ``ECONNREFUSED``, as for a closed port, so the request is never sent), and no ephemeral
    bind is given a port a connected socket holds. Closing a listening socket instead would free the port, and another
    listener could take it before the listener binds it again."""

    def __init__(self, port):
        self.anchor = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            self.anchor.bind(("127.0.0.1", 0))
            self.anchor.listen(16)
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
            self.socket.bind(("127.0.0.1", port))
            # A loopback connect to a listening socket completes in the kernel; nothing accepts it.
            self.socket.connect(self.anchor.getsockname())
        except OSError:
            self.close()
            raise

    def close(self):
        """Resets the holding connection (no ``TIME_WAIT`` on the port) and closes both sockets."""
        with contextlib.suppress(OSError):
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        self.socket.close()
        self.anchor.close()


class UndatedResponse(web.Response):
    """A response without a ``Date`` field: aiohttp adds one to every answer while it prepares the headers, so it is
    removed right after (the ``no-date`` profile)."""

    async def _prepare_headers(self):
        await super()._prepare_headers()
        self.headers.popall(aiohttp.hdrs.DATE, None)


class UndatedStreamResponse(web.StreamResponse):
    """A streamed response without a ``Date`` field (``UndatedResponse``)."""

    async def _prepare_headers(self):
        await super()._prepare_headers()
        self.headers.popall(aiohttp.hdrs.DATE, None)


class WritePlan:
    """How the response body is written."""

    def __init__(self):
        self.body_delay = None
        self.bytes_per_second = None
        self.truncate_at = None
        self.deliver_before_close = False

    @property
    def plain(self):
        return self.body_delay is None and self.bytes_per_second is None and self.truncate_at is None


class Hold:
    """A response waiting for a release command or an upstream condition."""

    _next = 1

    def __init__(self, name, until, context):
        self.id = Hold._next
        Hold._next += 1
        self.name = name
        self.until = until
        self.context = context
        self._event = asyncio.Event()

    def release(self):
        self._event.set()

    async def wait(self, listener):
        """Waits for a release, parked; a hold ``until`` a server condition asks the server, then waits its interval
        on the listener's clock (or until a release), and asks again."""
        condition = self.until
        if not condition:
            with listener.parking(lambda: not self._event.is_set()):
                await self._event.wait()
            return
        while not self._event.is_set():
            headers = {"Authorization": f"Bearer {condition['token']}"} if condition.get("token") else {}
            async with listener.session.get(listener.upstream + condition["path"], headers=headers) as response:
                if response.status == condition.get("status", 200):
                    return
            await self._pause(listener, condition.get("interval_seconds", 0.1))

    async def _pause(self, listener, seconds):
        released = asyncio.ensure_future(self._event.wait())
        ticked = asyncio.ensure_future(listener.sleep(seconds))
        try:
            await asyncio.wait({released, ticked}, return_when=asyncio.FIRST_COMPLETED)
        finally:
            for waiter in (released, ticked):
                waiter.cancel()
            await asyncio.gather(released, ticked, return_exceptions=True)

    def describe(self):
        described = {"id": self.id, "path": self.context.path}
        if self.name is not None:
            described["name"] = self.name
        return described


def _replacement(fault):
    body = fault.get("body", "")
    payload = body.encode("utf-8") if isinstance(body, str) else json.dumps(body).encode("utf-8")
    headers = {"Content-Type": fault.get("content_type", "application/json"), **fault.get("headers", {})}
    return fault.get("status", 500), headers, payload


def _rate_limited(retry_milliseconds):
    """The answer to a request a ``rate_limit`` bucket has no room for."""
    headers = {"Content-Type": "application/json", "Retry-After": str(-(-retry_milliseconds // 1000))}
    document = {**RATE_LIMITED, "retry_after_ms": retry_milliseconds}
    return 429, headers, json.dumps(document).encode("utf-8")


def _header(headers, name, default):
    """The value of header ``name`` in a plain dictionary, whatever the case of its key."""
    wanted = name.lower()
    return next((value for key, value in headers.items() if key.lower() == wanted), default)


def _token(request):
    authorization = request.headers.get("Authorization", "")
    if authorization.lower().startswith("bearer "):
        return authorization[7:].strip()
    return request.rel_url.query.get("access_token")


class ProxyHost:
    """The process's listeners, the upstream session they share, which tenant each claimed token belongs to, the
    write counts and presence choices the listeners of one tenant (or of one upstream, for listeners without a tenant)
    share, and the exchanges underway with each upstream (``upstream.py``)."""

    def __init__(self, catalog):
        self.catalog = catalog
        self.listeners = {}
        self._next = 1
        self.token_owners = {}
        self.session = None
        # The exchanges underway with each upstream, which a connection the server turned away waits on.
        self.exchanges = UpstreamExchanges()
        self._writes = {}
        self._presence = {}

    def writes_for(self, tenant, upstream):
        """The write count of the listeners of ``tenant``, or of ``upstream`` for a listener without a tenant
        (``longpoll.Writes``): a tenant's users share rooms only with each other, so another tenant's writes are no news
        for them, and a server of a test's own has no tenant but one upstream."""
        key = _share_key(tenant, upstream)
        writes = self._writes.get(key)
        if writes is None:
            writes = longpoll.Writes()
            self._writes[key] = writes
        return writes

    def presence_for(self, tenant, upstream):
        """The presence choices of the listeners of ``tenant``, or of ``upstream`` for a listener without a tenant
        (``longpoll.PresenceChoices``): the hosts of one account (the app and the agent) send one access token through
        listeners of their own, so a choice either made is the token's latest at every listener that asks for it."""
        key = _share_key(tenant, upstream)
        choices = self._presence.get(key)
        if choices is None:
            choices = longpoll.PresenceChoices()
            self._presence[key] = choices
        return choices

    async def start(self):
        self.session = aiohttp.ClientSession(
            timeout=aiohttp.ClientTimeout(total=None),
            auto_decompress=False,
            connector=aiohttp.TCPConnector(limit=0),
        )

    async def open_listener(self, args):
        clock = args.get("clock", "real")
        if clock not in ("real", "virtual"):
            raise RuleError(f"unknown clock {clock!r}; known: real, virtual")
        tenant = args.get("tenant")
        if tenant is not None and (not isinstance(tenant, str) or not tenant):
            raise RuleError("tenant must be a non-empty string")
        long_poll = args.get("long_poll", "upstream")
        if long_poll not in LONG_POLL_MODES:
            raise RuleError(f"unknown long poll {long_poll!r}; known: {', '.join(LONG_POLL_MODES)}")
        reason = args.get("long_poll_reason")
        if (long_poll == "real") != (isinstance(reason, str) and bool(reason)):
            raise RuleError("long_poll real needs a non-empty long_poll_reason, and only it takes one")
        listener = Listener(
            self, self._next, args["upstream"], clock, args.get("log_limit", LOG_LIMIT), tenant, (long_poll, reason)
        )
        self._next += 1
        await listener.start(args.get("port", 0))
        self.listeners[listener.id] = listener
        if tenant is not None:
            self.claim(tenant, args.get("tokens", []))
        return listener

    def listener(self, args):
        identifier = args.get("listener")
        listener = self.listeners.get(identifier)
        if listener is None:
            raise RuleError(f"no listener {identifier!r}")
        return listener

    async def close_listener(self, identifier):
        listener = self.listeners.pop(identifier, None)
        if listener is None:
            raise RuleError(f"no listener {identifier!r}")
        return await listener.close()

    def claim(self, tenant, tokens):
        for token in tokens:
            if not isinstance(token, str) or not token:
                raise RuleError("a claimed token must be a non-empty string")
            self.token_owners[token] = tenant

    def is_foreign(self, listener, token):
        if listener.tenant is None or token is None:
            return False
        return self.token_owners.get(token, listener.tenant) != listener.tenant

    def learn_tokens(self, listener, context, status, payload):
        """Claims for the listener's tenant the access token a login, registration or refresh through it issued."""
        if listener.tenant is None or status != 200 or TOKEN_ISSUING_PATH.match(context.path) is None:
            return
        try:
            token = json.loads(payload).get("access_token")
        except (ValueError, AttributeError):
            return
        if isinstance(token, str) and token:
            self.token_owners[token] = listener.tenant

    async def stop(self):
        """Closes every listener; returns how many requests that cancelled."""
        cancelled = 0
        for identifier in list(self.listeners):
            cancelled += await self.close_listener(identifier)
        if self.session is not None:
            await self.session.close()
            self.session = None
        return cancelled


def _share_key(tenant, upstream):
    """What the listeners sharing a write count and presence choices have in common: their tenant, or their upstream
    when they have none."""
    return ("tenant", tenant) if tenant is not None else ("upstream", upstream)


class ControlLoop:
    """Reads commands from standard input and answers on standard output; each command runs in its own task."""

    def __init__(self, host):
        self.host = host
        self.commands = set()

    async def run(self):
        reader = asyncio.StreamReader(limit=1024**3)
        loop = asyncio.get_running_loop()
        await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
        while True:
            line = await reader.readline()
            if not line:
                break
            command = asyncio.ensure_future(self._dispatch(line))
            self.commands.add(command)
            command.add_done_callback(self.commands.discard)

    async def cancel_commands(self):
        commands = list(self.commands)
        for command in commands:
            command.cancel()
        await asyncio.gather(*commands, return_exceptions=True)

    async def _dispatch(self, line):
        identifier = None
        try:
            message = json.loads(line)
            identifier = message["id"]
            arguments = message.get("args") or {}
            name = message["cmd"]
            handler = getattr(self, "host_" + name, None)
            if handler is not None:
                result = await handler(arguments)
            else:
                handler = getattr(self, "cmd_" + name, None)
                if handler is None:
                    raise RuleError(f"unknown command {name!r}")
                result = await handler(self.host.listener(arguments), arguments)
            _emit({"id": identifier, "ok": True, "result": result})
        except asyncio.CancelledError:
            raise
        except Exception as error:  # one bad command is answered with its error and never stops the proxy
            _emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})

    # Host commands.

    async def host_open_listener(self, args):
        listener = await self.host.open_listener(args)
        return {
            "listener": listener.id,
            "port": listener.port,
            "clock": listener.clock.kind,
            "long_poll": listener.long_poll,
        }

    async def host_close_listener(self, args):
        return {"cancelled": await self.host.close_listener(args.get("listener"))}

    async def host_claim_tokens(self, args):
        tenant = args.get("tenant")
        if not isinstance(tenant, str) or not tenant:
            raise RuleError("claim_tokens needs a tenant")
        self.host.claim(tenant, args.get("tokens", []))
        return {}

    async def host_shutdown(self, args):
        return {"cancelled": await self.host.stop()}

    # Listener commands.

    async def cmd_add_rule(self, listener, args):
        return {"rule": listener.rules.add(args["match"], args["fault"], args.get("times"))}

    async def cmd_remove_rule(self, listener, args):
        listener.rules.remove(args["rule"])
        return {}

    async def cmd_clear_rules(self, listener, args):
        listener.rules.clear()
        return {}

    async def cmd_set_profiles(self, listener, args):
        profiles = args.get("profiles", [])
        for profile in profiles:
            profile_module.validate(profile)
        if any(profile["name"] == "spec-minimum" for profile in profiles) and listener.spec is None:
            raise RuleError("spec-minimum needs --spec-dir")
        clients = args.get("user_agent_prefix")
        if clients is not None and (not isinstance(clients, str) or not clients):
            raise RuleError("user_agent_prefix must be a non-empty string")
        listener.profiles = profiles
        listener.profile_clients = clients
        return {}

    async def cmd_counters(self, listener, args):
        if listener.long_poll == "real":
            raise SyncCountsRefused(
                f"listener {listener.id} forwards long polls to a shared server ({listener.long_poll_reason}), so its "
                "/sync counts could be another tenant's doing; open it with long_poll virtual to count"
            )
        snapshot = listener.counters.snapshot()
        snapshot["guest_forbidden"] = listener.guests.forbidden
        snapshot["foreign_token"] = listener.foreign_token
        return snapshot

    async def cmd_guest_strict(self, listener, args):
        return listener.guests.configure_strict(args)

    async def cmd_guest_upgrade(self, listener, args):
        return listener.guests.configure_upgrade(args)

    async def cmd_clear_guest_upgrade(self, listener, args):
        return listener.guests.clear_upgrade()

    async def cmd_guest_state(self, listener, args):
        return listener.guests.snapshot()

    async def cmd_reset_counters(self, listener, args):
        listener.counters.reset()
        listener.changes.notify()
        return {}

    async def cmd_log(self, listener, args):
        return {"entries": listener.counters.entries_since(args.get("since", 0))}

    async def cmd_log_mark(self, listener, args):
        return {"mark": listener.counters.next_index()}

    async def cmd_strays(self, listener, args):
        return dict(listener.strays)

    async def cmd_pending(self, listener, args):
        return listener.pending()

    async def cmd_await_pending(self, listener, args):
        """Answers the pending state once ``measure`` (holds, optionally of one ``name``; waiting; black_holes; open;
        parked; abandoned; finishing) is ``at_least`` or ``equals`` a count."""
        measure = args.get("measure")
        name = args.get("name")
        listener.measure(measure, name)
        if "at_least" in args:
            target = args["at_least"]
            await listener.wait_until(lambda: listener.measure(measure, name) >= target)
        elif "equals" in args:
            target = args["equals"]
            await listener.wait_until(lambda: listener.measure(measure, name) == target)
        else:
            raise RuleError("await_pending needs at_least or equals")
        return listener.pending()

    async def cmd_await_parked(self, listener, args):
        """Answers the pending state once every open request is parked, and, with ``equals``, once that is the
        number of open requests."""
        target = args.get("equals")

        def settled():
            open_requests = listener.open
            return open_requests == listener.parked and (target is None or open_requests == target)

        await listener.wait_until(settled)
        return listener.pending()

    async def cmd_await_change(self, listener, args):
        """Answers the pending state once anything that notifies the listener's waiters happened after the reading whose
        ``version`` is ``since``: a request arrived, parked, ended or was abandoned, a hold or a clock moved. At once when
        one already did. A settle that sees its client and the listener disagree waits here instead of asking again in a
        loop."""
        since = args["since"]
        await listener.wait_until(lambda: listener.changes.version != since)
        return listener.pending()

    async def cmd_await_finished(self, listener, args):
        """Answers the log entries of ``indices`` once the listener finished every one of them; while some are still in
        flight the command counts as ``finishing`` in the pending state."""
        indices = args.get("indices", [])
        if listener.counters.unfinished(indices):
            listener.finishing += 1
            listener.changes.notify()
            try:
                await listener.wait_until(lambda: not listener.counters.unfinished(indices))
            finally:
                listener.finishing -= 1
                listener.changes.notify()
        return {"entries": listener.counters.entries_at(indices)}

    async def cmd_note_write(self, listener, args):
        """Counts a write the test made at the listener's server outside every listener (``longpoll.Writes``): every
        parked virtual long poll of the listener's tenant asks the server again before it counts as parked."""
        listener.writes.answered()
        return {}

    async def cmd_release(self, listener, args):
        released = 0
        for hold in list(listener.holds.values()):
            if args.get("hold") in (None, hold.id) and args.get("name") in (None, hold.name):
                hold.release()
                released += 1
        listener.changes.notify()
        return {"released": released}

    async def cmd_advance_clock(self, listener, args):
        listener.clock.advance(args["milliseconds"] / 1000)
        return {"now": listener.clock.now()}

    async def cmd_freeze(self, listener, args):
        listener.freeze()
        return {}

    async def cmd_thaw(self, listener, args):
        listener.thaw()
        return {}

    async def cmd_emulate_threepid(self, listener, args):
        listener.threepid = ThreepidReset(args)
        return {}

    async def cmd_threepid_follow_link(self, listener, args):
        if listener.threepid is None:
            raise RuleError("no threepid emulation")
        return listener.threepid.follow_link(args.get("only"))

    async def cmd_threepid_state(self, listener, args):
        if listener.threepid is None:
            raise RuleError("no threepid emulation")
        return listener.threepid.state()

    async def cmd_refuse(self, listener, args):
        await listener.refuse()
        return {}

    async def cmd_accept(self, listener, args):
        await listener.accept()
        return {"port": listener.port}

    async def cmd_recorded(self, listener, args):
        return {"responses": listener.recorded}

    async def cmd_capture_wire(self, listener, args):
        on = args.get("on", True)
        if not isinstance(on, bool):
            raise RuleError("capture_wire's on must be true or false")
        listener.wire = wire_module.WireLog() if on else None
        return {}

    async def cmd_wire(self, listener, args):
        if listener.wire is None:
            raise RuleError("the listener keeps no wire bytes: send capture_wire first")
        return {"requests": listener.wire.since(args.get("since", 0))}

    async def cmd_expire_access_token(self, listener, args):
        """Expires the access token ``token`` once the listener's clock passed ``after_milliseconds`` from now."""
        at = listener.now_milliseconds() + _delay(args)
        listener.expiries.expire_access(args.get("token"), at, args.get("soft_logout"))
        return {"at_milliseconds": at}

    async def cmd_expire_issued_access_tokens(self, listener, args):
        """Expires every access token an answer through the listener issues from now on, ``after_milliseconds`` after it."""
        listener.expiries.expire_issued(args.get("after_milliseconds"), args.get("soft_logout"))
        return {}

    async def cmd_expire_refresh_token(self, listener, args):
        """Expires the refresh token ``token`` once the listener's clock passed ``after_milliseconds`` from now."""
        at = listener.now_milliseconds() + _delay(args)
        listener.expiries.expire_refresh(args.get("token"), at, args.get("soft_logout"))
        return {"at_milliseconds": at}

    async def cmd_set_server_time(self, listener, args):
        """Sets where ``unsigned.age`` (``age``) and the ``Date`` header (``date``) come from: ``server`` or
        ``virtual_clock``, which needs the virtual clock."""
        age = args.get("age", "server")
        date = args.get("date", "server")
        for source in (age, date):
            if source not in SERVER_TIME_SOURCES:
                raise RuleError(f"unknown server time source {source!r}; known: {', '.join(SERVER_TIME_SOURCES)}")
        if "virtual_clock" in (age, date) and listener.clock.kind != "virtual":
            raise RuleError("server time from the clock needs the virtual clock; open the listener with clock virtual")
        listener.age_source = age
        listener.date_source = date
        return {}


def _delay(args):
    delay = args.get("after_milliseconds", 0)
    if not isinstance(delay, int) or isinstance(delay, bool) or delay < 0:
        raise RuleError("after_milliseconds must be a whole number of milliseconds, at least 0")
    return delay


def _emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


async def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--spec-dir")
    arguments = parser.parse_args()
    catalog = Catalog(Path(arguments.spec_dir) if arguments.spec_dir else None)
    host = ProxyHost(catalog)
    await host.start()
    control = ControlLoop(host)
    _emit({"event": "ready", "data": {}})
    try:
        await control.run()
    finally:
        await control.cancel_commands()
        await host.stop()


if __name__ == "__main__":
    asyncio.run(main())
