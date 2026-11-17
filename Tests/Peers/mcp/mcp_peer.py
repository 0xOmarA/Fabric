"""The MCP client peer: the official MCP Python SDK (mcp 2.3.0) driven over JSON lines (agent access 17.2).

One peer is one client app. Commands arrive on standard input, answers and events leave on standard output, logs go
to standard error, and the peer exits when standard input closes.

    -> {"id": 1, "cmd": "connect", "args": {"command": "...", "args": [...], "env": {...}, "era": "auto",
                                            "client_info": {"name": "claude-code", "version": "2.1.0"}, "elicitation": "declined"}}
    <- {"id": 1, "ok": true, "result": {"protocol_version": "2026-07-28"}}
    <- {"event": "schema_violation", "data": {"revision": "...", "message": "..."}}

With --schema-dir, every message the server writes is validated against the official schema.json of the negotiated
revision (the pinned copies in .tools/mcp-spec); a violation is a schema_violation event and is counted in
schema_report, which tests read at teardown.

Commands: connect, list_tools, list_tools_page, call_tool, list_resources, list_resource_templates, read_resource, raw,
status, schema_report, validate, same_json, server_lines, subscribe, notices, disconnect; start_call, call_progress, cancel_call and finish_call drive one
call in the background with a progress token, so a test moves the server's clock while the call runs and reads the progress
the server wrote for it; call_tool_rounds makes one round of a tools/call that may answer input_required, with the state
and answer it is given. A connect with "elicitation": "accept" or "decline" declares form elicitation and answers every form so.

`server_lines {"from": n}` answers every line the server wrote to the SDK from the n-th on, oldest first, each as
`{"method": <the request it answers, or the notification's own method>, "message": <the JSON value>}`, and `next`,
the index to read from next time: what an agent's model is shown besides the answers' data, which AA-G17 reads.

`subscribe {"uris": [...]}` subscribes as the negotiated era does: `resources/subscribe` for each URI on a 2025 session,
one `subscriptions/listen` stream naming them on a 2026-07-28 one (held until disconnect); it answers once the server
acknowledged. `notices {"from": n, "method": m, "until": uri, "count": k}` answers, once it has been read, the first
notification of `method` from the n-th server line on whose `params.uri` is `until` (any, without `until`; the k-th such,
with `count`): every notification of `method` read from line n up to and including it, and `next`. It waits for the
line to be read, never on a clock.

`raw` drives the server command without the SDK (17.2): `{"action": "start", "command", "args", "env"}` starts it,
`{"action": "line", "text" | "base64" | "filler", "answers": n}` writes one line as given (bad JSON, batches, unknown
methods, over-long and non-UTF-8 lines) and reads exactly n answers, and `{"action": "end"}` closes its stdin and reads
stdout and stderr to their end. It reads in lockstep, so nothing waits on the clock. Every line read is validated as
the SDK's are; schema_report also counts `"id": null` lines and, per answered method, the answers whose server info
carried an icon.

`begin_call` (`handle`, `name`, `arguments`) starts a tool call and answers once the SDK has written its request,
leaving the call running, so a command sent after it (another call) reaches the server after it; `await_call`
(`handle`) answers that call's result, as `call_tool` answers, once the server answered it. Both are event-driven: the
write is seen by the transport tap, never waited for on a clock.
"""

import argparse
import asyncio
import base64
import hashlib
import json
import logging
import os
import signal
import sys
from contextlib import AsyncExitStack
from pathlib import Path

import mcp.client.session as session_module
import mcp.client.stdio as stdio_module
from jsonschema import Draft7Validator, Draft202012Validator
from jsonschema.exceptions import SchemaError
from mcp import Client, MCPError
from mcp.client.stdio import StdioServerParameters
from mcp.shared.tool_name_validation import validate_tool_name
from mcp.types import ElicitResult, Implementation

LOG = logging.getLogger("mcp-peer")

