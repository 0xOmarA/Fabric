"""F5. Every action is in the activity log; no message text in logs.

The independent side is the MCP Python SDK client the row starts (`mcp_client`): every call it makes goes into a
journal with the time, the tool, the conversation and the answer it got. From that journal the row builds the log a
person should see, by the design's rules (docs/architecture/50-agent-access.md 11): a call that changed or tried to
change something, a refusal and a failure each get an entry of their own; successful reads are counted, one entry per
tool, account, conversation and hour; the refusals of a client with no grant are counted in memory and written at the
client's first one (so their count may be short); an approval or scope change the person makes is an entry "By you".
Then it reads Settings > Agents > Show Activity… through Accessibility, the way VoiceOver reads it (each row is one
element labelled "Time: …, App: …, Action: …, Account: …, Conversation: …, Result: …"), and compares the two entry by
entry, in order.

The calls: one refused because the client is not approved, then (approved Read Only) reads that succeed, a resource
read, a send refused for scope, a read that fails, a read of a resource that does not exist; then (Read and Send) sends
into a plain and an encrypted room, a send queued while the homeserver is down and its later result; then, with the
app quit, reads and a send served by the agent alone; then a restart of the agent and a read after it. The log is read
before the app quits and again after the agent's restart and the app's relaunch.

Second half: the unified log entries of every process of the row's bundle (the app's launches, the agents, the helpers,
anything else whose executable lies in the row's folder, sampled every two seconds), read by process id and searched
here, must hold none of the message texts the client sent or read, the passwords and tokens of the test, or the
operation handle; and the activity sheet must show no message text.

`F5_PROBE` shows the row failing: `missing` adds a call to the journal that the client never made (the log cannot hold
it); `plant` writes a sent message's text into the unified log through /usr/bin/logger and counts that process as one of
the bundle's (the scan must find it).
"""

from __future__ import annotations

import json
import os
import re
import secrets
import subprocess
import threading
import time
from datetime import datetime, timedelta
from typing import Any, Dict, List, Optional, Set, Tuple

import backends
import kit
import matrix
import steps

try:  # written by the helper on F1 and F2 (branch rows-f1-f2); until it is on develop the row fails at its start
    import mcp_client
except ImportError:  # pragma: no cover - only while rows-f1-f2 is not merged
    mcp_client = None  # type: ignore[assignment]
from kit import Fail, Row, row

STRINGS = kit.REPO / "Localization" / "en.strings"
DUMPS = kit.WORK / "f5"
PROBE = os.environ.get("F5_PROBE", "")
LABEL = re.compile(r"^Time: (?P<time>.*), App: (?P<app>.*), Action: (?P<action>.*), Account: (?P<account>.*), "
                   r"Conversation: (?P<conversation>.*), Result: (?P<result>.*)$", re.S)
# What the resources the row reads mirror (Sources/FabricAgentAccess/Resources/Production).
RESOURCE_TOOLS = {"profile": "get_my_profile", "conversations": "list_conversations", "conversation": "get_conversation",
                  "accounts": "list_accounts"}
# The tools whose calls the activity log counts by the hour rather than listing one by one: those whose declared effect
# is not a command (AccessServer, step 16), read from each tool's own file, so a new tool needs no edit here.
READ_TOOLS = {re.search(r'static let name: ToolName = "([^"]+)"', text).group(1)
              for text in (p.read_text() for p in (kit.REPO / "Sources" / "FabricAgentAccess" / "Tools").glob("*.swift"))
              if not re.search(r"static let effect\s*(?::[^=]*)?=\s*(?:ToolEffect)?\.command\b", text)}


# MARK: Words


def strings() -> Dict[str, str]:
    found = {}
    for line in STRINGS.read_text().splitlines():
        match = re.match(r'^"(\w+)" = "(.*)";$', line)
        if match:
            found[match.group(1)] = match.group(2)
    return found


WORDS = strings()


def tool_titles() -> Dict[str, str]:
    """Each tool's title by its wire name, from its own definition: the activity log shows it, read from the catalog
    summary the agent publishes."""
    found = {}
    for path in sorted((kit.REPO / "Sources" / "FabricAgentAccess" / "Tools").glob("*.swift")):
        text = path.read_text()
        name = re.search(r'static let name: ToolName = "([^"]+)"', text)
        title = re.search(r'static let title: StaticString = "([^"]+)"', text)
        if name and title:
            found[name.group(1)] = title.group(1)
    return found


TITLES = tool_titles()


def tool_words(tool: str) -> str:
    if tool == "push":
        return WORDS["agentsToolPush"]
    return TITLES.get(tool, f"Use {tool}")


def plain(text: str) -> str:
    """`text` without the direction marks the app wraps names in, with ordinary spaces."""
    return re.sub("[⁨⁩‎‏]", "", text).replace(" ", " ").replace(" ", " ").strip()


# MARK: The journal of what the client did


