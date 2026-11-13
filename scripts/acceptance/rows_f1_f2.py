"""F1 and F2: agent access from a real MCP client (the MCP Python SDK) through the test copy's bundled helper.

To see a row fail on purpose, set FABRIC_F_BREAK before the run:
  F1: "agent-stopped" boots the agent's job out before the clients connect; "wrong-revision" expects 2025-03-26 from
      the 2025-11-25 client.
  F2: "leak" counts the word "Fabric" as a fact of the account (the refusal text names it); "no-approval" presses
      Don't Allow where the row would press Allow; "no-remove" skips Remove before the last call; "no-read-and-send"
      leaves the client at Read Only where the row raises it.
"""

from __future__ import annotations

import json
import re
import secrets
from pathlib import Path
import os
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import mcp_client
import steps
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
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    t.wait("the agent's launchd job to run", t.agent_pid, 60)
    mcp_client.agent_settled(t, app)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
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
    owner = t.wait("the agent to hold the account store after Quit",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 30)
    t.check(str(owner) == first["pid"], f"after Quit only the agent (pid {owner}) holds {alice.user_id}'s account store "
                                         f"for writing (lsof); the app holds nothing")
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


# MARK: F2


def filler(schema: Dict[str, Any], facts: Dict[str, str]) -> Dict[str, Any]:
    """Arguments for a tool from its input schema: every required property gets a value of its type, the account's
    user id, the room's id or the conversation's id where the name says so, so a call is refused only for want of an
    approval, never for its shape."""
    arguments: Dict[str, Any] = {}
    properties = schema.get("properties", {})
    for name in schema.get("required", []):
        kind = properties.get(name, {}).get("type", "string")
        lowered = name.lower()
        if kind == "integer" or kind == "number":
            arguments[name] = 1
        elif kind == "boolean":
            arguments[name] = False
        elif kind == "array":
            arguments[name] = []
        elif kind == "object":
            arguments[name] = {}
        elif "enum" in properties.get(name, {}):
            arguments[name] = properties[name]["enum"][0]
        elif "account" in lowered:
            arguments[name] = facts.get("account", facts["user"])
        elif "conversation" in lowered or "room" in lowered:
            arguments[name] = facts.get("conversation", facts["room"])
        elif "user" in lowered or "person" in lowered:
            arguments[name] = facts["peer"]
        else:
            arguments[name] = "acceptance"
    return arguments


def leaks(answer: Any, facts: Dict[str, str]) -> List[str]:
    """The facts about the account that `answer` names (its user id, its server's peer, the room's id, name and the
    message text)."""
    text = json.dumps(answer)
    return [k for k in ("user", "peer", "room", "room_name", "message", "display") if facts.get(k) and facts[k] in text]


def unapproved_gets_nothing(t: Row, facts: Dict[str, str], label: str) -> str:
    """A client never approved: the handshake and the tool list work; every tool, the resource lists and a read of
    each resource template answer no fact about any account, only "not approved" with one request code. A connection
    may make 5 unapproved calls before its bucket refuses, so a fresh connection of the same client is opened every 4."""
    client = mcp_client.connect(t, label=f"{label}-list")
    client.initialize()
    tools = {tool["name"]: tool for tool in client.list_tools()}
    t.check(sorted(tools) == TOOLS, f"{label}: the handshake and tools/list worked unapproved ({len(tools)} tools)")
    resources = client.list_resources()
    templates = client.list_resource_templates()
    found = leaks({"resources": resources, "templates": templates}, facts)
    t.check(not found, f"{label}: resources/list gave {len(resources)} resources and {len(templates)} templates, naming no "
                       f"fact of the account" + (f" (named: {found})" if found else ""))
    client.close()
    codes: Dict[str, str] = {}
    calls = [("tool", name) for name in sorted(tools)] + [("resource", uri) for uri in templates]
    for start in range(0, len(calls), 4):
        connection = mcp_client.connect(t, label=f"{label}-calls{start // 4 + 1}")
        connection.initialize()
        for kind, name in calls[start:start + 4]:
            def one() -> Optional[Dict[str, Any]]:
                if kind == "tool":
                    answer = connection.call(name, filler(tools[name].get("inputSchema", {}), facts))
                else:
                    uri = re.sub(r"\{[^}]*account[^}]*\}", facts["user"], name)
                    uri = re.sub(r"\{[^}]*\}", facts["room"], uri)
                    try:
                        answer = connection.read_resource(uri)
                    except mcp_client.ClientError as error:
                        answer = {"is_error": True, "content": [{"type": "text", "text": error.message}],
                                  "structured": None}
                if "rate" in json.dumps(answer).lower() and not mcp_client.request_code(answer):
                    return None
                return answer
            answer = t.wait(f"{label}: an answer to {kind} {name} that is not a rate refusal", one, 120, interval=2.0)
            found = leaks(answer, facts)
            code = mcp_client.request_code(answer)
            if found or not code:
                raise Fail(f"{label}: {kind} {name} answered {json.dumps(answer)[:400]} (facts named: {found}, request "
                           f"code: {code or 'none'})")
            codes[f"{kind} {name}"] = code
        connection.close()
    distinct = sorted(set(codes.values()))
    t.check(len(distinct) == 1, f"{label}: all {len(codes)} calls ({len(tools)} tools, {len(templates)} resource "
                                f"templates) answered “not approved” with request {', '.join(distinct)} and no fact")
    return distinct[0]