RESULT_DEFINITIONS = {
    "initialize": ["InitializeResult"],
    "server/discover": ["DiscoverResult"],
    "tools/list": ["ListToolsResult"],
    "tools/call": ["CallToolResult", "InputRequiredResult"],
    "resources/list": ["ListResourcesResult"],
    "resources/templates/list": ["ListResourceTemplatesResult"],
    "resources/read": ["ReadResourceResult", "InputRequiredResult"],
    "prompts/list": ["ListPromptsResult"],
    "prompts/get": ["GetPromptResult"],
    "subscriptions/listen": ["SubscriptionsListenResult"],
}


def emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


class SchemaOracle:
    """Validates server messages against the official schema of one revision."""

    def __init__(self, folder):
        self.folder = Path(folder) if folder else None
        self.cache = {}
        self.revision = None
        self.requests = {}
        self.pending = []
        self.checked = 0
        self.violations = []
        # Lines whose `id` member is JSON null, which no revision allows (agent access 3.7, AA-I1).
        self.null_ids = 0
        # Per answered method, how many answers carried an icon in their server info (AA-I13).
        self.icons = {}

    def note_request(self, message):
        if isinstance(message, dict) and "method" in message and "id" in message:
            self.requests[json.dumps(message["id"])] = message["method"]

    def note_line(self, line):
        if self.folder is None:
            return
        self.pending.append(line)
        if self.revision is not None:
            self.flush()

    def settle(self, revision):
        self.revision = revision
        self.flush()

    def flush(self):
        while self.pending:
            self.check(self.pending.pop(0))

    def schema(self, name):
        key = (self.revision, name)
        if key not in self.cache:
            document = json.loads((self.folder / self.revision / "schema.json").read_text())
            definitions = "$defs" if "$defs" in document else "definitions"
            wrapper = dict(document)
            wrapper["$ref"] = f"#/{definitions}/{name}"
            validator = Draft202012Validator if definitions == "$defs" else Draft7Validator
            self.cache[key] = (validator(wrapper), name in document.get(definitions, {}))
        return self.cache[key]

    def matches(self, name, value):
        validator, known = self.schema(name)
        return known and validator.is_valid(value)

    def check(self, line):
        self.checked += 1
        try:
            message = json.loads(line)
        except ValueError:
            self.violate("not JSON")
            return
        self.note_shape(message)
        names = []
        if "method" in message and "id" in message:
            names = [["JSONRPCRequest"], ["ElicitRequest"] if message["method"] == "elicitation/create" else []]
            body = [message, message]
        elif "method" in message:
            names = [["JSONRPCNotification"]]
            body = [message]
        elif "error" in message:
            names = [["JSONRPCErrorResponse", "JSONRPCError"]]
            body = [message]
        elif "result" in message:
            method = self.requests.get(json.dumps(message.get("id")))
            names = [["JSONRPCResultResponse", "JSONRPCResponse"], RESULT_DEFINITIONS.get(method, [])]
            body = [message, message["result"]]
        else:
            self.violate("neither request, notification nor response")
            return
        for candidates, value in zip(names, body):
            present = [name for name in candidates if self.schema(name)[1]]
            if present and not any(self.matches(name, value) for name in present):
                self.violate(f"{'/'.join(present)} does not accept a {message.get('method', 'response')} message")

    def note_shape(self, message):
        """Counts a null `id` and, for an answer, whether its server info carried an icon."""
        if not isinstance(message, dict):
            return
        if "id" in message and message["id"] is None:
            self.null_ids += 1
        result = message.get("result")
        if not isinstance(result, dict):
            return
        infos = [result.get("serverInfo"), (result.get("_meta") or {}).get("io.modelcontextprotocol/serverInfo")]
        if any(isinstance(info, dict) and "icons" in info for info in infos):
            method = self.requests.get(json.dumps(message.get("id")), "?")
            self.icons[method] = self.icons.get(method, 0) + 1

    def violate(self, text):
        self.violations.append({"revision": self.revision, "message": text})
        emit({"event": "schema_violation", "data": {"revision": self.revision, "message": text}})


ORACLE = SchemaOracle(None)
WRITE_HOOKS = []
# Every tools/list response line exactly as the server wrote it, oldest first, so a test compares two connections'
# listings byte for byte (AA-G1).
LISTING_LINES = []
# Every line the server wrote to the SDK's session, oldest first, as `{"method", "message"}` (`server_lines`).
SERVER_LINES = []
# Set whenever a server line is kept, so `notices` waits for the next line instead of a clock.
LINE_KEPT = None