class Journal:
    """Every call the row's SDK client made, in order, with its answer; and what the person did in Settings."""

    def __init__(self, t: Row, account: str):
        self.t = t
        self.account = account
        self.calls: List[Dict[str, Any]] = []

    def add(self, **entry: Any) -> Dict[str, Any]:
        entry.setdefault("at", datetime.now())
        self.calls.append(entry)
        return entry

    def person(self, action: str) -> None:
        self.add(kind="person", action=action)


class Recorded:
    """An `mcp_client.Client` whose every `call` and `read_resource` goes into the journal (so the calls `approve` makes
    are in it too)."""

    def __init__(self, client: mcp_client.Client, journal: Journal):
        self.client = client
        self.journal = journal

    def __getattr__(self, name: str) -> Any:
        return getattr(self.client, name)

    def call(self, name: str, arguments: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        arguments = arguments or {}
        started = datetime.now()
        result = self.client.call(name, arguments)
        error = (result.get("meta") or {}).get("app.fabric/error") or {}
        code = error.get("code", "unknown") if result.get("is_error") else ""
        self.journal.add(kind="call", tool=name, conversation=arguments.get("conversation"), at=started,
                         outcome=("refused:" if code in REFUSALS else "failed:") + code if code else "succeeded",
                         result=result)
        return result

    def read_resource(self, uri: str) -> Dict[str, Any]:
        started = datetime.now()
        kind = uri.split("/")[-1].split("?")[0] if uri.startswith("fabric://") else ""
        conversation = uri.split("/conversation/")[1] if "/conversation/" in uri else None
        try:
            answer = self.client.read_resource(uri)
            self.journal.add(kind="call", tool=RESOURCE_TOOLS.get(kind, f"resource {uri}"), conversation=conversation,
                             at=started, outcome="succeeded", result=answer, resource=uri)
            return answer
        except mcp_client.ClientError as error:
            self.journal.add(kind="call", tool=RESOURCE_TOOLS.get(kind, f"resource {uri}"), conversation=conversation,
                             at=started, outcome=f"failed:{error.message[:80]}", result={}, resource=uri)
            raise


# The refusal codes of Sources/FabricAgentAccess/Activity/ActivityRecorder.swift (`ActivityOutcomes.refusalCodes`).
REFUSALS = {"client_not_approved", "client_denied", "client_unidentifiable", "scope_insufficient", "rate_limited",
            "busy", "too_many_waits", "not_supported", "needs_full_account", "facts_unknown",
            "not_permitted_in_conversation", "file_not_allowed", "encrypted_conversations_excluded"}


# MARK: The log a person should see


def expected(journal: Journal, rooms: Dict[str, str]) -> List[Dict[str, Any]]:
    """The entries the design says the journal leaves, oldest first: each with action, account, conversation, the
    result's words (or `counted` with the number of calls), and the times of the first and last call it covers."""
    entries: List[Dict[str, Any]] = []
    counted: Dict[Tuple, Dict[str, Any]] = {}
    approved = False
    for call in journal.calls:
        at = call["at"]
        if call["kind"] == "person":
            approved = True
            entries.append({"action": call["action"], "account": journal.account, "conversation": "None", "result": "By you",
                            "first": at, "last": at, "calls": [call]})
            continue
        tool, outcome = call["tool"], call["outcome"]
        conversation = rooms.get(call.get("conversation") or "", "None")
        resource = call.get("resource")
        if outcome == "refused:client_not_approved" and not approved:
            key = ("unapproved", tool)
            if key in counted:
                counted[key]["most"] += 1
                counted[key]["calls"].append(call)
                continue
            entry = {"action": tool_words(tool), "account": "No account", "conversation": "None",
                     "result": WORDS["agentsResultNotApproved"], "least": 1, "most": 1, "first": at, "last": at,
                     "calls": [call], "unapproved": True}
            counted[key] = entry
            entries.append(entry)
            continue
        action = tool_words(tool) if not tool.startswith("resource ") else None
        if outcome == "succeeded" and tool in READ_TOOLS:
            key = (tool, conversation, at.strftime("%Y-%m-%d %H"))
            if key in counted:
                counted[key]["count"] += 1
                counted[key]["last"] = at
                counted[key]["calls"].append(call)
                continue
            entry = {"action": action, "account": journal.account, "conversation": conversation, "count": 1,
                     "first": at, "last": at, "calls": [call]}
            counted[key] = entry
            entries.append(entry)
            continue
        if outcome == "succeeded":
            result = WORDS["agentsResultDone"]
        elif outcome == "refused:scope_insufficient":
            result = WORDS["agentsResultReadOnly"]
        elif outcome.startswith("refused:"):
            result = "Refused"
        else:
            result = "Failed"
        entries.append({"action": action, "account": journal.account, "conversation": conversation, "result": result,
                        "first": at, "last": at, "calls": [call], "resource": resource})
    for entry in entries:
        if "count" in entry:
            n = entry["count"]
            entry["result"] = WORDS["agentsResultDone"] if n == 1 else WORDS["agentsResultTimes"].replace("%1$d", str(n))
    return entries


def describe(entry: Dict[str, Any]) -> str:
    calls = entry["calls"]
    what = ", ".join(f"{c.get('tool', c.get('action'))}@{c['at'].strftime('%H:%M:%S')}" for c in calls[:4])
    more = f" (+{len(calls) - 4})" if len(calls) > 4 else ""
    return (f"{entry.get('action') or '(a failed read of ' + str(entry.get('resource')) + ')'} | {entry['account']} | "
            f"{entry['conversation']} | {entry['result']}{' (' + str(entry['least']) + '..' + str(entry['most']) + ' calls)' if entry.get('unapproved') else ''}"
            f" from {what}{more}")


def window_time(text: str) -> Optional[datetime]:
    for form in ("%b %d, %Y at %I:%M %p", "%b %d, %Y, %I:%M %p"):
        try:
            return datetime.strptime(plain(text), form)
        except ValueError:
            continue
    return None


def compare(t: Row, shown: List[Dict[str, str]], wanted: List[Dict[str, Any]], app_name: str,
            account_ok: Dict[str, Set[str]]) -> List[str]:
    """Every difference between the window's entries (oldest first) and the expected ones."""
    problems = []
    for index in range(max(len(shown), len(wanted))):
        have = shown[index] if index < len(shown) else None
        want = wanted[index] if index < len(wanted) else None
        if want is None:
            problems.append(f"entry {index + 1} is listed but no call of the client made it: {have['label']}")
            continue
        if have is None:
            problems.append(f"entry {index + 1} is missing: the client made {describe(want)}")
            continue
        wrong = []
        if want.get("action") and have["action"] != want["action"]:
            wrong.append(f"action “{have['action']}”, expected “{want['action']}”")
        accounts = account_ok.get(have["action"], set()) | ({want["account"]} if want["account"] else set())
        if want["account"] is not None and have["account"] not in accounts:
            wrong.append(f"account “{have['account']}”, expected “{want['account']}”")
        if have["conversation"] != want["conversation"]:
            wrong.append(f"conversation “{have['conversation']}”, expected “{want['conversation']}”")
        result = have["result"]
        if want.get("unapproved"):
            counts = re.findall(r"(\d+) times", result)
            n = int(counts[0]) if counts else 1
            if not result.startswith(want["result"]) or not want["least"] <= n <= want["most"]:
                wrong.append(f"result “{result}”, expected “{want['result']}” for {want['least']} to {want['most']} calls")
        elif want["result"] in ("Failed", "Refused"):
            if not result.startswith(want["result"]):
                wrong.append(f"result “{result}”, expected a {want['result'].lower()} call")
        elif result != want["result"]:
            wrong.append(f"result “{result}”, expected “{want['result']}”")
        if have["app"] != app_name:
            wrong.append(f"app “{have['app']}”, expected “{app_name}”")
        when = window_time(have["time"])
        first = want["first"].replace(second=0, microsecond=0) - timedelta(minutes=1)
        last = want["last"].replace(second=0, microsecond=0) + timedelta(minutes=1)
        if when is None or not first <= when <= last:
            wrong.append(f"time “{have['time']}”, expected between {first:%H:%M} and {last:%H:%M}")
        if wrong:
            problems.append(f"entry {index + 1} ({describe(want)}) shows " + "; ".join(wrong))
    return problems


def unreadable_words(shown: List[Dict[str, str]]) -> List[str]:
    """Results or actions that show a program's code (snake_case) instead of words."""
    return [f"“{e['action']}: {e['result']}”" for e in shown if re.search(r"\b[a-z]+_[a-z_]+\b", e["result"] + " " + e["action"])]


# MARK: Settings > Agents through the window


def open_agents(t: Row, app: kit.App) -> None:
    """Fabric > Settings…, then the sidebar's last row (Agents) until the pane's first checkbox shows. The sidebar's rows
    have no names (accounts-rooms.md), so it is chosen by position, the last row first."""
    app.menu(f"{kit.plist_value(t.bundle, 'CFBundleName')}/Settings…")
    tried: List[str] = []

    def ready() -> bool:
        tree = app.tree()
        if any(n["role"] == "AXCheckBox" and "Let apps on this Mac use Fabric" in n.get("description", "") for n in tree):
            return True
        lists = {n["path"] for n in tree if n.get("description") == "Settings sections"}
        rows = [n["path"] for n in tree if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] in lists]
        untried = [p for p in reversed(rows) if p not in tried]
        if untried:
            tried.append(untried[0])
            app.ax("select", f"path={untried[0]}", check=False)
        return False

    t.wait("Settings to show Agents", ready, 60, interval=1.0)


