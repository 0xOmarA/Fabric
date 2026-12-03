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
import signal
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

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
            "has_service": printed.returncode == 0 and f'"{service}"' in printed.stdout, "text": printed.stdout}


def other_client(t: kit.Row, name: str = "other-python") -> Path:
    """A copy of the venv's interpreter at a path of the row's folder: the same code at another path, which Fabric
    measures as another program. Its standard library and site-packages are the venv's, through PYTHONHOME and
    PYTHONPATH set by `connect`."""
    source = Path(os.path.realpath(VENV_PYTHON))
    target = t.folder / name / "bin" / source.name
    if not target.exists():
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
        # The interpreter loads @rpath/libpython from ../lib beside itself.
        library = target.parent.parent / "lib"
        library.mkdir(exist_ok=True)
        for dylib in (source.parent.parent / "lib").glob("libpython*.dylib"):
            shutil.copy2(dylib, library / dylib.name)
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

    def helpers(self) -> List[int]:
        """The pids of the row's `fabric-mcp` processes this client process started (its descendants running the
        copy's helper), from the kernel's process listing."""
        if self.process.poll() is not None:
            return []
        path = os.path.realpath(helper(self.t))
        return [p for p in kit.children_of([self.process.pid]) if kit.executable(p) == path]

    def close(self) -> None:
        """Ends the connection (the helper exits at its stdin's end and when its parent exits) and the client process,
        through the object held. A helper this client started that outlives both is stopped through the runner's one
        guarded signal call (`kit._send`), only when its executable is the row's own helper; this file never signals
        by itself."""
        started = self.helpers()
        self._close_client()
        path = os.path.realpath(helper(self.t))
        stray = [p for p in started if kit.running(p) and kit.executable(p) == path]
        for pid in stray:
            self.t.note(f"{self.label}: its helper pid {pid} outlived the client; stopped through the runner's guarded "
                        f"signal")
            kit._send(pid, signal.SIGTERM)
        deadline = time.monotonic() + kit.STOP_GRACE
        while time.monotonic() < deadline and any(kit.running(p) for p in stray):
            time.sleep(0.1)
        for pid in stray:
            if kit.running(pid) and kit.executable(pid) == path:
                kit._send(pid, signal.SIGKILL)

    def _close_client(self) -> None:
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




def agent_settled(t: kit.Row, app: kit.App, timeout: float = 90, strict: bool = True) -> str:
    """Waits until the app's agent registration has settled, as the app logs it from its pid ("agent registration:
    running" or "serving(...)"), and returns that state. A row that quits the app or replaces the job before then meets
    the registrar mid-verification, which loads the job again (a new agent process). The latest state decides: a
    registrar that gave up ("notRunning(noLiveAgent)") and later accepts the agent has settled. With `strict=False`, a
    latest state of notRunning also ends the wait once launchd runs an agent with the service (f1-f2.md 2, preview.md);
    with `strict=True` the wait goes on until `timeout` and then fails with every state logged and what the agents said."""
    agents: List[int] = []
    seen: List[str] = []

    def state() -> Optional[str]:
        pid = t.agent_pid()
        if pid and pid not in agents:
            agents.append(pid)
        entries = t.log('eventMessage BEGINSWITH "agent registration: "', since=t.wall_start)
        mine = [e["eventMessage"][len("agent registration: "):] for e in entries if e.get("processID") == app.pid]
        seen[:] = mine
        if not mine:
            return None
        latest = mine[-1].split("(")[0]
        if latest in ("running", "serving"):
            return mine[-1]
        if latest == "notRunning" and not strict:
            return mine[-1]
        return None

    try:
        settled = t.wait("the app's agent registration to settle (running or serving)", state, timeout, interval=2.0)
    except kit.Fail as failure:
        said = [f"{e.get('timestamp', '')[11:23]} {e.get('processID')} {e.get('category')}: {e['eventMessage'][:160]}"
                for e in t.log(f'subsystem == "{kit.SUBSYSTEM}"', since=t.wall_start) if e.get("processID") in agents]
        raise kit.Fail(f"{failure}; the app (pid {app.pid}) logged: {', '.join(seen) or 'no agent registration line'}; "
                       f"the agent processes launchd ran ({', '.join(map(str, agents)) or 'none seen'}) logged: "
                       + (" | ".join(said[-25:]) or "nothing")) from None
    gave_up = [s for s in seen if s.startswith("notRunning")]
    t.note(f"the app (pid {app.pid}) logged “agent registration: {settled}”"
           + (f" after {len(gave_up)} “notRunning” on the way ({', '.join(seen)})" if gave_up else ""))
    if settled.startswith("notRunning"):
        state_now = t.wait("launchd to run an agent with the .mcp service anyway",
                           lambda: (lambda s: s if s["has_service"] and s["pid"].isdigit() else None)(agent_service(t)), 60)
        t.note(f"FOR AWARENESS: the app's registration ended {settled}, yet launchd runs the agent pid "
               f"{state_now['pid']} with {state_now['service']}")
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