def note_listing(line):
    """Keeps `line` when it answers a tools/list request."""
    text = line.decode() if isinstance(line, (bytes, bytearray)) else str(line)
    try:
        message = json.loads(text)
    except ValueError:
        return
    if isinstance(message, dict) and "result" in message and ORACLE.requests.get(json.dumps(message.get("id"))) == "tools/list":
        LISTING_LINES.append(text.rstrip("\n"))


PROGRESS = []
PROGRESS_ARRIVED = None


def note_progress(line):
    """Keeps every `notifications/progress` the server writes, in arrival order, whatever the SDK does with it after."""
    try:
        message = json.loads(line)
    except ValueError:
        return
    if isinstance(message, dict) and message.get("method") == "notifications/progress":
        PROGRESS.append(message.get("params", {}))
        if PROGRESS_ARRIVED is not None:
            PROGRESS_ARRIVED.set()


def progress_for(token):
    return [entry.get("progress") for entry in PROGRESS if entry.get("progressToken") == token]


def note_server_line(line):
    """Keeps every JSON line the server writes, with the method of the request it answers or its own method."""
    text = line.decode() if isinstance(line, (bytes, bytearray)) else str(line)
    try:
        message = json.loads(text)
    except ValueError:
        return
    if not isinstance(message, dict):
        return
    method = message.get("method") or ORACLE.requests.get(json.dumps(message.get("id")))
    SERVER_LINES.append({"method": method, "message": message})
    LOG.info("server line %d %s %s", len(SERVER_LINES) - 1, method, json.dumps(message.get("params", {}))[:200])
    if LINE_KEPT is not None:
        LINE_KEPT.set()


def tap_transport():
    """Sees every raw line the server writes and every message the client sends."""
    original_parse = stdio_module._parse_line

    def tapped_parse(line):
        ORACLE.note_line(line)
        note_listing(line)
        note_progress(line)
        note_server_line(line)
        return original_parse(line)

    stdio_module._parse_line = tapped_parse
    import mcp.types as types_module

    for name in ("JSONRPCRequest", "JSONRPCNotification"):
        cls = getattr(types_module, name, None)
        if cls is None:
            continue
        original_dump = cls.model_dump_json

        def dump(self, *args, __original=original_dump, **kwargs):
            text = __original(self, *args, **kwargs)
            try:
                message = json.loads(text)
                ORACLE.note_request(message)
                for hook in list(WRITE_HOOKS):
                    hook(message)
            except ValueError:
                pass
            return text

        cls.model_dump_json = dump


async def _declining_elicitation(context, params):
    """Declares elicitation (form and URL, as the SDK declares both) and declines every request at once."""
    return ElicitResult(action="decline")


async def _silent_elicitation(context, params):
    """Declares elicitation and never answers, as Claude Desktop is reported to (agent access 0.2): the request stays
    open until the session closes, which cancels this wait; nothing here waits on time."""
    await asyncio.Event().wait()


async def _accepting_form(context, params):
    """Declares elicitation and accepts every form with `{"confirm": true}`, as a person pressing Confirm does."""
    return ElicitResult(action="accept", content={"confirm": True})


async def _declining_form(context, params):
    """Declares elicitation and declines every form, as a person pressing Decline does."""
    return ElicitResult(action="decline", content=None)


# The elicitation a `connect` declares (`client_info` and `elicitation` copy a client profile, agent access 17.3):
# `none` declares no capability; `accept` and `decline` answer every form so (the fixture_confirm tests).
ELICITATION_CALLBACKS = {
    "none": None, "declined": _declining_elicitation, "silent": _silent_elicitation,
    "accept": _accepting_form, "decline": _declining_form,
}