def app_row(app: kit.App, status: Optional[str] = None) -> Optional[Dict[str, Any]]:
    """The Apps card's row button ("<name>, <status>")."""
    statuses = [status] if status else ["Waiting for you", "Can read and send", "Can read", "Not allowed"]
    for node in app.tree():
        label = plain(node.get("description", ""))
        if node["role"] == "AXButton" and any(label.endswith(", " + s) for s in statuses):
            return node
    return None


def press(app: kit.App, path: str, patience: float = 30) -> None:
    """Presses the element at `path`, asked again while the driver answers "no windows" (exit 2): a busy app on a
    loaded Mac does not answer Accessibility within the driver's 5 s, which says nothing about its windows."""
    deadline = time.monotonic() + patience
    while True:
        result = app.ax("press", f"path={path}", check=False)
        if result.returncode == 0:
            return
        if result.returncode != 2 or time.monotonic() > deadline:
            raise Fail(f"axdrive press path={path}: {result.stderr.strip()} (pid {app.pid} "
                       f"{'still running' if app.alive() else 'no longer running'})")
        time.sleep(1)


def press_text(t: Row, app: kit.App, label: str, timeout: float = 30) -> None:
    node = t.wait(f"the button “{label}”", lambda: next(
        (n for n in app.tree() if n["role"] == "AXButton" and plain(n.get("description", "") or n.get("title", "")) == label
         and n.get("enabled", True) is not False), None), timeout)
    press(app, node['path'])


