"""An MCP client for the F rows: the official MCP Python SDK (Tests/Peers/mcp/mcp_peer.py in the tools' venv) starting
the row's own test copy's bundled helper `Contents/Helpers/fabric-mcp`, and the approval of such a client in the
test copy's Settings window.

    client = mcp_client.connect(t, app)                 # app may be None: the agent alone serves
    answer = client.initialize()                        # {"protocol_version": ..., "result": <the handshake's result>}
    names = [tool["name"] for tool in client.list_tools()]
    result = client.call("list_accounts", {})          # {"is_error", "structured", "content", "meta"}
    client.close()

`era`: "auto" (the SDK's own choice: `server/discover`, the 2026-07-28 revision), "legacy" (an `initialize` at
2025-11-25) or "2025-06-18" (an `initialize` at 2025-06-18). `python` picks the interpreter that runs the SDK, which is
the client Fabric measures (the helper's parent): `other_client(t)` gives a copy of the venv's interpreter at another
path, which Fabric measures as a different program.

The client runs in its own process (the runner's /usr/bin/python3 has no SDK), held as a `Popen`; `close()` ends it
and the helper it started through that object, never by signalling a computed pid.
"""

from __future__ import annotations

import json
import os
import plistlib
import queue
import re
import shutil
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

import kit

PEER = kit.REPO / "Tests" / "Peers" / "mcp" / "mcp_peer.py"
VENV_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"
SCHEMAS = kit.TOOLS / "mcp-spec"
ERAS = ("auto", "legacy", "2025-06-18")
# The revision each era asks for.
REVISION = {"auto": "2026-07-28", "legacy": "2025-11-25", "2025-06-18": "2025-06-18"}
FORBIDDEN_IDENTIFIERS = ("app.fabric.mac", "app.fabric.mac.dev")
NOT_APPROVED = re.compile(r"\b([A-Z0-9]{3}-[A-Z0-9]{3})\b")


class ClientError(kit.Fail):
    """The SDK client reported an error for one command (its kind and message are the evidence)."""

    def __init__(self, command: str, kind: str, message: str):
        super().__init__(f"MCP client {command}: {kind}: {message}")
        self.kind = kind
        self.message = message


def helper(t: kit.Row) -> Path:
    return t.bundle / "Contents" / "Helpers" / "fabric-mcp"


def identifier(t: kit.Row) -> str:
    with open(t.bundle / "Contents" / "Info.plist", "rb") as handle:
        return plistlib.load(handle)["CFBundleIdentifier"]


def agent_service(t: kit.Row) -> Dict[str, Any]:
    """What launchd says of the row's agent job (`launchctl print gui/<uid>/<label>`): its state, pid, program and
    whether it holds the Mach service `<identifier>.mcp`. Fails when the bundle is one of the real identities."""
    ident = identifier(t)
    if ident in FORBIDDEN_IDENTIFIERS or not ident.startswith(kit.PARALLEL_PREFIX):
        raise kit.SetupError(f"refusing to talk to {ident}.mcp: not a test copy's identity")
    printed = kit.run(["/bin/launchctl", "print", f"{kit.domain()}/{t.instance.label}"], check=False)
    state = kit.job(t.instance.label) or {}
    service = f"{ident}.mcp"
    return {"loaded": printed.returncode == 0, "state": state.get("state", ""), "pid": state.get("pid", ""),
            "program": state.get("program", ""), "service": service,
            "has_service": printed.returncode == 0 and service in printed.stdout, "text": printed.stdout}


def other_client(t: kit.Row, name: str = "other-python") -> Path:
    """A copy of the venv's interpreter at a path of the row's folder: the same code at another path, which Fabric
    measures as another program. Its standard library and site-packages are the venv's, through PYTHONHOME and
    PYTHONPATH set by `connect`."""
    source = Path(os.path.realpath(VENV_PYTHON))
    target = t.folder / name / "bin" / source.name
    if not target.exists():
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
    return target


def _site_packages() -> Path:
    return next((kit.TOOLS / "venv" / "lib").glob("python3*/site-packages"))