class Peer:
    def __init__(self, log_folder):
        self.log_folder = Path(log_folder) if log_folder else None
        self.stack = None
        self.client = None
        self.errlog = None
        self.calls = []
        self.raw = None

    async def call(self, name, args):
        handler = getattr(self, "cmd_" + name, None)
        if handler is None:
            raise PeerError("unknown_command", f"unknown command {name!r}")
        return await handler(args)

    async def cmd_connect(self, args):
        if self.client is not None:
            raise PeerError("connected", "already connected")
        era = args.get("era", "auto")
        if era == "2025-06-18":
            session_module.LATEST_HANDSHAKE_VERSION = "2025-06-18"
            mode = "legacy"
        elif era == "legacy":
            session_module.LATEST_HANDSHAKE_VERSION = "2025-11-25"
            mode = "legacy"
        else:
            session_module.LATEST_HANDSHAKE_VERSION = "2025-11-25"
            mode = era
        pause = args.get("pause_pid")
        # The `server/discover` probe waits for its answer however long the host takes (docs/TESTING.md rule 2): the
        # SDK's own budget, 10 s of real time, switched a modern-era client to the legacy handshake whenever a loaded
        # machine answered late. Only against a paused host is the budget zero: there the probe's answer cannot arrive
        # before the host continues, and the host continues only once the fallback `initialize` is written, so a zero
        # budget makes the SDK's probe timeout path run at once: the same fallback, the same late answer, no wait on
        # the clock.
        session_module.DISCOVER_TIMEOUT_SECONDS = 0.0 if pause else None
        if pause:
            os.kill(int(pause), signal.SIGSTOP)

            def resume_on_initialize(message):
                if message.get("method") == "initialize":
                    os.kill(int(pause), signal.SIGCONT)
                    WRITE_HOOKS.remove(resume_on_initialize)

            WRITE_HOOKS.append(resume_on_initialize)
        self.stack = AsyncExitStack()
        log_path = (self.log_folder / f"server-{args.get('label', 'stdio')}.log") if self.log_folder else Path(os.devnull)
        self.errlog = self.stack.enter_context(open(log_path, "a"))
        parameters = StdioServerParameters(command=args["command"], args=args.get("args", []), env=args.get("env", {}))
        info = args.get("client_info")
        client = Client(
            parameters, mode=mode, cache=None,
            client_info=Implementation(name=info["name"], version=info["version"]) if info else None,
            elicitation_callback=ELICITATION_CALLBACKS.get(args.get("elicitation", "none")),
            read_timeout_seconds=args.get("read_timeout_seconds", 60))
        client._connect = _stdio_connector(parameters, self.errlog)
        self.client = await self.stack.enter_async_context(client)
        ORACLE.settle(self.client.protocol_version)
        return {"protocol_version": self.client.protocol_version}

    async def cmd_list_tools(self, args):
        start = len(LISTING_LINES)
        result = await self.client.list_tools()
        tools = list(result.tools)
        pages = 1
        while result.next_cursor:
            result = await self.client.list_tools(cursor=result.next_cursor)
            tools += result.tools
            pages += 1
        return {
            "tools": [tool.name for tool in tools],
            "pages": pages,
            "listed": [tool.model_dump(mode="json", by_alias=True, exclude_none=True) for tool in tools],
            "invalid_names": [tool.name for tool in tools if not validate_tool_name(tool.name).is_valid],
            "schema_faults": schema_faults(tools),
            "schemas_checked": sum(1 for tool in tools for schema in (tool.input_schema, tool.output_schema) if schema is not None),
            "raw": LISTING_LINES[start:],
        }

    async def cmd_list_tools_page(self, args):
        """One page of tools/list from `cursor` (none: the first), as the SDK read it: its names and its nextCursor."""
        result = await self.client.list_tools(cursor=args.get("cursor"))
        return {"tools": [tool.name for tool in result.tools], "next_cursor": result.next_cursor}

    async def cmd_call_tool(self, args):
        arguments = args.get("arguments", {})
        if "payload_bytes" in args:
            arguments = {"payload": "x" * int(args["payload_bytes"])}
        result = await self.client.call_tool(args["name"], arguments)
        return {
            "is_error": bool(result.is_error),
            "structured": result.structured_content,
            "content": [block.model_dump(by_alias=True, exclude_none=True) for block in result.content],
            "meta": result.meta,
        }

    async def cmd_call_tool_rounds(self, args):
        """One round of a tools/call that may answer input_required: with `request_state` and `answer` ("accept" or
        "decline") the round carries them, answering each key in `keys`; the answer is the input requests and state, or
        the result."""
        import mcp.types as types_module

        responses = None
        if "answer" in args:
            action = args["answer"]
            content = {"confirm": True} if action == "accept" else None
            responses = {key: types_module.ElicitResult(action=action, content=content) for key in args.get("keys", [])}
        result = await self.client.session.call_tool(
            args["name"], args.get("arguments", {}), allow_input_required=True, request_state=args.get("request_state"),
            input_responses=responses)
        if getattr(result, "result_type", None) == "input_required":
            return {"input_required": True, "keys": sorted((result.input_requests or {}).keys()), "request_state": result.request_state}
        return {
            "input_required": False,
            "is_error": bool(result.is_error),
            "structured": result.structured_content,
            "content": [block.model_dump(by_alias=True, exclude_none=True) for block in result.content],
            "meta": result.meta,
        }

    async def cmd_start_call(self, args):
        """Starts a tools/call with a progress token in the background; answers once the request is written, with the
        call's number and its progress token."""
        global PROGRESS_ARRIVED
        if PROGRESS_ARRIVED is None:
            PROGRESS_ARRIVED = asyncio.Event()
        written = asyncio.Event()
        token = {}

        def capture(message):
            if message.get("method") == "tools/call" and "value" not in token:
                token["value"] = message.get("params", {}).get("_meta", {}).get("progressToken")
                written.set()
                WRITE_HOOKS.remove(capture)

        async def ignore(progress, total, message):
            return None

        WRITE_HOOKS.append(capture)
        task = asyncio.create_task(self.client.call_tool(args["name"], args.get("arguments", {}), progress_callback=ignore))
        await written.wait()
        self.calls.append({"task": task, "token": token["value"]})
        return {"call": len(self.calls), "token": token["value"]}

    async def cmd_call_progress(self, args):
        """The progress values the server wrote for a background call, once at least `count` of them arrived."""
        call = self.calls[int(args["call"]) - 1]
        while len(progress_for(call["token"])) < int(args.get("count", 0)):
            PROGRESS_ARRIVED.clear()
            await PROGRESS_ARRIVED.wait()
        return {"progress": progress_for(call["token"])}

    async def cmd_cancel_call(self, args):
        """Abandons a background call; the SDK sends notifications/cancelled for it."""
        call = self.calls[int(args["call"]) - 1]
        call["task"].cancel()
        try:
            await call["task"]
        except BaseException:  # noqa: BLE001 - an abandoned call ends with its cancellation
            pass
        return {"cancelled": True}

    async def cmd_finish_call(self, args):
        """Waits for a background call's result, with the progress the server wrote for it before the result."""
        call = self.calls[int(args["call"]) - 1]
        result = await call["task"]
        return {
            "is_error": bool(result.is_error),
            "structured": result.structured_content,
            "progress": progress_for(call["token"]),
        }

    async def cmd_list_resources(self, args):
        result = await self.client.list_resources()
        return {"resources": [str(resource.uri) for resource in result.resources]}

    async def cmd_list_resource_templates(self, args):
        result = await self.client.list_resource_templates()
        return {"templates": [template.uri_template for template in result.resource_templates]}

    async def cmd_read_resource(self, args):
        """Reads a resource; a blob comes back as its size, SHA-256, MIME type and `_meta`. With `"report_errors": true`
        a JSON-RPC error answers `{"error": {"code", "message", "data"}}` instead of failing the command."""
        try:
            result = await self.client.read_resource(args["uri"])
        except MCPError as error:
            if not args.get("report_errors"):
                raise
            return {"error": {"code": error.error.code, "message": error.error.message, "data": error.error.data}}
        contents = []
        for item in result.contents:
            blob = getattr(item, "blob", None)
            if blob is not None:
                data = base64.b64decode(blob)
                entry = {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(), "mimeType": getattr(item, "mime_type", None)}
                meta = getattr(item, "meta", None)
                if meta:
                    entry["meta"] = meta
                contents.append(entry)
            else:
                contents.append({"text": item.text})
        return {"contents": contents}

    async def cmd_status(self, args):
        return {"connected": self.client is not None}

    async def cmd_schema_report(self, args):
        return {"checked": ORACLE.checked, "violations": ORACLE.violations, "null_ids": ORACLE.null_ids, "icons": ORACLE.icons}

    async def cmd_validate(self, args):
        """`instance` checked against the 2020-12 `schema` with `jsonschema` (AA-G2): every error's JSON Pointer and
        message, none when the instance validates."""
        validator = Draft202012Validator(args["schema"])
        errors = sorted(validator.iter_errors(args.get("instance")), key=lambda error: list(error.absolute_path))
        return {"errors": [{"path": json_pointer(error.absolute_path), "message": error.message} for error in errors]}

    async def cmd_same_json(self, args):
        """Whether `text` parses as JSON equal to `value` (AA-G2's text mirror of a structured result)."""
        try:
            parsed = json.loads(args["text"])
        except ValueError:
            return {"same": False}
        return {"same": parsed == args.get("value")}

    async def cmd_server_lines(self, args):
        start = int(args.get("from", 0))
        return {"lines": SERVER_LINES[start:], "next": len(SERVER_LINES)}

    async def cmd_subscribe(self, args):
        """Subscribes to `uris` as the negotiated era does and answers once the server acknowledged: one
        `resources/subscribe` per URI on a 2025 session, one `subscriptions/listen` stream on a 2026-07-28 one, held
        until disconnect (the SDK keeps its events; the tap keeps every line for `notices`)."""
        uris = [str(uri) for uri in args["uris"]]
        if self.client.protocol_version in ("2025-11-25", "2025-06-18"):
            for uri in uris:
                await self.client.session.subscribe_resource(uri)
            return {"era": "legacy", "honored": uris}
        subscription = await self.stack.enter_async_context(self.client.listen(resource_subscriptions=uris))
        return {"era": "modern", "honored": list(subscription.honored.resource_subscriptions or [])}

    async def cmd_notices(self, args):
        """Once read, the `count`-th notification of `method` from server line `from` on whose `params.uri` is `until`
        (any, without `until`): every notification of `method` read from `from` up to and including it, and the index
        after it."""
        global LINE_KEPT
        if LINE_KEPT is None:
            LINE_KEPT = asyncio.Event()
        start = int(args.get("from", 0))
        method = args.get("method", "notifications/resources/updated")
        until = args.get("until")
        count = int(args.get("count", 1))
        while True:
            seen = 0
            for index in range(start, len(SERVER_LINES)):
                line = SERVER_LINES[index]
                params = line["message"].get("params") or {}
                if line["method"] != method or (until is not None and params.get("uri") != until):
                    continue
                seen += 1
                if seen == count:
                    picked = [kept["message"] for kept in SERVER_LINES[start:index + 1] if kept["method"] == method]
                    return {"notices": picked, "next": index + 1}
            LINE_KEPT.clear()
            await LINE_KEPT.wait()

    async def cmd_raw(self, args):
        """A raw connection (17.2): `start` launches `command`, `line` writes one line and reads its answers, `end`
        closes stdin and reads stdout and stderr to their end."""
        action = args.get("action")
        if action == "start":
            if self.raw is not None:
                raise PeerError("raw_open", "a raw connection is already open")
            self.raw = await RawConnection.start(args)
            return {}
        if self.raw is None:
            raise PeerError("raw_closed", "no raw connection is open")
        if action == "line":
            return await self.raw.line(args)
        if action == "end":
            raw, self.raw = self.raw, None
            return await raw.end()
        raise PeerError("raw_action", f"unknown raw action {action!r}")

    async def cmd_disconnect(self, args):
        if self.stack is not None:
            await self.stack.aclose()
        self.stack = None
        self.client = None
        ORACLE.revision = None
        return {}

    async def cmd_begin_call(self, args):
        """Starts calling `name` and answers once the SDK wrote the request (or the call ended before writing it)."""
        handle = args["handle"]
        if handle in BEGUN_CALLS:
            raise PeerError("begun", f"a call is already begun as {handle!r}")
        name = args["name"]
        written = asyncio.Event()

        def note_written(message):
            if message.get("method") == "tools/call" and (message.get("params") or {}).get("name") == name:
                written.set()
                if note_written in WRITE_HOOKS:
                    WRITE_HOOKS.remove(note_written)

        async def answered():
            result = await self.client.call_tool(name, args.get("arguments", {}))
            return {
                "is_error": bool(result.is_error),
                "structured": result.structured_content,
                "content": [block.model_dump(by_alias=True, exclude_none=True) for block in result.content],
                "meta": result.meta,
            }

        WRITE_HOOKS.append(note_written)
        call = asyncio.ensure_future(answered())
        BEGUN_CALLS[handle] = call
        seen = asyncio.ensure_future(written.wait())
        try:
            await asyncio.wait({call, seen}, return_when=asyncio.FIRST_COMPLETED)
        finally:
            seen.cancel()
            if note_written in WRITE_HOOKS:
                WRITE_HOOKS.remove(note_written)
        return {"written": written.is_set()}

    async def cmd_await_call(self, args):
        """Answers the result of the call begun as `handle`, once the server answered it."""
        call = BEGUN_CALLS.pop(args["handle"], None)
        if call is None:
            raise PeerError("not_begun", f"no call is begun as {args['handle']!r}")
        return await call