def keychain_file(t: Row) -> Optional[str]:
    path = t.root / "host-keychain.json"
    return path.read_text() if path.exists() else None


def conversation_of(answer: Dict[str, Any], name: str) -> Optional[str]:
    """The conversation id list_conversations gives the room called `name`."""
    structured = answer.get("structured") or {}
    for entry in structured.get("conversations", []) if isinstance(structured, dict) else []:
        if isinstance(entry, dict) and name in json.dumps(entry):
            for key in ("conversation", "id", "conversation_id"):
                if isinstance(entry.get(key), str):
                    return entry[key]
    return None


@row("F2", "A client is approved once in Fabric with a scope; an unapproved client gets nothing", unlocked=True)
def f2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    name = f"Agent room {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    said = f"before any approval {secrets.token_hex(3)}"
    bob.send_text(room, said)
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    mcp_client.agent_settled(t, app)
    steps.wait_shows(t, app, name, timeout=60)
    facts = {"user": alice.user_id, "peer": bob.user_id, "room": room, "room_name": name, "message": said}
    if BREAK == "leak":
        facts["display"] = "Fabric"

    code = unapproved_gets_nothing(t, facts, "never approved")
    keychain_before = keychain_file(t)
    first = mcp_client.connect(t, label="approved-first")
    first.initialize()
    catalog = {tool["name"]: tool for tool in first.list_tools()}
    if BREAK == "no-approval":
        mcp_client.deny(t, app, first, code=code)
        approval = {"texts": [], "acknowledged": False, "answer": first.call("list_accounts", {})}
    else:
        approval = mcp_client.approve(t, app, first, "Read Only", code=code)
    t.note(f"the sheet for the Python interpreter (an unsigned program) showed: “{' | '.join(approval['texts'])}”; "
           f"“I understand” {'had to be ticked before Allow' if approval['acknowledged'] else 'was not asked'}")
    t.check(keychain_file(t) != keychain_before,
            "the grant's anchor was written into the instance's own keychain file (host-keychain.json changed); no "
            "Keychain dialog can have shown, the login keychain is not used by a test copy")
    accounts = approval["answer"]
    t.check(not accounts.get("is_error") and alice.user_id in json.dumps(accounts),
            f"Read Only: list_accounts names {alice.user_id}")
    listed = first.call("list_conversations", {})
    conversation = conversation_of(listed, name)
    t.check(not listed.get("is_error") and conversation is not None,
            f"Read Only: list_conversations lists “{name}” as {conversation}")
    facts["conversation"] = conversation or room
    shown = sorted(tool["name"] for tool in first.list_tools())
    hidden = sorted(set(TOOLS) - set(shown))
    t.note(f"Read Only: tools/list now lists {len(shown)} tools; not listed: {', '.join(hidden) or 'none'}")
    tools = catalog
    attempt = f"refused at read only {secrets.token_hex(3)}"
    send_args = filler(tools["send_message"].get("inputSchema", {}), facts)
    for key in send_args:
        if key in ("markdown", "text", "body", "message"):
            send_args[key] = attempt
    if attempt not in send_args.values():
        raise Fail(f"the row found no text field in send_message's input schema to put its message in: {send_args}")
    send_args_read_only = dict(send_args)
    refused = first.call("send_message", send_args)
    renamed = first.call("rename_conversation", dict(filler(tools["rename_conversation"].get("inputSchema", {}), facts),
                                                     **{k: "renamed at read only" for k in ("name", "title")
                                                        if k in tools["rename_conversation"].get("inputSchema", {}).get("properties", {})}))
    display = first.call("set_display_name", dict(filler(tools["set_display_name"].get("inputSchema", {}), facts),
                                                  **{k: "read only name" for k in ("display_name", "name")
                                                     if k in tools["set_display_name"].get("inputSchema", {}).get("properties", {})}))
    writes = {"send_message": refused, "rename_conversation": renamed, "set_display_name": display}
    t.check(all(answer.get("is_error") for answer in writes.values()),
            "Read Only: every write refused: " + "; ".join(f"{k}: {json.dumps(v.get('structured') or v.get('content'))[:120]}"
                                                           for k, v in writes.items()))

    again = mcp_client.connect(t, label="approved-new-connection")
    again.initialize()
    answer = again.call("list_accounts", {})
    t.check(not answer.get("is_error") and alice.user_id in json.dumps(answer),
            "a new connection of the same client is served without asking again")
    again.close()

    app.quit()
    kit.bootout(t.instance.label)
    t.wait("launchd to forget the agent's job", lambda: kit.job(t.instance.label) is None, 30)
    t.note("the app quit through its menu and the agent's job was booted out (both processes ended)")
    app = t.launch()
    mcp_client.agent_settled(t, app, strict=False)
    restarted = mcp_client.connect(t, label="approved-after-restart")
    restarted.initialize()
    answer = restarted.call("list_accounts", {})
    t.check(not answer.get("is_error") and alice.user_id in json.dumps(answer),
            f"after the app and the agent restarted (agent pid now {t.agent_pid()}), the same client is served "
            f"without asking again")

    blocked: List[str] = []
    status = "Can read"
    try:
        if BREAK != "no-read-and-send":
            mcp_client.set_scope(t, app, "Read and Send", status="Can read")
    except Fail as failure:
        blocked.append(f"Read and Send could not be chosen, so no send was tried: {failure}"[:900])
        t.note(f"NOT CHECKED: {blocked[-1]}")
        events = json.dumps(bob.messages(room, 100))
        t.check(attempt not in events and "renamed at read only" not in events,
                f"after the app and the agent restarted, the server's room holds none of the Read Only writes (the refused "
                f"send, the rename); weaker than an ordering proof: no later write of the agent was possible")
    else:
        status = "Can read and send"
        sent = f"sent at read and send {secrets.token_hex(3)}"
        send_args = dict(send_args)
        for key in send_args:
            if send_args[key] == attempt:
                send_args[key] = sent
        result = restarted.call("send_message", send_args)
        t.check(not result.get("is_error") and sent in send_args.values(),
                f"Read and Send: send_message with markdown “{sent}” accepted ({json.dumps(result.get('structured'))[:200]})")
        try:
            arrived = t.wait("bob to see the agent's message on the server",
                             lambda: [m for m in bob.texts(room) if m["body"] == sent and m["sender"] == alice.user_id], 60)
        except Fail as failure:
            raise Fail(f"{failure}; the room's newest messages as bob reads them: "
                       f"{[(m['sender'], m['body'], m['event_id']) for m in bob.texts(room)[:6]]}; as alice reads them: "
                       f"{[(m['sender'], m['body'], m['event_id']) for m in alice.texts(room)[:6]]}") from None
        t.note(f"bob read “{sent}” from {alice.user_id} on the server ({arrived[0]['event_id']})")
        bodies = [m["body"] for m in bob.texts(room, 100)]
        room_name = bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.name").get("name")
        shown_name = bob.call("GET", f"/_matrix/client/v3/profile/{matrix.quote(alice.user_id)}").get("displayname")
        t.check(attempt in json.dumps(send_args_read_only) and attempt not in bodies and room_name == name
                and shown_name != "read only name",
                f"after the Read and Send message ({arrived[0]['event_id']}) the server holds none of the Read Only writes "
                f"made before it: “{attempt}” is not among the room's {len(bodies)} messages, the room is still named "
                f"“{room_name}”, {alice.user_id}'s display name is “{shown_name}”")

    other = mcp_client.connect(t, python=mcp_client.other_client(t), label="other-client")
    other.initialize()
    other_code = mcp_client.first_refusal(t, other)
    t.check(other_code != code, f"a different program (the same interpreter copied to {mcp_client.other_client(t)}) is "
                                f"not approved: request {other_code}")
    denied = mcp_client.deny(t, app, other, code=other_code)
    answer = other.call("list_accounts", {})
    t.check(answer.get("is_error") and not leaks(answer, facts),
            f"after Don't Allow (“{denied['row']}”) its list_accounts gets nothing: {json.dumps(answer)[:200]}")

    removed = mcp_client.remove(t, app, status=status) if BREAK != "no-remove" else "nothing (FABRIC_F_BREAK=no-remove)"
    answer = restarted.call("list_accounts", {})
    t.check(answer.get("is_error") and not leaks(answer, facts),
            f"after Remove of “{removed}” the client's next call is refused: {json.dumps(answer)[:200]}")
    mcp_client.not_the_record(t)
    if blocked:
        raise Fail("every other check held; not proven: " + " / ".join(blocked))
