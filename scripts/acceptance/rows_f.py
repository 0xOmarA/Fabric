"""F. Agent access (MCP)."""

from __future__ import annotations

import json
import signal
import subprocess
import threading
from typing import Any, Dict, Optional

import steps
from kit import Fail, Row, _send, plist_value, run, row

# Each revision Fabric serves (agent access 0.3) and the request that opens a session in it.
REVISIONS = [("2025-06-18", "initialize"), ("2025-11-25", "initialize"), ("2026-07-28", "server/discover")]


def exchange(bridge: str, request: Dict[str, Any], timeout: float = 20) -> Optional[Dict[str, Any]]:
    """Sends one JSON-RPC request through the bundle's `fabric-mcp` bridge (stdio, as an MCP client starts it) and
    returns the first answer, or None when none came; stdin stays open until then, since the bridge ends with it."""
    process = subprocess.Popen([bridge], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert process.stdin is not None and process.stdout is not None
    process.stdin.write(json.dumps(request) + "\n")
    process.stdin.flush()
    answer: Dict[str, Any] = {}

    def read() -> None:
        for line in process.stdout:
            if line.startswith("{"):
                answer["line"] = line
                return

    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    reader.join(timeout)
    process.stdin.close()
    try:
        process.wait(5)
    except subprocess.TimeoutExpired:
        # The bridge ends within 100 ms of its stdin's end; one that does not is stopped by its recorded pid, through
        # the runner's one guarded signal call.
        _send(process.pid, signal.SIGKILL)
        process.wait(5)
    return json.loads(answer["line"]) if "line" in answer else None


@row("F1", "The server answers while the app is closed, in each protocol revision")
def f1(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    t.wait("the app to talk to the server", lambda: t.connected(app.pid, server.port), 30)
    app.quit()
    agent = t.wait("the agent to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 30)
    service = f"{plist_value(t.bundle, 'CFBundleIdentifier')}.mcp"
    listed = run(["/bin/launchctl", "print", f"gui/{__import__('os').getuid()}/{t.instance.label}"], check=False).stdout
    t.check(f'"{service}"' in listed, f"launchd lists the instance's own Mach service {service} on its agent job")
    bridge = str(t.bundle / "Contents" / "Helpers" / "fabric-mcp")
    for number, (revision, method) in enumerate(REVISIONS, start=1):
        client = {"name": "acceptance", "version": "1"}
        if method == "initialize":
            params: Dict[str, Any] = {"protocolVersion": revision, "capabilities": {}, "clientInfo": client}
        else:
            # The stateless revision names itself and the client in each request's _meta.
            params = {"_meta": {"io.modelcontextprotocol/protocolVersion": revision,
                                "io.modelcontextprotocol/clientCapabilities": {},
                                "io.modelcontextprotocol/clientInfo": client}}
        answer = exchange(bridge, {"jsonrpc": "2.0", "id": number, "method": method, "params": params})
        if answer is None or answer.get("id") != number:
            raise Fail(f"no answer to {method} in revision {revision} through the bundle's bridge with only the agent "
                       f"(pid {agent}) running: {answer}")
        t.note(f"{revision}: {method} answered through the bundle's fabric-mcp with only the agent (pid {agent}) "
               f"running: {json.dumps(answer)[:160]}")
        t.check("result" in answer, f"the {revision} answer is a result")