# The tool calls `begin_call` started and `await_call` has not read, by their handle; one peer process is one client.
BEGUN_CALLS = {}


class RawConnection:
    """One server process the peer drives with raw lines (17.2), in lockstep: each line is written, then exactly the
    answers it asked for are read (a server notification read meanwhile is kept apart and is no answer), so nothing
    waits on the clock. Every line the server writes is validated as the SDK's are and counted in schema_report."""

    def __init__(self, process, errors):
        self.process = process
        self.errors = errors
        self.oracle = SchemaOracle(ORACLE.folder)
        self.session = None
        self.ended = False

    @classmethod
    async def start(cls, args):
        environment = args.get("env") or stdio_module.get_default_environment()
        process = await asyncio.create_subprocess_exec(
            args["command"], *args.get("args", []), env=environment, stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, limit=64 * 1024 * 1024)
        return cls(process, asyncio.ensure_future(process.stderr.read()))

    async def line(self, args):
        """Writes one line (`text`, `base64` or `filler` bytes) and reads `answers` answers; answers them and the
        notifications read on the way."""
        data = raw_bytes(args)
        sent = parse_object(data)
        if isinstance(sent, dict) and "method" in sent and "id" in sent:
            self.oracle.note_request(sent)
        try:
            self.process.stdin.write(data + b"\n")
            await self.process.stdin.drain()
        except (BrokenPipeError, ConnectionResetError):
            pass
        revision = raw_revision(sent, self.session)
        answers, notifications = [], []
        while not self.ended and len(answers) < int(args.get("answers", 0)):
            line = await self.process.stdout.readline()
            if not line:
                self.ended = True
                break
            self.read(line, revision, answers, notifications)
        if isinstance(sent, dict) and sent.get("method") == "initialize":
            version = next((answer.get("result", {}).get("protocolVersion") for answer in answers if isinstance(answer, dict)), None)
            self.session = version or self.session
        return {"answers": answers, "notifications": notifications}

    async def end(self):
        """Closes stdin and reads stdout and stderr to their end; answers what was left, stderr and the exit status."""
        if not self.process.stdin.is_closing():
            self.process.stdin.close()
        answers, notifications = [], []
        while True:
            line = await self.process.stdout.readline()
            if not line:
                break
            self.read(line, self.session or "2026-07-28", answers, notifications)
        stderr = (await self.errors).decode("utf-8", "replace")
        status = await self.process.wait()
        ORACLE.checked += self.oracle.checked
        ORACLE.violations.extend(self.oracle.violations)
        ORACLE.null_ids += self.oracle.null_ids
        for method, count in self.oracle.icons.items():
            ORACLE.icons[method] = ORACLE.icons.get(method, 0) + count
        return {"answers": answers, "notifications": notifications, "stderr": stderr, "status": status}

    def read(self, line, revision, answers, notifications):
        """Validates one line the server wrote, an answer against `revision` and anything else against the
        session's, and files it."""
        received = parse_object(line)
        is_answer = not (isinstance(received, dict) and "method" in received)
        self.oracle.revision = revision if is_answer else (self.session or "2026-07-28")
        self.oracle.check(line)
        (answers if is_answer else notifications).append(readable(received, line))