# MARK: Settings › Agents, through the window

LET_APPS = "Let apps on this Mac use Fabric"
SCOPES = ("Read Only", "Read and Send")
STATUS = {"Read Only": "Can read", "Read and Send": "Can read and send"}


def _clean(text: Any) -> str:
    """A label without the direction marks the app wraps names in (U+2068, U+2069)."""
    return str(text or "").replace("⁨", "").replace("⁩", "")


def _label(node: Dict[str, Any]) -> str:
    return _clean(node.get("description") or node.get("title") or "")


def _shown(node: Dict[str, Any]) -> str:
    """What an element shows, wherever Accessibility puts it: a static text (a SwiftUI `Text`) carries its words in its
    value, a button or a labelled element in its title or description."""
    return _clean(node.get("description") or node.get("title") or node.get("value") or "")


def open_agents(t: kit.Row, app: kit.App, timeout: float = 60) -> List[Dict[str, Any]]:
    """Fabric › Settings…, then Agents: the sidebar's cell whose name starts with "Agents" (it reads "Agents, 1 request
    waiting" while a request waits), found by its name and pressed, as row K6S proves each pane's cell presses, until
    the pane's "Let apps on this Mac use Fabric" shows. Returns the window's tree. Leaves Settings open."""
    name = kit.plist_value(t.bundle, "CFBundleName")
    tree = app.tree()
    if not any(_label(n) == LET_APPS for n in tree):
        app.menu(f"{name}/Settings…")
    pressed: List[str] = []

    def shown() -> Optional[List[Dict[str, Any]]]:
        tree = app.tree()
        if any(_label(n) == LET_APPS for n in tree):
            return tree
        lists = [n["path"] + "/" for n in tree if n["role"] == "AXList" and kit.named(n, "Settings sections")]
        cell = next((n for n in tree if n["role"] in ("AXCell", "AXButton") and any(n["path"].startswith(p) for p in lists)
                     and (kit.name_of(n) == "Agents" or kit.name_of(n).startswith("Agents, "))), None)
        if cell is not None and (not pressed or len(pressed) % 5 == 0):
            app.ax("press", f"path={cell['path']};role={cell['role']}", check=False)
        if cell is not None:
            pressed.append(cell["path"])
        return None

    tree = t.wait("Settings › Agents (“Let apps on this Mac use Fabric”)", shown, timeout, interval=1.0)
    if pressed:
        t.note("Settings › Agents reached by pressing its sidebar cell, found by its name")
    return tree


ASK_CARD = "Waiting for your approval"