def interim_approve(t: Row, app: kit.App, client: Recorded, scope: str) -> None:
    """Until mcp_client.approve is published: the client's first call makes the request, Settings > Agents shows it,
    Review… opens the sheet, “I understand” is ticked, the scope picked, Allow pressed; returns when a call is answered."""
    answer = client.call("list_accounts")
    code = mcp_client.request_code(answer)
    t.check(bool(code), f"the client's first call was refused as not approved with request {code}")
    open_agents(t, app)
    row_node = t.wait("the request in the Apps card", lambda: app_row(app, "Waiting for you"), 60)
    press(app, row_node['path'])
    press_text(t, app, "Review…")
    t.wait("the approval sheet's Allow", lambda: any(plain(n.get("description", "")) == "Allow" for n in app.tree()), 30)
    understand = next((n for n in app.tree() if n["role"] == "AXCheckBox" and "I understand" in n.get("description", "")), None)
    if understand and str(understand.get("value")) == "0":
        press(app, understand['path'])
    if scope != "Read Only":
        app.in_app_menu("role=AXPopUpButton;exact=Access", scope, "Access menu")
    press_text(t, app, "Allow")
    t.wait("the client's next call to be answered", lambda: not client.call("list_accounts").get("is_error"), 60, interval=1.0)


def approve(t: Row, app: kit.App, client: Recorded, scope: str) -> None:
    if hasattr(mcp_client, "approve"):
        mcp_client.approve(t, app, client, scope)
    else:
        interim_approve(t, app, client, scope)
    client.journal.add(kind="person", action=WORDS["agentsEventApprovedAt"].replace("%1$@", scope), at=_approval_time(client.journal))


def _approval_time(journal: Journal) -> datetime:
    """The approval sits after the client's last refusal as not approved (it was made in the window in between)."""
    refused = [c for c in journal.calls if c.get("outcome") == "refused:client_not_approved"]
    return refused[-1]["at"] + timedelta(milliseconds=1) if refused else datetime.now()


def ordered(journal: Journal) -> None:
    journal.calls.sort(key=lambda c: c["at"])


def choose_app(t: Row, app: kit.App) -> str:
    node = t.wait("the approved app in the Apps card", lambda: app_row(app), 30)
    press(app, node['path'])
    t.wait("the app's section with Show Activity…", lambda: any(
        plain(n.get("description", "")) == "Show Activity…" for n in app.tree()), 30)
    return plain(node["description"]).rsplit(", ", 1)[0]


def sheet_path(app: kit.App) -> Optional[str]:
    tree = app.tree()
    title = next((n for n in tree if plain(n.get("value", "") or n.get("title", "") or n.get("description", "")) == "Agent Activity"), None)
    if not title:
        return None
    holders = [n["path"] for n in tree if n["role"] in ("AXSheet", "AXWindow", "AXDialog") and title["path"].startswith(n["path"] + "/")]
    return max(holders, key=len) if holders else title["path"].rsplit("/", 1)[0]


def sheet_once(t: Row, app: kit.App) -> Tuple[List[Dict[str, str]], List[str]]:
    """The activity sheet's entries as it shows them now, newest first, scrolled page by page to the end (Show More
    pressed while it shows), and every text the sheet holds."""

    def entries_now() -> Tuple[List[Dict[str, str]], List[str], List[Dict[str, Any]], List[str]]:
        tree = app.tree()
        root = sheet_path(app) or "w"
        inside = [n for n in tree if n["path"].startswith(root)]
        found, paths = [], []
        for node in inside:
            match = LABEL.match(plain(node.get("description", "") or node.get("title", "") or node.get("value", "")))
            if match:
                entry = {k: plain(v) for k, v in match.groupdict().items()}
                entry["label"] = plain(node.get("description", "") or node.get("title", ""))
                found.append(entry)
                paths.append(node["path"])
        texts = [str(n.get(k)) for n in inside for k in ("title", "description", "value") if n.get(k)]
        return found, texts, inside, paths

    collected: List[Dict[str, str]] = []
    texts: List[str] = []
    for _ in range(40):
        found, more_texts, inside, paths = entries_now()
        texts += more_texts
        # Merge this page into what was read: the page overlaps the last one where the scroll stopped.
        labels = [e["label"] for e in collected]
        start = 0
        for k in range(min(len(found), len(labels)), 0, -1):
            if [e["label"] for e in found[:k]] == labels[-k:]:
                start = k
                break
        collected += found[start:]
        show_more = next((n for n in inside if plain(n.get("description", "")) == "Show More"), None)
        scrolls = [n for n in inside if n["role"] == "AXScrollArea" and "AXScrollDownByPage" in n.get("actions", [])
                   and paths and paths[0].startswith(n["path"] + "/")]
        if show_more:
            press(app, show_more['path'])
            continue
        if scrolls and start < len(found):
            app.ax("action", f"path={max(scrolls, key=lambda n: len(n['path']))['path']}", "AXScrollDownByPage", check=False)
            continue
        break
    return collected, texts