def schema_faults(tools):
    """Every listed tool's input and output schema checked against the 2020-12 meta-schema (AA-I3, AA-T3)."""
    faults = []
    for tool in tools:
        listed = tool.model_dump(mode="json", by_alias=True, exclude_none=True)
        for member in ("inputSchema", "outputSchema"):
            if member not in listed:
                continue
            try:
                Draft202012Validator.check_schema(listed[member])
            except SchemaError as error:
                faults.append({"tool": tool.name, "schema": member, "message": error.message})
    return faults


def json_pointer(path):
    """The JSON Pointer of a `jsonschema` error's absolute path."""
    return "".join("/" + str(part).replace("~", "~0").replace("/", "~1") for part in path)


def raw_bytes(step):
    """A raw step's line without its newline: `text` as UTF-8, `base64` decoded, or `filler` bytes of `x`."""
    if "text" in step:
        return step["text"].encode()
    if "base64" in step:
        return base64.b64decode(step["base64"])
    return b"x" * int(step["filler"])


def parse_object(data):
    """The JSON value of a line, or None when it is not JSON (bad JSON, non-UTF-8, filler)."""
    try:
        return json.loads(data)
    except ValueError:
        return None


def readable(received, line):
    """A line as read: its JSON value, or the text of a line that is not JSON."""
    return received if received is not None else {"unparsable": line.decode("utf-8", "replace")}


