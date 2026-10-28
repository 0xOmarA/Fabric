"""Fault proxy: an aiohttp reverse proxy between Fabric and tuwunel, driven over JSON lines.

Standard input carries commands, standard output carries answers and events, standard error carries logs
(DC 20.3, ES 1.13.3). The proxy exits when standard input closes, so a crashed test leaves no proxy behind.

    -> {"id": 1, "cmd": "add_rule", "args": {"match": {...}, "fault": {...}, "times": 1}}
    <- {"id": 1, "ok": true, "result": {"rule": 1}}
    <- {"event": "listening", "data": {"port": 54321}}

Commands: add_rule, remove_rule, clear_rules, set_profiles, counters, reset_counters, log, pending,
release, advance_clock, refuse, accept, recorded, guest_strict, guest_upgrade, clear_guest_upgrade, guest_state,
emulate_threepid, threepid_follow_link, threepid_state, shutdown. See ``rules.py`` for rule matching and faults,
``guest_rules.py`` for the guest rules and ``threepid.py`` for the emulated password reset.
"""

import argparse
import asyncio
import json
import sys
from pathlib import Path

import aiohttp
from aiohttp import web

import profiles as profile_module
import ranges
from clock import RealClock, VirtualClock
from counters import LOG_LIMIT, Counters
from guest_rules import GuestRules
from jsonrewrite import apply_rules
from rules import RuleSet, RuleError
from spec_schema import SpecIndex
from threepid import ThreepidReset

HOP_BY_HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authenticate"}
DROPPED_RESPONSE_HEADERS = HOP_BY_HOP | {"content-length", "content-encoding"}
DROPPED_REQUEST_HEADERS = HOP_BY_HOP | {"host", "content-length", "accept-encoding"}
DELIVERY_GRACE_SECONDS = 0.3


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