def read_sheet(t: Row, app: kit.App, settle: int = 0, timeout: float = 45) -> Tuple[List[Dict[str, str]], List[str]]:
    """The sheet's entries once it lists at least `settle` (the app refreshes the sheet when the agent writes, at most
    once a second): read, and while fewer show, closed and opened again, which reads the log afresh."""
    deadline = time.monotonic() + timeout
    while True:
        entries, texts = sheet_once(t, app)
        if len(entries) >= settle or time.monotonic() > deadline:
            return entries, texts
        close_sheet(t, app)
        press_text(t, app, "Show Activity…")
        t.wait("the activity sheet", lambda: sheet_path(app), 30)


def open_sheet(t: Row, app: kit.App) -> str:
    open_agents(t, app)
    name = choose_app(t, app)
    press_text(t, app, "Show Activity…")
    t.wait("the activity sheet", lambda: sheet_path(app), 30)
    return name


def close_sheet(t: Row, app: kit.App) -> None:
    root = sheet_path(app)
    if not root:
        return
    done = next((n for n in app.tree() if n["path"].startswith(root) and n["role"] == "AXButton"
                 and plain(n.get("description", "")) == "Done"), None)
    if done:
        press(app, done['path'])
        t.wait("the activity sheet to close", lambda: not sheet_path(app), 15)


def dump(name: str, value: Any) -> None:
    DUMPS.mkdir(parents=True, exist_ok=True)
    (DUMPS / f"{name}.json").write_text(json.dumps(value, indent=1, default=str))


# MARK: The bundle's processes and the unified log


class Processes:
    """Every process of the row's bundle seen while the row runs: whatever runs an executable inside the copy's folder
    (`kit.processes_under`, the runner's own read-only listing), sampled every two seconds, plus pids added by hand."""

    def __init__(self, t: Row):
        self.t = t
        self.pids: Dict[int, str] = {}
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self._sample, daemon=True)
        self.thread.start()

    def _sample(self) -> None:
        while not self.stop.is_set():
            self.sample()
            self.stop.wait(2.0)

    def sample(self) -> None:
        try:
            for pid in kit.processes_under(self.t.app_folder):
                path = kit.executable(pid)
                if path and not path.endswith("/tuwunel"):
                    self.pids.setdefault(pid, path.rsplit("/", 1)[-1])
        except Exception:  # noqa: BLE001 - a listing that fails once is taken again two seconds later
            pass

    def add(self, pid: int, name: str) -> None:
        self.pids.setdefault(pid, name)

    def end(self) -> None:
        self.stop.set()
        self.thread.join(5)


def log_leaks(t: Row, pids: Dict[int, str], secrets_: Dict[str, str], since: datetime) -> List[str]:
    """Which secrets the unified log entries of `pids` hold since `since`, at every level, searched here (a `log`
    predicate is itself logged). A marker the row writes through /usr/bin/logger must come back, and the app and agent
    must have logged something, so an empty answer means the search worked."""
    marker = f"f5-log-check-{secrets.token_hex(4)}"
    subprocess.run(["/usr/bin/logger", marker], check=False, stdin=subprocess.DEVNULL, capture_output=True)
    chosen = " OR ".join(f"processID == {pid}" for pid in sorted(pids))
    result = kit.run(["/usr/bin/log", "show", "--start", since.strftime("%Y-%m-%d %H:%M:%S"), "--style", "ndjson",
                      "--info", "--debug", "--predicate", f'({chosen}) OR eventMessage == "{marker}"'], check=False, timeout=600)
    entries = []
    for line in result.stdout.splitlines():
        if line.startswith("{"):
            try:
                entries.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    own = [e for e in entries if e.get("processID") in pids]
    seen = {e.get("processID") for e in own}
    if not any(e.get("eventMessage") == marker for e in entries) or not own:
        raise Fail(f"the unified log search found its own marker: {any(e.get('eventMessage') == marker for e in entries)}, "
                   f"entries of the bundle's pids: {len(own)}; it cannot vouch that nothing was logged")
    by_name: Dict[str, int] = {}
    for e in own:
        name = pids.get(e.get("processID"), "?")
        by_name[name] = by_name.get(name, 0) + 1
    t.note(f"read {len(own)} unified log entries of {len(seen)} of the {len(pids)} bundle processes seen "
           f"({', '.join(f'{k} {v}' for k, v in sorted(by_name.items()))}) since {since:%H:%M:%S}")
    leaks = []
    for name, value in secrets_.items():
        hits = [e for e in own if value in json.dumps(e)]
        if hits:
            first = hits[0]
            leaks.append(f"{name} in {len(hits)} entries, first pid {first.get('processID')} "
                         f"({pids.get(first.get('processID'), '?')}) {first.get('subsystem', '')}/{first.get('category', '')}: "
                         f"“{str(first.get('eventMessage', ''))[:160]}”")
    return leaks