def raw_revision(sent, session):
    """The revision a raw request's answer is validated against: the one its modern `_meta` names (2026-07-28 for a
    discover, whose answer is modern whatever it named), the one an `initialize` asked for (a revision Fabric does not
    speak is answered at 2025-11-25), else the session's, else the modern one."""
    if isinstance(sent, dict):
        params = sent.get("params") if isinstance(sent.get("params"), dict) else {}
        meta = params.get("_meta") if isinstance(params.get("_meta"), dict) else {}
        if sent.get("method") == "server/discover" or "io.modelcontextprotocol/protocolVersion" in meta:
            return "2026-07-28"
        if sent.get("method") == "initialize":
            return params.get("protocolVersion") if params.get("protocolVersion") == "2025-06-18" else "2025-11-25"
    return session or "2026-07-28"


def _stdio_connector(parameters, errlog):
    """The SDK's stdio connector with the server's stderr kept in the peer's log folder."""
    from mcp.client.client import _connect_transport

    return _connect_transport(stdio_module.stdio_client(parameters, errlog=errlog))


class PeerError(Exception):
    def __init__(self, kind, message):
        super().__init__(message)
        self.kind = kind


async def serve(peer):
    loop = asyncio.get_running_loop()
    reader = asyncio.StreamReader(limit=64 * 1024 * 1024)
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    while True:
        line = await reader.readline()
        if not line:
            break
        request = json.loads(line)
        LOG.info("command %s %s", request.get("cmd"), json.dumps(request.get("args", {}))[:300])
        try:
            result = await peer.call(request["cmd"], request.get("args", {}))
            emit({"id": request["id"], "ok": True, "result": result})
        except PeerError as error:
            emit({"id": request["id"], "ok": False, "error": {"kind": error.kind, "message": str(error)}})
        except Exception as error:  # noqa: BLE001 - every failure is reported to the harness
            LOG.exception("command failed")
            emit({"id": request["id"], "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})
    try:
        await peer.cmd_disconnect({})
        if peer.raw is not None:
            await peer.raw.end()
    except Exception:  # noqa: BLE001
        LOG.exception("disconnect at exit failed")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--schema-dir")
    parser.add_argument("--log-dir")
    options = parser.parse_args()
    logging.basicConfig(level=logging.INFO, stream=sys.stderr)
    if options.log_dir:
        # Every command and every server line also go to peer.log in the log folder, so a test that waits for good
        # shows what it waits for and what the server wrote.
        trail = logging.FileHandler(Path(options.log_dir) / "peer.log")
        trail.setFormatter(logging.Formatter("%(asctime)s %(message)s"))
        LOG.addHandler(trail)
    global ORACLE
    ORACLE = SchemaOracle(options.schema_dir)
    tap_transport()
    asyncio.run(serve(Peer(options.log_dir)))


if __name__ == "__main__":
    main()