class Proxy:
    """The proxy state shared by the HTTP handler and the control loop."""

    def __init__(self, upstream, clock, spec_dir, log_limit=LOG_LIMIT):
        self.upstream = upstream.rstrip("/")
        self.clock = clock
        self.spec_dir = spec_dir
        self._spec = None
        self.rules = RuleSet()
        self.profiles = []
        # When set, profiles apply only to requests whose User-Agent starts with this prefix (the fault-matrix sweep
        # changes Fabric's view of the server and leaves the counterparts' views alone).
        self.profile_clients = None
        self.counters = Counters(clock, log_limit)
        self.holds = {}
        self.recorded = []
        self.guests = GuestRules(spec_dir)
        self.threepid = None
        self.black_holes = 0
        self.previous = {}
        self.session = None
        self.runner = None
        self.site = None
        self.port = 0

    @property
    def spec(self):
        if self._spec is None and self.spec_dir is not None:
            self._spec = SpecIndex(self.spec_dir)
        return self._spec

    async def start(self, port):
        self.session = aiohttp.ClientSession(
            timeout=aiohttp.ClientTimeout(total=None),
            auto_decompress=False,
            connector=aiohttp.TCPConnector(limit=0),
        )
        application = web.Application(client_max_size=1024**3)
        application.router.add_route("*", "/{tail:.*}", self.handle)
        self.runner = web.AppRunner(application, handler_cancellation=False, access_log=None)
        await self.runner.setup()
        await self._listen(port)

    async def _listen(self, port):
        self.site = web.TCPSite(self.runner, "127.0.0.1", port, reuse_address=True)
        await self.site.start()
        self.port = self.site._server.sockets[0].getsockname()[1]

    async def refuse(self):
        if self.site is not None:
            await self.site.stop()
            self.site = None

    async def accept(self):
        if self.site is None:
            await self._listen(self.port)

    async def stop(self):
        for hold in self.holds.values():
            hold.release()
        await self.refuse()
        if self.runner is not None:
            await self.runner.cleanup()
        if self.session is not None:
            await self.session.close()

    def profiles_for(self, context):
        """The profiles that apply to the request of ``context``."""
        if self.profile_clients is None or context.user_agent.startswith(self.profile_clients):
            return self.profiles
        return []

    async def handle(self, request):
        context = RequestContext(request, self.spec)
        body = await request.read()
        entry = self.counters.begin(context, len(body))
        try:
            if self.threepid is not None:
                emulated = await self.threepid.handle(self, request, context, body)
                if emulated is not None:
                    return await self._write(request, entry, WritePlan(), *emulated)
            return await self._pipeline(request, context, body, entry)
        finally:
            self.counters.end(entry)

    async def upstream_json(self, method, path, token=None, body=None):
        """One request of the proxy's own to the upstream (the upgrade emulation's operator calls): status and JSON."""
        headers = {"Authorization": f"Bearer {token}"} if token else {}
        data = json.dumps(body).encode("utf-8") if body is not None else None
        if data is not None:
            headers["Content-Type"] = "application/json"
        async with self.session.request(method, self.upstream + path, headers=headers, data=data) as response:
            payload = await response.read()
            try:
                return response.status, json.loads(payload)
            except ValueError:
                return response.status, {}

    async def _pipeline(self, request, context, body, entry):
        rejection = self.guests.rejection(context)
        if rejection is not None:
            entry.faults.append("guest_rule")
            status, document = rejection
            return await self._write(
                request, entry, WritePlan(), status, {"Content-Type": "application/json"}, json.dumps(document).encode("utf-8")
            )
        faults = self.rules.take_matching(context)
        entry.faults.extend(fault["kind"] for fault in faults)
        plan = WritePlan()
        for fault in faults:
            kind = fault["kind"]
            if kind == "delay" and fault.get("at", "request") == "request":
                await self.clock.sleep(fault["milliseconds"] / 1000)
            elif kind == "black_hole":
                self.black_holes += 1
                await asyncio.get_running_loop().create_future()
            elif kind == "replace" and fault.get("forward", "never") == "never":
                return await self._write(request, entry, plan, *_replacement(fault))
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
                emulated = (emulated_status, {"Content-Type": "application/json"}, json.dumps(document).encode("utf-8"))
        if emulated is None:
            status, headers, payload = await self._forward(request, context, body, target, strip_ranges=bool(range_faults))
        else:
            status, headers, payload = emulated
        payload = self._rewrite(context, faults, headers, payload)
        for fault in range_faults:
            status, headers, payload = ranges.serve(fault, request.headers, status, headers, payload)
        for fault in faults:
            kind = fault["kind"]
            if kind == "delay" and fault.get("at") == "first_byte":
                await self.clock.sleep(fault["milliseconds"] / 1000)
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

    async def _forward(self, request, context, body, target, strip_ranges=False):
        """Sends the request to ``target`` and returns the answer as it came: a redirect is the client's to follow
        (a browser keeps the cookies it sets and may be sent to a custom scheme no proxy can open), never the
        proxy's."""
        query = profile_module.rewrite_request(self.profiles_for(context), context.method, context.path, context.query)
        dropped = DROPPED_REQUEST_HEADERS | ({"range", "if-range"} if strip_ranges else set())
        headers = {k: v for k, v in request.headers.items() if k.lower() not in dropped}
        headers["Accept-Encoding"] = "identity"
        async with self.session.request(
            request.method, target, params=query, headers=headers, data=body or None, allow_redirects=False
        ) as response:
            payload = await response.read()
            forwarded = {k: v for k, v in response.headers.items() if k.lower() not in DROPPED_RESPONSE_HEADERS}
            return response.status, forwarded, payload

    def _rewrite(self, context, faults, headers, payload):
        rewrite_rules = [rule for fault in faults if fault["kind"] == "rewrite" for rule in fault["rules"]]
        profiles = self.profiles_for(context)
        is_json = "json" in headers.get("Content-Type", headers.get("content-type", ""))
        if is_json and (profiles or rewrite_rules):
            try:
                document = json.loads(payload)
            except ValueError:
                return payload
            document = profile_module.rewrite_document(profiles, context, document)
            document = apply_rules(document, rewrite_rules)
            payload = json.dumps(document, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        shifted = profile_module.rewrite_date_header(profiles, headers.get("Date"))
        if shifted is not None:
            headers["Date"] = shifted
        return payload

    async def _hold(self, fault, context):
        hold = Hold(fault.get("name"), fault.get("until"), context)
        self.holds[hold.id] = hold
        try:
            await hold.wait(self)
        finally:
            self.holds.pop(hold.id, None)

    async def _write(self, request, entry, plan, status, headers, payload):
        entry.status = status
        entry.bytes_out = len(payload)
        if plan.plain:
            return web.Response(status=status, headers=headers, body=payload)
        response = web.StreamResponse(status=status, headers=headers)
        response.content_length = len(payload)
        await response.prepare(request)
        if plan.body_delay is not None:
            await self.clock.sleep(plan.body_delay)
        data = payload if plan.truncate_at is None else payload[: plan.truncate_at]
        # A streamed body counts only the bytes handed to the connection: a client that hangs up mid-body makes the
        # next write raise, so its entry keeps the bytes it was sent instead of the whole payload (BB-A24, BB-A33).
        entry.bytes_out = 0
        if plan.bytes_per_second is None:
            await response.write(data)
            entry.bytes_out = len(data)
        else:
            step = max(1, plan.bytes_per_second // 10)
            for offset in range(0, len(data), step):
                chunk = data[offset : offset + step]
                await response.write(chunk)
                entry.bytes_out += len(chunk)
                await self.clock.sleep(0.1)
        if plan.truncate_at is not None:
            if plan.deliver_before_close:
                await _deliver(request.transport)
            request.transport.close()
            return response
        await response.write_eof()
        return response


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

    async def wait(self, proxy):
        condition = self.until
        if not condition:
            await self._event.wait()
            return
        while not self._event.is_set():
            headers = {"Authorization": f"Bearer {condition['token']}"} if condition.get("token") else {}
            async with proxy.session.get(proxy.upstream + condition["path"], headers=headers) as response:
                if response.status == condition.get("status", 200):
                    return
            await asyncio.sleep(condition.get("interval_seconds", 0.1))

    def describe(self):
        described = {"id": self.id, "path": self.context.path}
        if self.name is not None:
            described["name"] = self.name
        return described


async def _deliver(transport):
    """Waits until the bytes written to ``transport`` have left the proxy and the client has had time to read
    them, so a connection closed after them leaves the client holding exactly those bytes (``drop_after_bytes``):
    a client library may drop bytes that arrive together with the connection's end."""
    while transport.get_write_buffer_size() > 0 and not transport.is_closing():
        await asyncio.sleep(0.01)
    await asyncio.sleep(DELIVERY_GRACE_SECONDS)


def _replacement(fault):
    body = fault.get("body", "")
    payload = body.encode("utf-8") if isinstance(body, str) else json.dumps(body).encode("utf-8")
    headers = {"Content-Type": fault.get("content_type", "application/json"), **fault.get("headers", {})}
    return fault.get("status", 500), headers, payload


def _token(request):
    authorization = request.headers.get("Authorization", "")
    if authorization.lower().startswith("bearer "):
        return authorization[7:].strip()
    return request.rel_url.query.get("access_token")


class ControlLoop:
    """Reads commands from standard input and answers on standard output."""

    def __init__(self, proxy):
        self.proxy = proxy
        self.finished = asyncio.Event()

    async def run(self):
        reader = asyncio.StreamReader(limit=1024**3)
        loop = asyncio.get_running_loop()
        await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
        while not self.finished.is_set():
            line = await reader.readline()
            if not line:
                break
            await self._dispatch(line)

    async def _dispatch(self, line):
        identifier = None
        try:
            message = json.loads(line)
            identifier = message["id"]
            handler = getattr(self, "cmd_" + message["cmd"], None)
            if handler is None:
                raise RuleError(f"unknown command {message['cmd']!r}")
            result = await handler(message.get("args") or {})
            _emit({"id": identifier, "ok": True, "result": result})
        except Exception as error:  # one bad command is answered with its error and never stops the proxy
            _emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})

    async def cmd_add_rule(self, args):
        return {"rule": self.proxy.rules.add(args["match"], args["fault"], args.get("times"))}

    async def cmd_remove_rule(self, args):
        self.proxy.rules.remove(args["rule"])
        return {}

    async def cmd_clear_rules(self, args):
        self.proxy.rules.clear()
        return {}

    async def cmd_set_profiles(self, args):
        profiles = args.get("profiles", [])
        for profile in profiles:
            profile_module.validate(profile)
        if any(profile["name"] == "spec-minimum" for profile in profiles) and self.proxy.spec is None:
            raise RuleError("spec-minimum needs --spec-dir")
        clients = args.get("user_agent_prefix")
        if clients is not None and (not isinstance(clients, str) or not clients):
            raise RuleError("user_agent_prefix must be a non-empty string")
        self.proxy.profiles = profiles
        self.proxy.profile_clients = clients
        return {}

    async def cmd_counters(self, args):
        snapshot = self.proxy.counters.snapshot()
        snapshot["guest_forbidden"] = self.proxy.guests.forbidden
        return snapshot

    async def cmd_guest_strict(self, args):
        return self.proxy.guests.configure_strict(args)

    async def cmd_guest_upgrade(self, args):
        return self.proxy.guests.configure_upgrade(args)

    async def cmd_clear_guest_upgrade(self, args):
        return self.proxy.guests.clear_upgrade()

    async def cmd_guest_state(self, args):
        return self.proxy.guests.snapshot()

    async def cmd_reset_counters(self, args):
        self.proxy.counters.reset()
        return {}

    async def cmd_log(self, args):
        return {"entries": self.proxy.counters.entries_since(args.get("since", 0))}

    async def cmd_log_mark(self, args):
        return {"mark": self.proxy.counters.next_index()}

    async def cmd_pending(self, args):
        proxy = self.proxy
        return {
            "waiting": proxy.clock.waiting(),
            "holds": [hold.describe() for hold in proxy.holds.values()],
            "black_holes": proxy.black_holes,
            "in_flight": proxy.counters.in_flight_total(),
        }

    async def cmd_release(self, args):
        released = 0
        for hold in list(self.proxy.holds.values()):
            if args.get("hold") in (None, hold.id) and args.get("name") in (None, hold.name):
                hold.release()
                released += 1
        return {"released": released}

    async def cmd_advance_clock(self, args):
        self.proxy.clock.advance(args["milliseconds"] / 1000)
        return {"now": self.proxy.clock.now()}

    async def cmd_refuse(self, args):
        await self.proxy.refuse()
        return {}

    async def cmd_accept(self, args):
        await self.proxy.accept()
        return {"port": self.proxy.port}

    async def cmd_recorded(self, args):
        return {"responses": self.proxy.recorded}

    async def cmd_emulate_threepid(self, args):
        self.proxy.threepid = ThreepidReset(args)
        return {}

    async def cmd_threepid_follow_link(self, args):
        if self.proxy.threepid is None:
            raise RuleError("no threepid emulation")
        return self.proxy.threepid.follow_link()

    async def cmd_threepid_state(self, args):
        if self.proxy.threepid is None:
            raise RuleError("no threepid emulation")
        return self.proxy.threepid.state()

    async def cmd_shutdown(self, args):
        self.finished.set()
        return {}


def _emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


async def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--upstream", required=True)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--clock", choices=("real", "virtual"), default="real")
    parser.add_argument("--spec-dir")
    parser.add_argument("--log-limit", type=int, default=LOG_LIMIT)
    arguments = parser.parse_args()
    clock = VirtualClock() if arguments.clock == "virtual" else RealClock()
    spec_dir = Path(arguments.spec_dir) if arguments.spec_dir else None
    proxy = Proxy(arguments.upstream, clock, spec_dir, arguments.log_limit)
    await proxy.start(arguments.port)
    _emit({"event": "listening", "data": {"port": proxy.port, "clock": clock.kind}})
    try:
        await ControlLoop(proxy).run()
    finally:
        await proxy.stop()


if __name__ == "__main__":
    asyncio.run(main())
