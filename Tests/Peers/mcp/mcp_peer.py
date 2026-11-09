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

Commands: connect, list_tools, list_tools_page, call_tool, list_resources, list_resource_templates, read_resource, status,
schema_report, disconnect.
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
from mcp import Client
from mcp.client.stdio import StdioServerParameters
from mcp.shared.tool_name_validation import validate_tool_name
from mcp.types import ElicitResult, Implementation

LOG = logging.getLogger("mcp-peer")
SDK_DISCOVER_TIMEOUT_SECONDS = session_module.DISCOVER_TIMEOUT_SECONDS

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

    def violate(self, text):
        self.violations.append({"revision": self.revision, "message": text})
        emit({"event": "schema_violation", "data": {"revision": self.revision, "message": text}})


ORACLE = SchemaOracle(None)
WRITE_HOOKS = []
# Every tools/list response line exactly as the server wrote it, oldest first, so a test compares two connections'
# listings byte for byte (AA-G1).
LISTING_LINES = []


def note_listing(line):
    """Keeps `line` when it answers a tools/list request."""
    text = line.decode() if isinstance(line, (bytes, bytearray)) else str(line)
    try:
        message = json.loads(text)
    except ValueError:
        return
    if isinstance(message, dict) and "result" in message and ORACLE.requests.get(json.dumps(message.get("id"))) == "tools/list":
        LISTING_LINES.append(text.rstrip("\n"))


def tap_transport():
    """Sees every raw line the server writes and every message the client sends."""
    original_parse = stdio_module._parse_line

    def tapped_parse(line):
        ORACLE.note_line(line)
        note_listing(line)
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


# The elicitation a `connect` declares (`client_info` and `elicitation` copy a client profile, agent access 17.3):
# `none` declares no capability.
ELICITATION_CALLBACKS = {"none": None, "declined": _declining_elicitation, "silent": _silent_elicitation}


class Peer:
    def __init__(self, log_folder):
        self.log_folder = Path(log_folder) if log_folder else None
        self.stack = None
        self.client = None
        self.errlog = None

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
        # Against a paused host the probe's answer cannot arrive before the host continues, and the host continues
        # only once the fallback `initialize` is written, so a zero budget makes the SDK's own probe timeout path run
        # at once instead of after its 10 s: the same fallback, the same late answer, no wait on the clock.
        session_module.DISCOVER_TIMEOUT_SECONDS = 0.0 if pause else SDK_DISCOVER_TIMEOUT_SECONDS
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

    async def cmd_list_resources(self, args):
        result = await self.client.list_resources()
        return {"resources": [str(resource.uri) for resource in result.resources]}

    async def cmd_list_resource_templates(self, args):
        result = await self.client.list_resource_templates()
        return {"templates": [template.uri_template for template in result.resource_templates]}

    async def cmd_read_resource(self, args):
        result = await self.client.read_resource(args["uri"])
        contents = []
        for item in result.contents:
            blob = getattr(item, "blob", None)
            if blob is not None:
                data = base64.b64decode(blob)
                contents.append({"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()})
            else:
                contents.append({"text": item.text})
        return {"contents": contents}

    async def cmd_status(self, args):
        return {"connected": self.client is not None}

    async def cmd_schema_report(self, args):
        return {"checked": ORACLE.checked, "violations": ORACLE.violations}

    async def cmd_disconnect(self, args):
        if self.stack is not None:
            await self.stack.aclose()
        self.stack = None
        self.client = None
        ORACLE.revision = None
        return {}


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
    except Exception:  # noqa: BLE001
        LOG.exception("disconnect at exit failed")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--schema-dir")
    parser.add_argument("--log-dir")
    options = parser.parse_args()
    logging.basicConfig(level=logging.INFO, stream=sys.stderr)
    global ORACLE
    ORACLE = SchemaOracle(options.schema_dir)
    tap_transport()
    asyncio.run(serve(Peer(options.log_dir)))


if __name__ == "__main__":
    main()