# MARK: The row


def send(client: Recorded, room: str, text: str, wait: int) -> Dict[str, Any]:
    return client.call("send_message", {"conversation": room, "markdown": text, "wait_seconds": wait})


def operation(answer: Dict[str, Any]) -> Tuple[str, str]:
    """The operation handle and state of a command's answer (an operation report, 50-agent-access.md 6.3), wherever
    in the structured result the report sits."""
    found: Dict[str, str] = {}

    def walk(value: Any) -> None:
        if isinstance(value, dict):
            for key in ("operation", "handle"):
                if isinstance(value.get(key), str) and "handle" not in found:
                    found["handle"] = value[key]
            if isinstance(value.get("state"), str) and "state" not in found:
                found["state"] = value["state"]
            for inner in value.values():
                walk(inner)
        elif isinstance(value, list):
            for inner in value:
                walk(inner)

    walk(answer.get("structured") or {})
    return found.get("handle", ""), found.get("state", "")


def message_texts(answer: Dict[str, Any]) -> List[str]:
    return [json.dumps(m) for m in (answer.get("structured") or {}).get("messages", [])]


def registration_settled(t: Row, app: kit.App, timeout: float = 120) -> str:
    """Waits until the app logs its agent registration as running or serving ("agent registration: <state>" from its
    pid): replacing the job before then meets the registrar mid-way, and it loads its own job again."""
    seen: List[str] = []

    def state() -> Optional[str]:
        entries = t.log('eventMessage BEGINSWITH "agent registration"', since=t.wall_start)
        seen[:] = [e["eventMessage"] for e in entries if e.get("processID") == app.pid]
        last = seen[-1][len("agent registration: "):] if seen else ""
        return last if last.startswith(("running", "serving")) else None

    try:
        settled = t.wait("the app's agent registration to settle", state, timeout, interval=3.0)
    except Fail:
        raise Fail(f"the app (pid {app.pid}) did not log its agent registration running or serving within "
                   f"{timeout:g} s; it logged: {seen or 'nothing'}") from None
    t.note(f"the app (pid {app.pid}) logged “agent registration: {settled}”")
    return settled


def quit_app(t: Row, app: kit.App) -> None:
    """The app's Quit menu item (`App.quit`); when the runner's step loses its race with the closing windows ("Quit
    Anyway" seen, then no windows to press it in), the process must still end within 30 s."""
    try:
        t.note(f"the app quit {app.quit():.1f} s after its Quit menu item")
    except Fail as failure:
        t.wait("the app process to end after Quit", lambda: not app.alive(), 30)
        t.note(f"the app's process ended after Quit, though the quit step reported: {str(failure)[:160]}")


def connected(t: Row, app: Optional[kit.App], journal: Journal, processes: Processes, label: str) -> Recorded:
    raw = mcp_client.connect(t, app, label=label, client_info={"name": "f5-client", "version": "1.0"})
    raw.initialize()
    processes.add(raw.process.pid, "sdk-client")
    for pid in kit.children_of([raw.process.pid]):
        processes.add(pid, kit.executable(pid).rsplit("/", 1)[-1] or "child")
    return Recorded(raw, journal)


