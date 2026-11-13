"""F1 and F2: agent access from a real MCP client (the MCP Python SDK) through the test copy's bundled helper.

To see a row fail on purpose, set FABRIC_F_BREAK before the run:
  F1: "agent-stopped" boots the agent's job out before the clients connect; "wrong-revision" expects 2025-03-26 from
      the 2025-11-25 client.
"""

from __future__ import annotations

import json
from pathlib import Path
import os
import time
from typing import Any, Dict, List, Optional

import kit
import mcp_client
from kit import Fail, Row, row

# The 16 tools of agent access (the scout's map, Sources/FabricAgentAccess/Tools/).
TOOLS = sorted([
    "list_accounts", "list_conversations", "get_conversation", "read_messages", "wait_for_events", "send_message",
    "search_people", "message_person", "search_public_rooms", "join_conversation", "respond_to_invite",
    "get_my_profile", "set_display_name", "rename_conversation", "get_operation", "cancel_operation",
])
BREAK = os.environ.get("FABRIC_F_BREAK", "")


def expected_revision(era: str) -> str:
    if BREAK == "wrong-revision" and era == "legacy":
        return "2025-03-26"
    return mcp_client.REVISION[era]


def agent_state(t: Row) -> Dict[str, Any]:
    state = mcp_client.agent_service(t)
    found = {k: state[k] for k in ("loaded", "state", "pid", "service", "has_service")}
    for line in state["text"].splitlines():
        key, sep, value = line.strip().partition(" = ")
        if sep and key in ("runs", "last exit code", "path", "last exit reason") and key not in found:
            found[key] = value
    return found


def launchd_line(state: Dict[str, Any]) -> str:
    return (f"pid {state['pid'] or '-'}, state {state['state'] or '-'}, runs {state.get('runs', '-')}, last exit "
            f"{state.get('last exit code', '-')}, service {'listed' if state['has_service'] else 'NOT listed'}, plist "
            f"{Path(state.get('path', '-')).name}")


def handshake_in(t: Row, era: str, when: str) -> str:
    """One SDK client in `era`: the handshake names the revision asked for, the tool list is the 16 tools, and every
    line the server wrote matches the official schema of that revision. Returns the evidence line."""
    client = mcp_client.connect(t, era=era, label=f"{when}-{era}")
    try:
        hand = client.initialize()
        want = expected_revision(era)
        result = hand["result"] or {}
        if era == "auto":
            named = result.get("supportedVersions", [])
            t.check(hand["protocol_version"] == want and want in named,
                    f"{when}, {era}: server/discover answered supportedVersions {named}; the SDK settled on "
                    f"{hand['protocol_version']} (asked for {want})")
        else:
            t.check(hand["protocol_version"] == want and result.get("protocolVersion") == want,
                    f"{when}, {era}: initialize at {mcp_client.REVISION[era]} was answered protocolVersion "
                    f"{result.get('protocolVersion')} (expected {want})")
        tools = client.list_tools()
        names = sorted(tool["name"] for tool in tools)
        listing = [line["message"] for line in client.lines() if line.get("method") == "tools/list"]
        shape = listing[-1].get("result", {}) if listing else {}
        modern_shape = "resultType" in shape
        t.check(names == TOOLS and modern_shape == (era == "auto"),
                f"{when}, {era}: tools/list gave the {len(names)} tools"
                f"{'' if names == TOOLS else ' (expected ' + ', '.join(TOOLS) + '; got ' + ', '.join(names) + ')'} "
                f"in the {'2026-07-28 shape (resultType)' if modern_shape else 'handshake shape (no resultType)'}")
        report = client.schema_report()
        t.check(report["checked"] > 0 and not report["violations"],
                f"{when}, {era}: {report['checked']} server lines checked against the official schema of "
                f"{hand['protocol_version']}, {len(report['violations'])} violations"
                + (f": {report['violations'][:2]}" if report["violations"] else ""))
        return hand["protocol_version"]
    finally:
        client.close()