class Client:
    """One SDK client process with one connection to the row's helper (after `initialize`)."""

    def __init__(self, t: kit.Row, era: str = "auto", python: Optional[Path] = None, label: str = "client",
                 client_info: Optional[Dict[str, str]] = None, timeout: float = 120):
        if era not in ERAS:
            raise kit.SetupError(f"era must be one of {', '.join(ERAS)}, not {era!r}")
        self.t = t
        self.era = era
        self.label = label
        self.timeout = timeout
        self.client_info = client_info
        self.handshake: Optional[Dict[str, Any]] = None
        self.lines_read = 0
        self.seen: List[Dict[str, Any]] = []
        self.next_id = 0
        self.answers: "queue.Queue[Dict[str, Any]]" = queue.Queue()
        self.events: List[Dict[str, Any]] = []
        logs = t.folder / "mcp-clients"
        logs.mkdir(parents=True, exist_ok=True)
        self.stderr_path = logs / f"{label}.stderr"
        self.python = Path(python) if python else VENV_PYTHON
        env = {"PATH": "/usr/bin:/bin", "HOME": str(Path.home()), "PYTHONDONTWRITEBYTECODE": "1"}
        if python is not None:
            base = Path(os.path.realpath(VENV_PYTHON)).parents[1]
            env.update({"PYTHONHOME": str(base), "PYTHONPATH": str(_site_packages())})
        arguments = [str(self.python), "-I" if python is None else "-s", str(PEER), "--log-dir", str(logs)]
        if SCHEMAS.exists():
            arguments += ["--schema-dir", str(SCHEMAS)]
        self.process = subprocess.Popen(arguments, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=open(self.stderr_path, "w"), text=True, env=env, cwd=str(t.folder))
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()

    # The peer's protocol: one JSON command per line, one answer per command, events in between.

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if "event" in message:
                self.events.append(message)
            else:
                self.answers.put(message)

    def command(self, name: str, args: Optional[Dict[str, Any]] = None, timeout: Optional[float] = None) -> Any:
        if self.process.poll() is not None:
            raise kit.Fail(f"MCP client {self.label} ended (exit {self.process.returncode}): {self.stderr_tail()}")
        self.next_id += 1
        request = {"id": self.next_id, "cmd": name, "args": args or {}}
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps(request) + "\n")
        self.process.stdin.flush()
        limit = timeout or self.timeout
        deadline = time.monotonic() + limit
        while True:
            try:
                answer = self.answers.get(timeout=max(0.1, min(1.0, deadline - time.monotonic())))
            except queue.Empty:
                if self.process.poll() is not None:
                    raise kit.Fail(f"MCP client {self.label} ended during {name} (exit {self.process.returncode}): "
                                   f"{self.stderr_tail()}") from None
                if time.monotonic() > deadline:
                    raise kit.Fail(f"MCP client {self.label}: {name} got no answer within {limit:g} s") from None
                continue
            if answer.get("id") != request["id"]:
                continue
            if not answer.get("ok"):
                error = answer.get("error", {})
                raise ClientError(name, error.get("kind", "?"), error.get("message", ""))
            return answer.get("result")

    def stderr_tail(self, lines: int = 8) -> str:
        try:
            return " | ".join(self.stderr_path.read_text().strip().splitlines()[-lines:])
        except OSError:
            return ""

    # What the F rows use.

    def initialize(self) -> Dict[str, Any]:
        """The handshake in the client's era: `initialize` for the legacy eras, `server/discover` for "auto". Returns
        the negotiated revision and the handshake's own result as the server wrote it."""
        args: Dict[str, Any] = {"command": str(helper(self.t)), "args": [], "env": {}, "era": self.era,
                                "label": self.label}
        if self.client_info:
            args["client_info"] = self.client_info
        answer = self.command("connect", args)
        method = "server/discover" if self.era == "auto" else "initialize"
        result = next((line["message"].get("result") for line in self.lines()
                       if line.get("method") == method and "result" in line.get("message", {})), None)
        self.handshake = {"protocol_version": answer.get("protocol_version"), "method": method, "result": result}
        return self.handshake

    def list_tools(self) -> List[Dict[str, Any]]:
        """Every tool of `tools/list` (all pages) as listed."""
        return self.command("list_tools")["listed"]

    def call(self, name: str, arguments: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        """One `tools/call`: {"is_error", "structured", "content", "meta"}."""
        return self.command("call_tool", {"name": name, "arguments": arguments or {}})

    def list_resources(self) -> List[str]:
        return self.command("list_resources")["resources"]

    def list_resource_templates(self) -> List[str]:
        return self.command("list_resource_templates")["templates"]

    def read_resource(self, uri: str) -> Dict[str, Any]:
        """One `resources/read`: {"contents": [...]}; an error answer raises ClientError."""
        return self.command("read_resource", {"uri": uri})

    def lines(self) -> List[Dict[str, Any]]:
        """Every line the server wrote to the SDK so far, oldest first: {"method", "message"}."""
        answer = self.command("server_lines", {"from": self.lines_read})
        self.seen += answer["lines"]
        self.lines_read = answer["next"]
        return list(self.seen)

    def notifications(self) -> List[Dict[str, Any]]:
        """The notifications the server sent so far, in order: each {"method", "params"}."""
        return [{"method": line["message"]["method"], "params": line["message"].get("params", {})}
                for line in self.lines() if "id" not in line.get("message", {}) and "method" in line.get("message", {})]

    def schema_report(self) -> Dict[str, Any]:
        return self.command("schema_report")

    def close(self) -> None:
        """Ends the connection (the helper exits at its stdin's end) and the client process, through the object held."""
        if self.process.poll() is None:
            try:
                self.command("disconnect", timeout=20)
            except kit.Fail:
                pass
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
            except OSError:
                pass
            try:
                self.process.wait(10)
            except subprocess.TimeoutExpired:
                self.process.terminate()
                try:
                    self.process.wait(5)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    self.process.wait(5)




def agent_settled(t: kit.Row, app: kit.App, timeout: float = 90) -> str:
    """Waits until the app's agent registration has settled, as the app logs it ("agent registration: running" or
    "serving(...)" from the app's pid), and returns that state. A row that quits the app or replaces the job before then
    meets the registrar mid-verification, which loads the job again (a new agent process)."""
    agents: List[int] = []

    def state() -> Optional[str]:
        pid = t.agent_pid()
        if pid and pid not in agents:
            agents.append(pid)
        entries = t.log('eventMessage BEGINSWITH "agent registration: "', since=t.wall_start)
        mine = [e["eventMessage"][len("agent registration: "):] for e in entries if e.get("processID") == app.pid]
        if any(s.startswith("notRunning") for s in mine):
            said = [f"{e.get('timestamp', '')[11:23]} {e.get('processID')} {e.get('category')}: {e['eventMessage'][:160]}"
                    for e in t.log('subsystem == "app.fabric.mac.dev"', since=t.wall_start)
                    if e.get("processID") in agents]
            raise kit.Fail(f"the app's agent registration ended {mine[-1]} (states logged: {', '.join(mine)}); the "
                           f"agent processes launchd ran ({', '.join(map(str, agents)) or 'none seen'}) logged: "
                           + (" | ".join(said[-25:]) or "nothing"))
        seen[:] = mine
        return mine[-1] if mine and mine[-1].split("(")[0] in ("running", "serving") else None

    seen: List[str] = []
    try:
        settled = t.wait("the app's agent registration to settle (running or serving)", state, timeout, interval=2.0)
    except kit.Fail as failure:
        raise kit.Fail(f"{failure}; the app (pid {app.pid}) logged: {', '.join(seen) or 'no agent registration line'}; "
                       f"agent pids seen {agents}") from None
    t.note(f"the app (pid {app.pid}) logged “agent registration: {settled}”")
    return settled


RESTORE_VARIABLE = "FABRIC_F_RESTORE_MCP"


def restore_wanted() -> bool:
    return os.environ.get(RESTORE_VARIABLE) == "1"


def restored(t: kit.Row) -> bool:
    """Whether this row ran on the stand-in job of `restore_service`: such a run is never the record."""
    return bool(getattr(t, "mcp_restored", False))


def restore_service(t: kit.Row, timeout: float = 60) -> Dict[str, Any]:
    """A STAND-IN for develop before c30f31f5f (branch `agent-lifecycle`, not merged at 2026-11-13 05:40): the suite
    job the app writes into its data root has no `MachServices` (LaunchdJobRegistration.swift:106), so no helper can
    reach the agent (defect f1-f2.md 1, d8.md 1). This writes the same job with `MachServices` = `<id>.mcp` (what
    the bundle's own agent plist and c30f31f5f declare) into the row's folder, boots the app's job out and bootstraps
    this one under the same label, then waits until launchd runs it with the service. Only with
    FABRIC_F_RESTORE_MCP=1, only when the service is missing, and a row that used it fails at its end (`not_the_record`).
    Returns `agent_service`."""
    state = agent_service(t)
    if state["has_service"]:
        return state
    if not restore_wanted():
        return state
    job = t.root / f"{t.instance.label}.plist"
    if not job.exists():
        return state
    with open(job, "rb") as handle:
        values = plistlib.load(handle)
    values["MachServices"] = {f"{identifier(t)}.mcp": True}
    stand_in = t.folder / f"{t.instance.label}.stand-in.plist"
    with open(stand_in, "wb") as handle:
        plistlib.dump(values, handle, fmt=plistlib.FMT_XML)
    kit.bootout(t.instance.label)
    t.wait("launchd to forget the app's agent job", lambda: kit.job(t.instance.label) is None, 30)
    kit.run(["/bin/launchctl", "bootstrap", kit.domain(), str(stand_in)])
    t.mcp_restored = True
    state = t.wait("the stand-in agent job to run with its .mcp service",
                   lambda: (lambda s: s if s["has_service"] and s["pid"].isdigit() else None)(agent_service(t)), timeout)
    t.note(f"STAND-IN (FABRIC_F_RESTORE_MCP=1): the app's agent job had no Mach service; the runner loaded the same job "
           f"with MachServices {state['service']} (pid {state['pid']}); this run is not the record")
    return state


def not_the_record(t: kit.Row) -> None:
    """Fails a row that ran on the stand-in job, after everything else it checks held."""
    if restored(t):
        raise kit.Fail("every check above held, but only on the runner's stand-in agent job with the Mach service "
                       "added (FABRIC_F_RESTORE_MCP=1); without it no client reaches the agent (f1-f2.md 1)")


def connect(t: kit.Row, app: Optional[kit.App] = None, era: str = "auto", python: Optional[Path] = None,
            label: Optional[str] = None, client_info: Optional[Dict[str, str]] = None) -> Client:
    """A started SDK client for the row's test copy, not yet initialized. Checks first, from outside, that the
    instance's agent job is loaded and holds the copy's own `.mcp` Mach service (never the real identities'). The
    client is closed with the row: `close()` it earlier to end a connection."""
    service = restore_service(t)
    if not service["has_service"]:
        raise kit.Fail(f"launchctl print {kit.domain()}/{t.instance.label} does not list {service['service']} "
                       f"(loaded {service['loaded']}, state {service['state'] or '-'})")
    count = len(getattr(t, "mcp_clients", []))
    client = Client(t, era=era, python=python, label=label or f"client{count + 1}-{era}", client_info=client_info)
    if not hasattr(t, "mcp_clients"):
        t.mcp_clients = []
        _close_with_row(t)
    t.mcp_clients.append(client)
    return client


def _close_with_row(t: kit.Row) -> None:
    """Closes the row's clients before its clean-up (the clean-up stops the agent the helpers talk to)."""
    original = t._clean

    def clean(keep: bool) -> None:
        for client in getattr(t, "mcp_clients", []):
            try:
                client.close()
            except Exception:  # noqa: BLE001 - a client that cannot close must not stop the clean-up
                pass
        original(keep)

    t._clean = clean


def request_code(result: Dict[str, Any]) -> str:
    """The request code of a `client_not_approved` answer ("" when the answer is not one)."""
    if not result.get("is_error"):
        return ""
    structured = result.get("structured") or {}
    text = " ".join(block.get("text", "") for block in result.get("content", []))
    blob = json.dumps(structured) + " " + text
    if "client_not_approved" not in blob and "hasn't approved" not in blob:
        return ""
    code = structured.get("request_code") if isinstance(structured, dict) else None
    if not code and isinstance(structured.get("error"), dict):
        code = structured["error"].get("request_code")
    if not code:
        found = NOT_APPROVED.search(text)
        code = found.group(1) if found else ""
    return code or ""