def writes(t: Row, app: kit.App, client: Recorded, journal: Journal, server: kit.Server, bob: matrix.User,
           alice: matrix.User, rooms: Dict[str, str], plain_room: str, secret_room: str, marks: Dict[str, str],
           problems: List[str]) -> Dict[str, Any]:
    """Read and Send chosen in the app's section, sends into both rooms, and a send queued while the homeserver is
    down with its later result. Returns what the later checks need; leaves the activity sheet closed."""
    found: Dict[str, Any] = {"handle": "", "state": "", "while_queued": []}
    try:
        if hasattr(mcp_client, "set_scope"):
            mcp_client.set_scope(t, app, "Read and Send")
        else:
            choose_app(t, app)
            app.in_app_menu("role=AXPopUpButton;label=Access", "Read and Send", "the app's Access menu")
    except Fail as failure:
        in_app = [n for n in app.walk(80, backend=backends.IN_APP) if n["path"].startswith("w0/1")]
        problems.append(
            f"BLOCKED: Read and Send cannot be chosen, so no write was checked (a send, an encrypted send, a queued "
            f"send and its later result, a send while the app is quit). The outside driver sees the app's Access "
            f"pop-up (value Read Only, value not settable), and a test copy that is not frontmost cannot open it; the "
            f"in-app step finds nothing ({failure}): the in-app walk of the Settings pane gives "
            f"{len(in_app)} elements, roles {sorted({n['role'] for n in in_app})}")
        return found
    journal.person(WORDS["agentsEventChangedTo"].replace("%1$@", "Read and Send"))
    t.wait("the app's section to show Read and Send", lambda: any(
        n["role"] == "AXPopUpButton" and n.get("description") == "Access" and n.get("value") == "Read and Send"
        for n in app.tree()), 30)
    sent = send(client, plain_room, marks["plain"], 20)
    t.check(operation(sent)[1] == "succeeded", f"send_message into the plain room succeeded ({operation(sent)[1]})")
    t.wait("bob to see the client's plain message on the server",
           lambda: any(m["body"] == marks["plain"] for m in bob.texts(plain_room)), 30)
    sent = send(client, secret_room, marks["secret"], 20)
    t.check(operation(sent)[1] == "succeeded", f"send_message into the encrypted room succeeded ({operation(sent)[1]})")
    events = alice.messages(secret_room)
    t.check(any(e.get("type") == "m.room.encrypted" and e.get("sender") == alice.user_id for e in events)
            and not any(marks["secret"] in json.dumps(e) for e in events),
            "the server holds the encrypted room's message from the client only as m.room.encrypted")
    server.stop()
    queued = send(client, plain_room, marks["queued"], 0)
    found["handle"], found["state"] = operation(queued)
    t.check(bool(found["handle"]) and found["state"] not in ("succeeded", "failed", "cancelled"),
            f"with the homeserver stopped, send_message answered its operation in state {found['state']!r}")
    open_sheet(t, app)
    ordered(journal)
    found["while_queued"], _ = read_sheet(t, app, settle=len(expected(journal, rooms)))
    dump("while-queued", found["while_queued"])
    close_sheet(t, app)
    server.start()
    t.wait("bob to see the queued message on the server once it is back",
           lambda: any(m["body"] == marks["queued"] for m in bob.texts(plain_room)), 90, interval=1.0)
    final = client.call("get_operation", {"operation": found["handle"]})
    t.check(operation(final)[1] == "succeeded", f"get_operation answers the queued send {operation(final)[1]}")
    return found