def answer_ask(t: kit.Row, app: kit.App, allow: bool = True, timeout: float = 60) -> str:
    """Answers the oldest ask in Settings › Agents' ask card (“Waiting for your approval”, AA 4.7) with Allow or Don't
    Allow, pressed through Accessibility as the person would, and returns the ask's sentence as the card showed it. The
    card's title and sentence are static texts, read from their values as VoiceOver reads them. The card shows only while
    a program waits for an answer, so a missing card fails the row, naming what the pane showed instead."""
    open_agents(t, app)
    wanted = "Allow" if allow else "Don't Allow"

    def card() -> Optional[Tuple[str, Dict[str, Any]]]:
        tree = app.tree()
        heading = next((i for i, n in enumerate(tree) if _shown(n) == ASK_CARD), None)
        if heading is None:
            return None
        after = tree[heading + 1:]
        button = next((n for n in after if n["role"] == "AXButton" and _shown(n) == wanted), None)
        sentence = next((_shown(n) for n in after if _shown(n).endswith(" for you.") or " wants to " in _shown(n)), "")
        return (sentence, button) if button else None

    try:
        sentence, button = t.wait("the ask card in Settings › Agents", card, timeout, interval=1.0)
    except kit.Fail as failure:
        shown = [text for text in (_shown(n) for n in app.tree()) if text]
        raise kit.Fail(f"{failure}; the window shows: {' | '.join(shown[:80])}") from None
    app.press(f"path={button['path']}")
    t.note(f"Settings › Agents' ask card showed “{sentence}”; pressed {wanted}")
    return sentence


def app_rows(app: kit.App) -> List[Dict[str, Any]]:
    """The Apps card's rows: buttons labelled "<name>, <status>" with the statuses Settings › Agents shows."""
    statuses = ("Waiting for you", "Can read", "Can read and send", "Not allowed", "Approval damaged", "No access",
                "Can't check now", "Damaged request")
    return [n for n in app.tree() if n["role"] == "AXButton" and any(_label(n).endswith(", " + s) for s in statuses)]