def unsupported_revision(t: Row, when: str) -> None:
    """A client that speaks only revisions Fabric does not serve: a 2026-era request naming 2099-01-01 is answered
    -32022 with the supported list; an `initialize` at 2024-11-05 is answered with a revision Fabric serves, which such a
    client cannot speak, and the SDK refuses it. The helper stays up and serves the next request."""
    client = mcp_client.connect(t, era="auto", label=f"{when}-unsupported")
    try:
        client.command("raw", {"action": "start", "command": str(mcp_client.helper(t)), "args": [], "env": {}})
        future = {"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {"_meta": {
            "io.modelcontextprotocol/protocolVersion": "2099-01-01",
            "io.modelcontextprotocol/clientCapabilities": {},
            "io.modelcontextprotocol/clientInfo": {"name": "future-client", "version": "1"}}}}
        answer = client.command("raw", {"action": "line", "text": json.dumps(future), "answers": 1})
        error = (answer.get("answers") or [{}])[0].get("error", {})
        t.check(error.get("code") == -32022 and "2026-07-28" in json.dumps(error.get("data", {}))
                and "result" not in (answer.get("answers") or [{}])[0],
                f"{when}: a request at revision 2099-01-01 was refused: error {error.get('code')} "
                f"“{error.get('message')}”, data {json.dumps(error.get('data'))}")
        old = {"jsonrpc": "2.0", "id": 2, "method": "initialize", "params": {
            "protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "old-client", "version": "1"}}}
        answer = client.command("raw", {"action": "line", "text": json.dumps(old), "answers": 1})
        offered = (answer.get("answers") or [{}])[0].get("result", {}).get("protocolVersion")
        t.check(offered in ("2025-11-25", "2025-06-18"),
                f"{when}: an initialize at 2024-11-05 was answered with protocolVersion {offered}, a revision the server "
                f"serves, so a 2024-11-05 client ends the handshake (the MCP rule for an unserved revision)")
        ping = {"jsonrpc": "2.0", "id": 3, "method": "tools/list", "params": {"_meta": {
            "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": {},
            "io.modelcontextprotocol/clientInfo": {"name": "future-client", "version": "1"}}}}
        answer = client.command("raw", {"action": "line", "text": json.dumps(ping), "answers": 1})
        listed = (answer.get("answers") or [{}])[0].get("result", {}).get("tools", [])
        t.check(len(listed) == len(TOOLS), f"{when}: after both refusals the same helper answered a 2026-07-28 "
                                            f"tools/list with {len(listed)} tools")
        client.command("raw", {"action": "end"})
    finally:
        client.close()


@row("F1", "The server answers while the app is closed, in each protocol revision", unlocked=True)
def f1(t: Row) -> None:
    app = t.launch()
    t.wait("the agent's launchd job to run", t.agent_pid, 60)
    mcp_client.agent_settled(t, app)
    mcp_client.restore_service(t)
    first = agent_state(t)
    t.check(first["has_service"] and first["pid"].isdigit(),
            f"launchctl print {kit.domain()}/{t.instance.label} lists the copy's Mach service {first['service']}: "
            f"{first['has_service']} (state {first['state'] or '-'}, pid {first['pid'] or '-'})")
    t.note(f"launchctl print {kit.domain()}/{t.instance.label}: state {first['state']}, pid {first['pid']}, "
           f"Mach service {first['service']}")
    took = app.quit()
    t.check(not app.alive(), f"the app (pid {app.pid}) ended {took:.1f} s after its own Quit menu item")
    if BREAK == "agent-stopped":
        kit.bootout(t.instance.label)
        t.note("FABRIC_F_BREAK=agent-stopped: the agent's job was booted out")
        bare = mcp_client.Client(t, era="legacy", label="agent-stopped")
        try:
            hand = bare.initialize()
            t.note(f"agent stopped: the SDK client still got a handshake: {hand}")
        except kit.Fail as failure:
            t.note(f"agent stopped: the SDK client got no handshake: {str(failure)[:200]} (helper stderr: "
                   f"{(t.folder / 'mcp-clients' / 'server-agent-stopped.log').read_text().strip()[-160:] if (t.folder / 'mcp-clients' / 'server-agent-stopped.log').exists() else '-'})")
        finally:
            bare.close()
    t.note(f"before Quit, launchctl print: {launchd_line(first)}")
    closed = agent_state(t)
    t.check(closed["pid"] == first["pid"] and closed["has_service"],
            f"after Quit, launchctl print: {launchd_line(closed)}; the agent before Quit was pid {first['pid']}")
    for era in mcp_client.ERAS:
        handshake_in(t, era, "app closed")
    unsupported_revision(t, "app closed")
    after = agent_state(t)
    t.check(after["pid"] == first["pid"],
            f"after the closed-app clients the agent is still pid {after['pid']} (launchctl print)")
    second = t.launch()
    t.wait("the reopened app's window", lambda: second.tree(1), 30)
    for era in mcp_client.ERAS:
        handshake_in(t, era, "app open")
    opened = agent_state(t)
    t.check(opened["pid"] == first["pid"] and second.alive(),
            f"with the app open again (pid {second.pid}) the clients were served and the agent is still pid "
            f"{opened['pid']}, one process from before the first Quit to the end")
    mcp_client.not_the_record(t)