@row("F5", "Every action is in the activity log; no message text in logs", unlocked=True)
def f5(t: Row) -> None:
    import rows_d1_d2  # the nio peer helper (NioHost), loaded by the runner already

    if mcp_client is None:
        raise kit.SetupError("scripts/acceptance/mcp_client.py (branch rows-f1-f2) is not here; F5 needs its SDK client")
    tag = secrets.token_hex(3)
    marks = {name: f"f5{name}{secrets.token_hex(6)}" for name in
             ("bob", "bobsecret", "plain", "secret", "queued", "agent", "readonly")}
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    nio = rows_d1_d2.NioHost(t).open(bob)
    nio.call("ext_ei_verify_identity", password=bob.password)
    plain_name, secret_name = f"F5 Plain {tag}", f"F5 Secret {tag}"
    plain_room = bob.create_room(plain_name, invite=[alice.user_id])
    secret_room = nio.call("create_room", name=secret_name, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(plain_room)
    alice.join(secret_room)
    bob.send_text(plain_room, marks["bob"])
    rooms = {plain_room: plain_name, secret_room: secret_name}
    processes = Processes(t)
    journal = Journal(t, alice.user_id)
    problems: List[str] = []
    try:
        app = t.launch()
        device = steps.sign_in(t, app, server, alice)
        t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
        steps.wait_shows_anywhere(t, app, plain_name, 60)
        steps.wait_shows_anywhere(t, app, secret_name, 60)
        nio.sync()
        sent = nio.call("send_text", room=secret_room, body=marks["bobsecret"])["event_id"]
        held = next((e for e in alice.messages(secret_room) if e.get("event_id") == sent), {})
        t.check(held.get("type") == "m.room.encrypted" and marks["bobsecret"] not in json.dumps(held),
                f"bob's nio sent {sent} into the encrypted room; the server holds it only as m.room.encrypted")
        registration_settled(t, app)
        client = connected(t, app, journal, processes, "client1")

        # Not approved, then approved Read Only: reads, a resource read, a refusal for scope, failures.
        approve(t, app, client, "Read Only")
        client.call("list_conversations")
        answer = client.call("read_messages", {"conversation": plain_room})
        t.check(any(marks["bob"] in m for m in message_texts(answer)),
                "read_messages of the plain room returned bob's message to the client")
        t.wait("read_messages of the encrypted room to return bob's message decrypted", lambda: any(
            marks["bobsecret"] in m for m in message_texts(client.call("read_messages", {"conversation": secret_room}))),
            60, interval=2.0)
        client.read_resource(f"fabric://account/{alice.user_id}/profile")
        refused = send(client, plain_room, marks["readonly"], 0)
        t.check(bool(refused.get("is_error")), "send_message under Read Only was refused")
        client.call("read_messages", {"conversation": f"!nothere{tag}:localhost"})
        try:
            client.read_resource(f"fabric://account/{alice.user_id}/nothing{tag}")
        except mcp_client.ClientError as error:
            t.note(f"a read of a resource that does not exist was answered: {error.message[:120]}")

        found = writes(t, app, client, journal, server, bob, alice, rooms, plain_room, secret_room, marks, problems)
        wrote = bool(found["handle"])
        open_sheet(t, app)
        ordered(journal)
        before_quit, sheet_texts = read_sheet(t, app, settle=len(expected(journal, rooms)))
        dump("before-quit", before_quit)
        close_sheet(t, app)

        # The app quits; the agent alone serves.
        quit_app(t, app)
        processes.sample()
        client.call("list_conversations")
        answer = client.call("read_messages", {"conversation": secret_room})
        t.check(any(marks["bobsecret"] in m for m in message_texts(answer)),
                "with the app quit, read_messages of the encrypted room returned bob's message decrypted")
        if wrote:
            sent = send(client, plain_room, marks["agent"], 20)
            t.check(operation(sent)[1] == "succeeded", f"with the app quit, send_message succeeded ({operation(sent)[1]})")
            t.wait("bob to see the agent's message on the server",
                   lambda: any(m["body"] == marks["agent"] for m in bob.texts(plain_room)), 30)

        # The agent restarts (launchd restarts the instance's own job).
        old_agent = t.agent_pid()
        kit.run(["/bin/launchctl", "kickstart", "-k", f"{kit.domain()}/{t.instance.label}"])
        new_agent = t.wait("launchd to run the agent again",
                           lambda: (lambda p: p if p and p != old_agent else None)(t.agent_pid()), 60)
        processes.add(new_agent, "Fabric")
        t.note(f"launchctl kickstart -k restarted the instance's agent: pid {old_agent}, then {new_agent}")
        client.close()
        client = connected(t, None, journal, processes, "client2")
        client.call("get_my_profile")
        if PROBE == "missing":
            journal.add(kind="call", tool="search_people", conversation=None, outcome="succeeded", result={})
            t.note("PROBE missing: the journal holds a search_people call the client never made")

        # The app opens again and shows everything.
        app = t.launch()
        open_sheet(t, app)
        ordered(journal)
        wanted = expected(journal, rooms)
        after, after_texts = read_sheet(t, app, settle=len(wanted))
        dump("after-restarts", after)
        dump("expected", [{k: v for k, v in e.items() if k != "calls"} | {"calls": describe(e)} for e in wanted])
        shown = list(reversed(after))
        app_name = shown[0]["app"] if shown else ""
        t.note(f"after the agent's restart and the app's relaunch the activity sheet lists {len(after)} entries, the "
               f"client's journal leaves {len(wanted)}; oldest first: " + " / ".join(e["label"] for e in shown))
        problems += compare(t, shown, wanted, app_name, {})
        earlier = [e["action"] + " | " + e["conversation"] for e in reversed(before_quit)]
        later = [e["action"] + " | " + e["conversation"] for e in shown[:len(earlier)]]
        if earlier != later:
            problems.append(f"the entries read before the app quit ({earlier}) are not the first ones after the "
                            f"restarts ({later})")
        if wrote:
            newest_send = next((e for e in found["while_queued"] if e["action"] == tool_words("send_message")), None)
            if newest_send and newest_send["result"] == WORDS["agentsResultDone"]:
                problems.append(f"while the homeserver was down and the send was only {found['state']}, its entry "
                                f"read “{newest_send['label']}”")
        problems += [f"the result shows a code, not words: {w}" for w in unreadable_words(shown)]
        shown_text = [name for name, m in marks.items() if any(m in x for x in sheet_texts + after_texts)]
        if shown_text:
            problems.append(f"the activity sheet shows message text: {shown_text}")

        # The unified log of every process of the bundle.
        processes.sample()
        processes.end()
        for launched in t.apps:
            processes.add(launched.pid, "Fabric (app)")
        for pid in (old_agent, new_agent):
            if pid:
                processes.add(pid, "Fabric (agent)")
        if PROBE == "plant":
            planted = subprocess.Popen(["/usr/bin/logger", f"planted {marks['bob']}"], stdin=subprocess.DEVNULL)
            planted.wait(10)
            processes.add(planted.pid, "logger (planted)")
            t.note(f"PROBE plant: /usr/bin/logger (pid {planted.pid}) wrote bob's message text into the log")
        named = {f"message text “{k}”": v for k, v in marks.items()}
        named.update({"alice's password": alice.password, "bob's password": bob.password,
                      "alice's runner token": alice.token, "bob's runner token": bob.token})
        if found["handle"]:
            named["the queued send's operation handle"] = found["handle"]
        leaks = log_leaks(t, processes.pids, named, t.wall_start)
        problems += [f"the unified log holds {leak}" for leak in leaks]
        t.note(f"searched the bundle's unified log for {len(named)} secrets ({', '.join(named)}): {len(leaks)} found")
        if problems:
            raise Fail(f"{len(problems)} problems: " + " || ".join(problems))
        t.note("every call of the client is in the activity log in order, with its app, account, conversation, time and "
               "result; nothing else is listed; no message text or secret is in the bundle's unified log")
        mcp_client.not_the_record(t)
    finally:
        processes.end()