def _review_sheet(tree: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """Finds the review controls while Preferences remains attached to the main window."""
    paths = sorted((n["path"] for n in tree if n["role"] == "AXSheet"), key=len, reverse=True)
    for path in paths:
        inside = [n for n in tree if n["path"].startswith(path + "/")]
        if any(n["role"] == "AXButton" and _label(n) == "Allow" for n in inside):
            return {"path": path, "nodes": inside,
                    "texts": [_clean(n.get("value") or n.get("title") or n.get("description")) for n in inside
                              if n["role"] == "AXStaticText" and (n.get("value") or n.get("title") or n.get("description"))]}
    return None


def _sheet(app: kit.App) -> Optional[Dict[str, Any]]:
    return _review_sheet(app.tree())


def _in_sheet(sheet: Dict[str, Any], role: str, label: str) -> Optional[Dict[str, Any]]:
    return next((n for n in sheet["nodes"] if n["role"] == role and _label(n) == label), None)


def _in_app_popup(app: kit.App, shows: str, inside_sheet: bool) -> str:
    """The in-app backend's query for the pop-up that shows `shows` (in the sheet, or in the pane outside any sheet):
    its path in the in-app tree, whose paths differ from the outside driver's."""
    import backends
    tree = app.walk(80, backend=backends.IN_APP)
    sheet = _review_sheet(tree)
    pops = [n for n in tree if n["role"] == "AXPopUpButton"]
    for node in pops:
        in_sheet = sheet is not None and node["path"].startswith(sheet["path"] + "/")
        if in_sheet == inside_sheet and (_clean(node.get("value")) == shows or _clean(node.get("title")) == shows):
            return f"path={node['path']}"
    near = [n for n in tree if any(w in json.dumps({k: n.get(k) for k in ("title", "description", "value")})
                                   for w in (shows, "Access"))]
    raise kit.Fail(f"the in-app tree ({len(tree)} nodes) shows no pop-up showing “{shows}”; nodes naming it or "
                   f"Access: " + "; ".join(f"{n['path']} {n['role']} title={_clean(n.get('title'))!r} "
                                         f"description={_clean(n.get('description'))!r} value={_clean(n.get('value'))!r} "
                                         f"actions={n.get('actions')}" for n in near[:12])
                   + "; its windows: " + "; ".join(f"{n['path']} {n['role']} {_clean(n.get('title'))!r} children={n.get('children')}"
                                                  for n in tree if "/" not in n["path"])
                   + "; outside windows: " + "; ".join(f"{n['path']} {n['role']} {_clean(n.get('title'))!r}"
                                                      for n in app.walk(1, backend=backends.OUTSIDE) if "/" not in n["path"])
                   + "; its pop-ups: "
                   + "; ".join(f"{n['path']} title={_clean(n.get('title'))!r} description={_clean(n.get('description'))!r} "
                               f"value={_clean(n.get('value'))!r}" for n in pops))


def pick_scope(t: kit.Row, app: kit.App, access: Dict[str, Any], scope: str, inside_sheet: bool) -> None:
    """Picks `scope` in the Access pop-up `access` (an outside tree node) through the in-app menu step ("Access
    menu"), the one in-app step a recorded run allows: a test copy is never frontmost, so the outside driver is shown no
    pop-up menu. The in-app walk enters Settings' SwiftUI content since develop aef8a7ebe and gives the same paths as the
    outside tree, so the pop-up is addressed by its outside path; when that path finds nothing in-app, the pop-up is
    looked up in the in-app tree by the scope it shows, and failing that the evidence names what each tree holds."""
    try:
        app.in_app_menu(f"path={access['path']}", scope, "Access menu")
        return
    except kit.Fail as failure:
        first = str(failure)
    try:
        query = _in_app_popup(app, _clean(access.get("value")), inside_sheet=inside_sheet)
    except kit.Fail as failure:
        raise kit.Fail(f"cannot pick “{scope}” in the Access pop-up: by its outside path: {first}; by its value in the "
                       f"in-app tree: {failure}") from None
    t.note(f"the Access pop-up's outside path {access['path']} found nothing in-app ({first[:120]}); picked it by {query}")
    app.in_app_menu(query, scope, "Access menu")

def review(t: kit.Row, app: kit.App, code: str, timeout: float = 60) -> Dict[str, Any]:
    """Settings › Agents: chooses the app row waiting for you, presses Review…, and waits for the approval sheet that
    names request `code`. Returns the sheet (its nodes and the texts it shows)."""
    open_agents(t, app)
    waiting = t.wait("an app row “…, Waiting for you” in Settings › Agents",
                     lambda: [n for n in app_rows(app) if _label(n).endswith(", Waiting for you")], timeout, interval=1.0)
    if len(waiting) > 1:
        t.note(f"{len(waiting)} rows wait: {', '.join(_label(n) for n in waiting)}; choosing the last")
    row_node = waiting[-1]
    app.press(f"path={row_node['path']}")
    button = t.wait("the Review… button under the chosen row",
                    lambda: next((n for n in app.tree() if n["role"] == "AXButton" and _label(n) == "Review…"), None),
                    30, interval=0.5)
    from rows_polish_preferences import capture, visible_control
    visible_control(t, app, "AXButton", _label(row_node))
    capture(app, "applications-selected-request")
    button = visible_control(t, app, "AXButton", "Review…")
    app.press(f"path={button['path']}")

    def opened() -> Optional[Dict[str, Any]]:
        sheet = _sheet(app)
        return sheet if sheet and any(text == f"Request {code}" for text in sheet["texts"]) else None

    try:
        sheet = t.wait(f"the approval sheet naming “Request {code}”", opened, 30, interval=0.5)
    except kit.Fail:
        found = _sheet(app)
        raise kit.Fail(f"pressed Review… on “{_label(row_node)}”; no sheet names Request {code} (sheet shows: "
                       f"{' | '.join(found['texts']) if found else 'no sheet'}; window: "
                       f"{' | '.join(_clean(x) for x in app.texts()[:40])})") from None
    t.note(f"Settings › Agents row “{_label(row_node)}” › Review… opened the sheet: “{' | '.join(sheet['texts'])}”")
    return sheet


def _found(value: Any, key: str) -> Any:
    """The first value of `key` anywhere in a decoded JSON answer (its structured content, meta or error object)."""
    if isinstance(value, dict):
        if key in value:
            return value[key]
        value = list(value.values())
    if isinstance(value, list):
        for item in value:
            found = _found(item, key)
            if found is not None:
                return found
    return None


def retry_after(result: Dict[str, Any]) -> float:
    """The seconds an answer asks the client to wait before it calls again (`retry_after_seconds` of a rate_limited or
    busy answer), 0 when it asks for none."""
    value = _found(result, "retry_after_seconds")
    return float(value) if isinstance(value, (int, float)) else 0.0


def listed_accounts(result: Dict[str, Any], user_id: Optional[str] = None) -> Optional[List[Dict[str, Any]]]:
    """The accounts of a `list_accounts` answer that SUCCEEDED, which is what an approved client gets: not an error, and
    its structured content lists accounts (holding `user_id` when given). None for anything else: a refusal with or
    without a request code, a rate_limited or busy answer, any other error, or a success that lists nothing. Never read
    "an answer came" as "the client was approved" (row K11, 2026-11-17: a rate_limited answer passed for an approval)."""
    if result.get("is_error"):
        return None
    structured = result.get("structured") or {}
    accounts = structured.get("accounts") if isinstance(structured, dict) else None
    if not isinstance(accounts, list) or not accounts:
        return None
    if user_id is not None and not any(isinstance(a, dict) and a.get("id") == user_id for a in accounts):
        return None
    return accounts


def error_code(result: Dict[str, Any]) -> str:
    """The error code of an error answer (`app.fabric/error`'s `code`, else the "code: sentence" its text starts with),
    or '' for a success."""
    if not result.get("is_error"):
        return ""
    code = _found(result, "code")
    if isinstance(code, str) and code:
        return code
    text = " ".join(block.get("text", "") for block in result.get("content", []) if isinstance(block, dict)).strip()
    head = text.split(":", 1)[0]
    return head if head and " " not in head else ""


def answer_words(result: Dict[str, Any]) -> str:
    """One line of what an answer said, for the evidence: its error code or text, or the accounts it listed."""
    if listed_accounts(result):
        return f"listed {[a.get('id') for a in listed_accounts(result) or []]}"
    text = " ".join(block.get("text", "") for block in result.get("content", []) if isinstance(block, dict))
    return f"is_error={result.get('is_error')} code={error_code(result) or '-'} {text[:120]}".strip()


class ApprovalProbe:
    """Asks `list_accounts` at most every `pace` seconds, and never sooner than the last answer's retry_after_seconds,
    so the probing is never limited itself; `approved()` is the accounts of the last answer when it succeeded (see
    `listed_accounts`), else None. `answers` keeps every answer's words, for the evidence."""

    def __init__(self, client: Client, user_id: Optional[str] = None, pace: float = 1.5):
        self.client, self.user_id, self.pace = client, user_id, pace
        self.next_call = 0.0
        self.last: Optional[List[Dict[str, Any]]] = None
        self.result: Dict[str, Any] = {}
        self.answers: List[str] = []

    def approved(self) -> Optional[List[Dict[str, Any]]]:
        now = time.monotonic()
        if now < self.next_call:
            return self.last
        result = self.client.call("list_accounts", {})
        self.result = result
        self.last = listed_accounts(result, self.user_id)
        self.answers.append(answer_words(result))
        self.next_call = time.monotonic() + max(self.pace, retry_after(result))
        return self.last


def first_refusal(t: kit.Row, client: Client) -> str:
    """The client's first call (list_accounts), which an unapproved client is refused with its request code."""
    answer = client.call("list_accounts", {})
    code = request_code(answer)
    if not code:
        raise kit.Fail(f"list_accounts of an unapproved client did not answer client_not_approved with a request code: "
                       f"{json.dumps(answer)[:400]}")
    t.note(f"{client.label}: list_accounts answered not approved, request {code}")
    return code


def approve(t: kit.Row, app: kit.App, client: Client, scope: str = "Read Only", code: Optional[str] = None,
            timeout: float = 60, include_encrypted: bool = True) -> Dict[str, Any]:
    """Approves `client` in Settings › Agents as a person does: makes the first call that creates the request (unless
    `code` is given), chooses its row, Review…, ticks "I understand" when the sheet asks for it, picks `scope` in the
    Access pop-up (the in-app menu step, "Access menu"), presses Allow, and returns once the client's next call is
    answered. Leaves "Include encrypted conversations" as the sheet starts (on), or with `include_encrypted` False
    unticks it (the grant then hides every encrypted conversation, agent access 4.10), and every account ticked. Returns
    {"code", "texts" (what the sheet showed), "acknowledged", "answer" (the next list_accounts)}."""
    if scope not in SCOPES:
        raise kit.SetupError(f"scope must be one of {SCOPES}")
    code = code or first_refusal(t, client)
    sheet = review(t, app, code)
    acknowledged = False
    understand = _in_sheet(sheet, "AXCheckBox", "I understand")
    allow = _in_sheet(sheet, "AXButton", "Allow")
    if allow is None:
        raise kit.Fail(f"the approval sheet has no Allow button: {' | '.join(sheet['texts'])}")
    if understand is not None:
        t.note(f"before “I understand”: Allow enabled = {allow.get('enabled')}")
        if str(understand.get("value")) != "1":
            app.press(f"path={understand['path']}")
            acknowledged = True
    if not include_encrypted:
        encrypted = _in_sheet(sheet, "AXCheckBox", "Include encrypted conversations")
        if encrypted is None:
            raise kit.Fail(f"the approval sheet has no “Include encrypted conversations”: {' | '.join(sheet['texts'])}")
        if str(encrypted.get("value")) == "1":
            app.press(f"path={encrypted['path']}")
        t.wait("“Include encrypted conversations” to be unticked", lambda: (lambda s: next(
            (n for n in s["nodes"] if n["role"] == "AXCheckBox" and _label(n) == "Include encrypted conversations"
             and str(n.get("value")) != "1"), None) if s else None)(_sheet(app)), 15, interval=0.5)
        sheet = _sheet(app) or sheet
    access = next((n for n in sheet["nodes"] if n["role"] == "AXPopUpButton" and _label(n) == "Access"), None)
    if access is None:
        raise kit.Fail(f"the approval sheet has no Access pop-up: {' | '.join(sheet['texts'])}")
    if _clean(access.get("value")) != scope:
        pick_scope(t, app, access, scope, inside_sheet=True)
    chosen = t.wait(f"the Access pop-up to show {scope}",
                    lambda: (lambda s: next((n for n in s["nodes"] if n["role"] == "AXPopUpButton" and _label(n) == "Access"
                                             and _clean(n.get("value")) == scope), None) if s else None)(_sheet(app)),
                    15, interval=0.5)
    sheet = _sheet(app) or sheet
    allow = t.wait("Allow to be enabled", lambda: (lambda s: next((n for n in s["nodes"] if n["role"] == "AXButton"
                                                                    and _label(n) == "Allow" and n.get("enabled")), None)
                                                   if s else None)(_sheet(app)), 15, interval=0.5)
    boxes = [f"{_label(n)}={'on' if str(n.get('value')) == '1' else 'off'}" for n in sheet["nodes"] if n["role"] == "AXCheckBox"]
    t.note(f"sheet before Allow: Access {_clean(chosen.get('value'))}; {', '.join(boxes)}")
    app.press(f"path={allow['path']}")
    t.wait("the approval sheet to close", lambda: _sheet(app) is None, 20, interval=0.5)

    # Approved means the next list_accounts SUCCEEDS and lists accounts, never merely "an answer without a request
    # code" (a rate_limited answer has none); asked at the pace the answers allow.
    probe = ApprovalProbe(client)
    try:
        t.wait(f"{client.label}'s next list_accounts to succeed after Allow", probe.approved, timeout, interval=0.5)
    except kit.Fail as failure:
        raise kit.Fail(f"{failure}; its answers: {probe.answers[-4:]}") from None
    answer = probe.result
    t.note(f"after Allow ({scope}) {client.label}'s list_accounts succeeded: {probe.answers[-1]}")
    return {"code": code, "texts": sheet["texts"], "acknowledged": acknowledged, "answer": answer}


def deny(t: kit.Row, app: kit.App, client: Client, code: Optional[str] = None) -> Dict[str, Any]:
    """Refuses `client` as a person does: its first call creates the request (unless `code` is given), then its row,
    Review…, Don't Allow. Returns once the row shows "Not allowed": {"code", "texts", "row"}."""
    code = code or first_refusal(t, client)
    sheet = review(t, app, code)
    button = _in_sheet(sheet, "AXButton", "Don't Allow")
    if button is None:
        raise kit.Fail(f"the approval sheet has no Don't Allow button: {' | '.join(sheet['texts'])}")
    app.press(f"path={button['path']}")
    t.wait("the approval sheet to close", lambda: _sheet(app) is None, 20, interval=0.5)
    row_node = t.wait("a row “…, Not allowed”", lambda: next((n for n in app_rows(app) if _label(n).endswith(", Not allowed")),
                                                            None), 30, interval=1.0)
    t.note(f"Don't Allow: the card shows “{_label(row_node)}”")
    return {"code": code, "texts": sheet["texts"], "row": _label(row_node)}


def remove(t: kit.Row, app: kit.App, status: str = "Can read") -> str:
    """Removes the approved app whose row shows `status` ("Can read" or "Can read and send"): its row, Remove…, then
    the alert's Remove. Returns the row's label."""
    open_agents(t, app)
    row_node = t.wait(f"a row “…, {status}”", lambda: next((n for n in app_rows(app) if _label(n).endswith(", " + status)),
                                                           None), 30, interval=1.0)
    app.press(f"path={row_node['path']}")
    button = t.wait("Remove… in the app's section", lambda: next((n for n in app.tree() if n["role"] == "AXButton"
                                                                    and _label(n) == "Remove…"), None), 20, interval=0.5)
    app.press(f"path={button['path']}")
    confirm = t.wait("the removal alert's Remove", lambda: next((n for n in app.tree() if n["role"] == "AXButton"
                                                                   and _label(n) == "Remove"), None), 20, interval=0.5)
    pressed = app.ax("press", f"path={confirm['path']}", check=False)
    tree = app.tree()
    alert = [n for n in tree if n["path"].startswith(confirm["path"].rsplit("/", 1)[0] + "/")]
    if pressed.returncode != 0:
        t.note(f"pressing the alert's Remove ({confirm['path']}, {confirm['role']}, actions {confirm.get('actions')}) "
               f"answered {pressed.stderr.strip()[:120]}; the alert holds: "
               + " | ".join(f"{n['role']} {_label(n) or _clean(n.get('value'))}" for n in alert[:10]))
    try:
        t.wait(f"the row “{_label(row_node)}” to leave the card",
               lambda: not any(_label(n) == _label(row_node) for n in app_rows(app)), 30, interval=1.0)
    except kit.Fail:
        if pressed.returncode != 0:
            raise kit.Fail(f"the removal alert's Remove cannot be pressed through Accessibility: "
                           f"{pressed.stderr.strip()[:160]}; the row “{_label(row_node)}” stays") from None
        raise
    t.note(f"Settings › Agents: “{_label(row_node)}” › Remove… › Remove; the row left the card")
    return _label(row_node)


def set_scope(t: kit.Row, app: kit.App, scope: str, status: str = "Can read") -> str:
    """Changes an approved app's scope as a person does: its row (showing `status`) in Settings › Agents, then the
    Access pop-up of its own section (the in-app menu step, "Access menu"); returns once the row shows the new status."""
    if scope not in SCOPES:
        raise kit.SetupError(f"scope must be one of {SCOPES}")
    open_agents(t, app)
    row_node = t.wait(f"a row “…, {status}”", lambda: next((n for n in app_rows(app) if _label(n).endswith(", " + status)),
                                                           None), 30, interval=1.0)
    app.press(f"path={row_node['path']}")
    access = t.wait("the Access pop-up of the app's section",
                    lambda: next((n for n in app.tree() if n["role"] == "AXPopUpButton" and _label(n) == "Access"), None),
                    20, interval=0.5)
    if _clean(access.get("value")) != scope:
        pick_scope(t, app, access, scope, inside_sheet=False)
    name = _label(row_node).rsplit(", ", 1)[0]
    changed = t.wait(f"the row to show “{name}, {STATUS[scope]}”",
                     lambda: next((n for n in app_rows(app) if _label(n) == f"{name}, {STATUS[scope]}"), None), 30,
                     interval=1.0)
    t.note(f"Settings › Agents: “{_label(row_node)}” › Access › {scope}; the row now reads “{_label(changed)}”")
    return _label(changed)
