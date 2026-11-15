"""F3: the first tools of agent access do what their names say, on the real bundle.

The client is the MCP Python SDK, started by `mcp_client.connect` on the test copy's own bundled `fabric-mcp` (written
by the helper of rows F1 and F2), and approved in Settings › Agents. alice's account is signed in on
the app through a proxy of the row's (`FaultProxy`, after rows_l1_l2's `HoldingProxy`), so the row can cut the network
under a queued write. Every claim is checked on the homeserver directly, never through the proxy, by the users' own
API sessions, and in the encrypted room by a cross-signed matrix-nio peer of bob's: what it wrote must come back
decrypted, and what the client sends must reach it encrypted and decrypt.

Tool by tool (wait_for_events belongs to row F4):
- list_accounts and get_my_profile match the server's whoami, the device the app signed in and the profile;
- list_conversations and get_conversation match the server's joined rooms, invitations and members;
- read_messages returns the nio peer's plaintext from the encrypted room, never its ciphertext or a placeholder;
- send_message arrives once in a plain room, and encrypted in the encrypted room, where the nio peer decrypts it;
- message_person creates one direct chat with a new person (the server shows one invitation, `is_direct`) and reuses
  it the second time; search_people and search_public_rooms return what the server's own searches return;
- join_conversation, respond_to_invite, rename_conversation and set_display_name show on the server as the membership,
  the name event and the profile;
- get_operation and cancel_operation report and withdraw a send queued while the proxy is down, which never reaches
  the server.
The client is approved Read Only first: the read tools run, every write tool must refuse and the server must show no
change. The write tools are the catalogue's (tools/list before the approval, each tool whose annotations say
`readOnlyHint` false), each called with arguments built from its input schema, so a new write tool is tried with no
change here. Then it is raised to Read and Send through its Access pop-up in Settings › Agents (an in-app step) for the
write tools; while no step can pick that pop-up in a test copy the writes are reported as not run.

`F3_FAULT` in the environment makes the row meet the failures it exists to catch:
- `ciphertext`: the proxy hands the app the nio peer's encrypted events as plain messages whose body is the ciphertext,
  so read_messages returns ciphertext;
- `twice`: the proxy forwards the client's plain-room send a second time under another transaction, so it arrives
  twice;
- `readonly`: alice's own API session writes into the plain room while the client's Read Only writes are refused,
  as a write that reached the server would show (the scope cannot be left at Read and Send while nothing can raise it,
  see .build/acceptance-defects/f3.md 2).
"""

from __future__ import annotations

import json
import os
import secrets
import time
import urllib.parse
from typing import Any, Callable, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import steps
from kit import Fail, Row, row
from rows_l1_l2 import HoldingProxy, NioHost, ProxiedServer, parse_send

FAULTS = ("ciphertext", "twice", "readonly")


# MARK: The write tools, from the catalogue


def write_tools(catalog: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """The tools of `catalog` (tools/list) that change something: their annotations say `readOnlyHint` false. A tool
    added to the catalogue is in this list with no change here."""
    return sorted((tool for tool in catalog if tool.get("annotations", {}).get("readOnlyHint") is False),
                  key=lambda tool: tool["name"])


def write_attempts(tool: Dict[str, Any], conversations: List[str], person: str, text: str,
                   operation: str) -> List[Dict[str, Any]]:
    """The calls of `tool` the Read Only check makes, built from its input schema: every required property gets a
    value by its name and type (a conversation, a person, the message text, a name, an operation), one call for each
    of `conversations` where it takes a conversation and for each value where it takes one of a list; `wait_seconds`
    is 10 where the tool has it. A required property the rules do not know fails the row, so a new tool's call is
    never made with a value it would refuse for its shape rather than for the scope."""
    schema = tool.get("inputSchema", {})
    properties = schema.get("properties", {})
    choices: List[List[Tuple[str, Any]]] = []
    for name in schema.get("required", []):
        spec = properties.get(name, {})
        lowered = name.lower()
        if "enum" in spec:
            values = list(spec["enum"])
        elif "conversation" in lowered or "room" in lowered:
            values = list(conversations)
        elif "person" in lowered or "user" in lowered:
            values = [person]
        elif "operation" in lowered:
            values = [operation]
        elif spec.get("type", "string") == "string" and any(k in lowered for k in ("markdown", "text", "body", "message", "name")):
            values = [text]
        else:
            raise Fail(f"the Read Only check has no value for {tool['name']}'s required property {name!r} ({spec}); "
                       "add a rule for its name or type to write_attempts")
        choices.append([(name, value) for value in values])
    calls: List[Dict[str, Any]] = [{"wait_seconds": 10} if "wait_seconds" in properties else {}]
    for options in choices:
        calls = [dict(call, **{name: value}) for call in calls for name, value in options]
    return calls


# MARK: The proxy


class FaultProxy(HoldingProxy):
    """The holding proxy, able to make two faults of the row's (`F3_FAULT`): hand the app ciphertext as message text,
    or forward one send twice."""

    def __init__(self, t: Row, upstream: str, port: int, fault: str):
        self.fault = fault
        self.sender = ""            # whose encrypted events become plain ciphertext messages
        self.twice_marker = b""     # a send whose body holds this is forwarded a second time
        self.rewritten = 0
        self.duplicated: List[Dict[str, Any]] = []
        super().__init__(t, upstream, port)

    def _forward(self, method: str, path: str, headers: Any, body: Optional[bytes]) -> Optional[Tuple[int, List, bytes]]:
        if self.fault == "ciphertext":
            # Plain JSON back from the server, so the answer can be rewritten.
            headers = {k: v for k, v in headers.items() if k.lower() != "accept-encoding"}
        answer = super()._forward(method, path, headers, body)
        if answer is None:
            return None
        status, answer_headers, data = answer
        if self.fault == "ciphertext" and method == "GET" and status == 200 and b"m.megolm.v1" in data:
            rewritten = self._as_ciphertext(data)
            if rewritten is not None:
                data = rewritten
        if (self.fault == "twice" and self.twice_marker and body and self.twice_marker in body and status == 200
                and parse_send(method, path)):
            again = urllib.parse.urlparse(path)
            path_again = again.path + "-again" + (f"?{again.query}" if again.query else "")
            repeat = super()._forward(method, path_again, headers, body)
            self.duplicated.append({"path": path_again, "status": repeat[0] if repeat else None})
            self.twice_marker = b""
        return status, answer_headers, data

    def _as_ciphertext(self, data: bytes) -> Optional[bytes]:
        try:
            value = json.loads(data)
        except ValueError:
            return None
        changed = [0]

        def walk(node: Any) -> None:
            if isinstance(node, dict):
                content = node.get("content")
                if (node.get("type") == "m.room.encrypted" and node.get("sender") == self.sender
                        and isinstance(content, dict) and content.get("algorithm") == "m.megolm.v1.aes-sha2"):
                    node["type"] = "m.room.message"
                    node["content"] = {"msgtype": "m.text", "body": content.get("ciphertext", "")}
                    changed[0] += 1
                    return
                for child in node.values():
                    walk(child)
            elif isinstance(node, list):
                for child in node:
                    walk(child)

        walk(value)
        if not changed[0]:
            return None
        self.rewritten += changed[0]
        return json.dumps(value).encode()


# MARK: The client's answers


class Answer:
    """One tool call as the SDK client saw it: the result's error flag, structured content, text and Fabric's error
    code, or the protocol error the call raised."""

    def __init__(self, name: str, arguments: Dict[str, Any], raw: Any = None, raised: Optional[BaseException] = None):
        self.name = name
        self.arguments = arguments
        self.raised = raised
        self.is_error = raised is not None
        self.structured: Dict[str, Any] = {}
        self.text = ""
        self.meta: Dict[str, Any] = {}
        if raw is not None:
            pick = (lambda key, *others: next((raw[k] for k in (key, *others) if k in raw), None)) if isinstance(
                raw, dict) else (lambda key, *others: next((getattr(raw, k) for k in (key, *others) if hasattr(raw, k)),
                                                           None))
            self.is_error = bool(pick("is_error", "isError"))
            self.structured = pick("structured", "structured_content", "structuredContent") or {}
            self.meta = pick("meta", "_meta") or {}
            blocks = pick("content") or []
            texts = []
            for block in blocks:
                text = block.get("text") if isinstance(block, dict) else getattr(block, "text", None)
                if text:
                    texts.append(text)
            self.text = "\n".join(texts)
            if not self.structured and not self.is_error and self.text.startswith("{"):
                try:
                    self.structured = json.loads(self.text)
                except ValueError:
                    pass

    @property
    def code(self) -> str:
        error = self.meta.get("app.fabric/error") if isinstance(self.meta, dict) else None
        if isinstance(error, dict) and error.get("code"):
            return str(error["code"])
        if self.raised is not None:
            return f"raised {type(self.raised).__name__}"
        return ""

    def __getitem__(self, key: str) -> Any:
        return self.structured.get(key)

    def get(self, key: str, default: Any = None) -> Any:
        return self.structured.get(key, default)

    def brief(self, limit: int = 600) -> str:
        if self.raised is not None:
            shown = f"raised {type(self.raised).__name__}: {self.raised}"
        elif self.is_error:
            shown = f"isError, code {self.code or '?'}: {self.text}"
        else:
            shown = json.dumps(self.structured, ensure_ascii=False)
        return shown if len(shown) <= limit else shown[:limit] + "…"


class Tools:
    """The approved client, one call per tool, each call kept for the evidence."""

    def __init__(self, t: Row, client: Any, client_error: Optional[type] = None, answer_ask: Optional[Any] = None):
        self.t = t
        self.client = client
        # Answers an ask in the app's window (Settings › Agents' ask card): a program asks before it does what other
        # people see, by default, so a write that waits for approval is allowed there, as the person would.
        self.answer_ask = answer_ask
        # The client's own error for a call the SDK reported as failed (a protocol error), which is the call's answer.
        self.client_error = client_error
        self.calls: List[Answer] = []

    def call(self, name: str, /, **arguments: Any) -> Answer:
        try:
            answer = Answer(name, arguments, raw=self.client.call(name, arguments))
        except Fail as error:
            if self.client_error is None or not isinstance(error, self.client_error):
                raise
            answer = Answer(name, arguments, raised=error)
        except Exception as error:  # noqa: BLE001 - a protocol error is the call's answer, kept as evidence
            answer = Answer(name, arguments, raised=error)
        self.calls.append(answer)
        return answer

    def ok(self, name: str, /, **arguments: Any) -> Answer:
        """A call that must succeed."""
        answer = self.call(name, **arguments)
        if answer.is_error:
            raise Fail(f"{name}({shown(arguments)}) answered {answer.brief()}")
        return answer

    def settled(self, name: str, timeout: float = 90, /, **arguments: Any) -> Answer:
        """A command that must succeed: its report, followed with get_operation until it is no longer under way."""
        answer = self.ok(name, **arguments)
        report = answer
        deadline = time.monotonic() + timeout
        asked = False
        while report.get("state") in ("queued", "running", "waiting"):
            approval = report.get("approval") or {}
            if approval.get("state") == "waiting_for_approval" and not asked:
                if self.answer_ask is None:
                    raise Fail(f"{name}({shown(arguments)}) waits for the user's approval and the row cannot answer it")
                self.t.note(f"{name} waited for approval (lapses at {approval.get('expires_at')}); allowing it in the window")
                self.answer_ask()
                asked = True
            if time.monotonic() > deadline:
                raise Fail(f"{name}({shown(arguments)}) was still {report.get('state')} after {timeout:g} s "
                           f"({report.brief()})")
            time.sleep(1)
            report = self.ok("get_operation", operation=answer["operation"])
        if report.get("state") != "succeeded":
            raise Fail(f"{name}({shown(arguments)}) ended {report.get('state')}: {report.brief()}")
        return report


def shown(arguments: Dict[str, Any]) -> str:
    return ", ".join(f"{k}={json.dumps(v, ensure_ascii=False)}" for k, v in arguments.items())


# MARK: The server's view


def events(reader: matrix.User, room: str, limit: int = 200) -> List[Dict[str, Any]]:
    """The room's events as `reader` gets them from the server, oldest first."""
    return list(reversed(reader.messages(room, limit)))


def event(reader: matrix.User, room: str, event_id: str) -> Optional[Dict[str, Any]]:
    try:
        return reader.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/event/{matrix.quote(event_id)}")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def bodies_from(reader: matrix.User, room: str, sender: str) -> List[str]:
    return [e.get("content", {}).get("body") for e in events(reader, room)
            if e.get("sender") == sender and e.get("type") == "m.room.message"]


# Seconds a send is left to settle before its copies are counted: a second copy the app makes (a resend after a lost
# answer) arrives after the first.
SETTLE_S = 15


def settled_events(t: Row, reader: matrix.User, room: str, sender: str, before: set) -> List[Dict[str, Any]]:
    """`sender`'s events in `room` that are not in `before` (event ids), read once `SETTLE_S` seconds have passed with
    no new one arriving, so a late second copy is counted."""
    def new() -> List[Dict[str, Any]]:
        return [e for e in events(reader, room) if e.get("sender") == sender and e.get("event_id") not in before
                and e.get("type") not in ("m.room.member", "m.reaction")]
    seen = new()
    quiet = time.monotonic()
    while time.monotonic() - quiet < SETTLE_S:
        time.sleep(1)
        now = new()
        if len(now) != len(seen):
            seen, quiet = now, time.monotonic()
    return seen


def initial_sync(user: matrix.User) -> Dict[str, Any]:
    return user.call("GET", "/_matrix/client/v3/sync?timeout=0")


def invites_of(user: matrix.User) -> Dict[str, Dict[str, Any]]:
    """The rooms `user` is invited to, with the invite event the server holds for each."""
    found = {}
    for room, data in initial_sync(user).get("rooms", {}).get("invite", {}).items():
        member = next((e for e in data.get("invite_state", {}).get("events", [])
                       if e.get("type") == "m.room.member" and e.get("state_key") == user.user_id), {})
        found[room] = member
    return found


def joined_rooms(user: matrix.User) -> List[str]:
    return sorted(user.call("GET", "/_matrix/client/v3/joined_rooms").get("joined_rooms", []))


def rooms_shared(alice: matrix.User, person: matrix.User) -> List[str]:
    """The rooms the server holds with both `alice` (joined) and `person` (joined or invited)."""
    return [room for room in joined_rooms(alice) if alice.membership(room, person.user_id) in ("join", "invite")]


def display_name(user: matrix.User) -> Optional[str]:
    try:
        return user.call("GET", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname").get(
            "displayname")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def room_name(user: matrix.User, room: str) -> Optional[str]:
    try:
        return user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.name").get("name")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def public_room(owner: matrix.User, name: str, alias: str) -> str:
    return owner.call("POST", "/_matrix/client/v3/createRoom", {
        "name": name, "preset": "public_chat", "visibility": "public", "room_alias_name": alias,
        "topic": f"{name}, for row F3"})["room_id"]


def set_profile_name(user: matrix.User, name: str) -> None:
    user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname", {"displayname": name})


# MARK: Settings › Agents


# MARK: The row


@row("F3", "The first tools work: accounts, conversations, read (decrypted), send, message a new person, search, "
           "join, rename, display name", unlocked=True)
def f3(t: Row) -> None:
    fault = os.environ.get("F3_FAULT", "")
    if fault and fault not in FAULTS:
        raise kit.SetupError(f"F3_FAULT must be one of {', '.join(FAULTS)}, not {fault!r}")
    if fault:
        t.note(f"F3_FAULT={fault}: this run must fail")
    tag = secrets.token_hex(2)
    server = t.server()
    alice, bob, carol, dave = (server.register(n) for n in ("alice", "bob", "carol", "dave"))
    set_profile_name(carol, f"Carol Fthree {tag}")
    set_profile_name(dave, f"Dave Fthree {tag}")
    proxy = FaultProxy(t, server.url, t.instance.port_base + 7, fault)
    proxy.sender = bob.user_id
    nio = NioHost(t)
    peer = nio.open(bob)

    plain_name, secret_name = f"F3 plain {tag}", f"F3 secret {tag}"
    plain = alice.create_room(plain_name, invite=[bob.user_id])
    bob.join(plain)
    secret = bob.create_room(secret_name, invite=[alice.user_id], encrypted=True)
    alice.join(secret)
    nio.call(peer, "sync_once", timeout_ms=0)
    lobby_name = f"F3 Lobby {tag}"
    lobby = public_room(dave, lobby_name, f"f3lobby{tag}")
    lobby_two = public_room(dave, f"F3 Hall {tag}", f"f3hall{tag}")
    bob.send_text(plain, f"F3 from bob {tag}")

    app = t.launch()
    device = steps.sign_in(t, app, ProxiedServer(proxy.url), alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 90)
    # The peer learns the Mac's new device, then writes two messages the app must read decrypted.
    nio.call(peer, "sync_once", timeout_ms=0)
    nio.call(peer, "sync_once", timeout_ms=0)
    secrets_sent = [f"F3 secret {i} {secrets.token_hex(4)}" for i in (1, 2)]
    secret_ids = [nio.call(peer, "send_text", room=secret, body=text)["event_id"] for text in secrets_sent]
    on_server = [event(alice, secret, e) for e in secret_ids]
    t.check(all(e and e.get("type") == "m.room.encrypted" for e in on_server),
            f"the nio peer's two messages are on the server encrypted ({', '.join(secret_ids)})")
    ciphertexts = [e["content"].get("ciphertext", "") for e in on_server if e]

    try:
        import mcp_client  # noqa: PLC0415 - written by rows F1 and F2's helper; see the module docstring
    except ImportError:
        raise kit.SetupError("scripts/acceptance/mcp_client.py is not on this branch yet (rows F1 and F2 write it); "
                             "the setup up to the client ran") from None
    mcp_client.agent_settled(t, app)  # before connect: a stand-in job must not meet the registrar mid-verification
    client = mcp_client.connect(t, app)  # closed with the row, whatever ends it
    shake = client.initialize()
    t.note(f"the SDK client connected at revision {shake.get('protocol_version')}")
    # The catalogue as the server lists it before any approval, every tool with its annotations and input schema: the
    # Read Only check tries every tool it marks as one that changes something (a listing under Read Only leaves those out).
    catalog = client.list_tools()
    # Approved Read Only first (the read tools and every write's refusal), then raised to Read and Send in the app's
    # own section for the writes (the shared set_scope, through the in-app "Access menu" step).
    # F3_APPROVE="Read and Send" approves that scope in the sheet itself and skips the Read Only part.
    approve_scope = os.environ.get("F3_APPROVE", "Read Only")
    mcp_client.approve(t, app, client, approve_scope)
    tools = Tools(t, client, getattr(mcp_client, "ClientError", None), answer_ask=lambda: mcp_client.answer_ask(t, app))
    scope = {"access": "read" if approve_scope == "Read Only" else "read_and_send"}  # what list_accounts must say
    failures: List[str] = []

    def tool(what: str, body: Callable[[], str]) -> None:
        try:
            t.note(f"PASS {what}: {body()}")
        except Fail as failure:
            failures.append(f"{what}: {failure}")
            t.note(f"FAIL {what}: {failure}")

    # Accounts and profile.
    def accounts() -> str:
        listed = tools.ok("list_accounts")["accounts"] or []
        ids = [a.get("id") for a in listed]
        me = alice.whoami()
        if ids != [me["user_id"]]:
            raise Fail(f"list_accounts lists {ids}; the server's whoami is {me['user_id']}")
        one = listed[0]
        if one.get("access") != scope["access"] or one.get("state") != "ready":
            raise Fail(f"alice's account reads access {one.get('access')}, state {one.get('state')}: {listed}")
        return f"one account {ids[0]}, access {one.get('access')}, ready, homeserver {one.get('homeserver')} " \
               f"(the server's whoami: {me['user_id']})"

    tool("list_accounts", accounts)

    def profile() -> str:
        mine = tools.ok("get_my_profile")
        held = display_name(alice)
        if mine["user_id"] != alice.user_id or mine["device_id"] != device or mine.get("display_name") != held:
            raise Fail(f"get_my_profile answered {mine.brief()}; the server: {alice.user_id}, device {device}, "
                       f"display name {held!r}")
        return f"{mine['user_id']}, device {mine['device_id']} (the one the app signed in), display name {held!r}"

    tool("get_my_profile", profile)

    # Conversations.
    def conversations() -> str:
        def matches() -> Optional[str]:
            listed = tools.ok("list_conversations")["conversations"] or []
            joined = sorted(c["id"] for c in listed if c.get("membership") == "joined")
            invited = sorted(c["id"] for c in listed if c.get("membership") == "invited")
            held_joined, held_invited = joined_rooms(alice), sorted(invites_of(alice))
            matches.last = f"tool: joined {joined}, invited {invited}; server: joined {held_joined}, " \
                           f"invited {held_invited}"
            return matches.last if (joined, invited) == (held_joined, held_invited) else None

        matches.last = ""
        try:
            return t.wait("list_conversations to match the server's rooms", matches, 60, interval=2)
        except Fail:
            raise Fail(f"list_conversations never matched the server within 60 s: {matches.last}") from None

    tool("list_conversations", conversations)

    def conversation() -> str:
        found = []
        for room, encrypted in ((plain, False), (secret, True)):
            facts = tools.ok("get_conversation", conversation=room)
            members = sorted(m.get("person") for m in facts.get("members") or [])
            held = sorted(alice.joined_members(room))
            if facts.get("encrypted") is not encrypted or members != held or facts.get("member_count") != len(held):
                raise Fail(f"get_conversation({room}) answered {facts.brief()}; the server: members {held}, "
                           f"encrypted {encrypted}")
            found.append(f"{room}: encrypted {encrypted}, members {members}")
        return "; ".join(found) + " as the server holds them"

    tool("get_conversation", conversation)

    # Reading, decrypted.
    def read_encrypted() -> str:
        last = [None]

        def decrypted() -> Optional[List[Dict[str, Any]]]:
            page = tools.ok("read_messages", conversation=secret)
            last[0] = page
            mine = {m.get("id"): m for m in page.get("messages") or []}
            got = [mine.get(e) for e in secret_ids]
            if all(m and m.get("text") == text and not m.get("decryption") for m, text in zip(got, secrets_sent)):
                return got
            return None

        try:
            got = t.wait("read_messages to return the nio peer's two messages decrypted", decrypted, 90, interval=2)
        except Fail:
            page = last[0]
            seen = [{k: m.get(k) for k in ("id", "sender", "kind", "text", "decryption")}
                    for m in (page.get("messages") or [] if page else [])]
            leaked = [c[:24] + "…" for c in ciphertexts if any(c and c[:40] in (m.get("text") or "") for m in seen)]
            raise Fail(f"read_messages({secret}) never returned {secret_ids} with their plaintext within 90 s; it "
                       f"returned {seen}" + (f"; its text is the server's ciphertext {leaked}" if leaked else "")) from None
        page = last[0]
        texts = " ".join(m.get("text") or "" for m in page.get("messages") or [])
        if any(c and c[:40] in texts for c in ciphertexts):
            raise Fail("read_messages carries the server's ciphertext")
        bad = [m for m in page.get("messages") or [] if m.get("sender") == bob.user_id and m.get("decryption")]
        if bad:
            raise Fail(f"bob's messages the app can read come back marked {[m.get('decryption') for m in bad]}")
        return f"{[m['text'] for m in got]} for events {secret_ids}, as the nio peer wrote them; no ciphertext, " \
               f"no decryption mark (proxy rewrote {proxy.rewritten} events)"

    tool("read_messages, encrypted room", read_encrypted)

    def read_plain() -> str:
        page = tools.ok("read_messages", conversation=plain)
        texts = [m.get("text") for m in page.get("messages") or [] if m.get("sender") == bob.user_id]
        held = bodies_from(alice, plain, bob.user_id)
        if texts != held:
            raise Fail(f"read_messages({plain}) returns bob's {texts}; the server holds {held}")
        return f"bob's {texts}, as the server holds them"

    tool("read_messages, plain room", read_plain)

    # Searching.
    def people() -> str:
        term = f"Fthree {tag}"
        found = tools.ok("search_people", query=term)
        listed = sorted(p.get("person") for p in found.get("people") or [])
        held = sorted(r.get("user_id") for r in alice.call("POST", "/_matrix/client/v3/user_directory/search", {
            "search_term": term, "limit": 10}).get("results", []))
        if listed != held or not held:
            raise Fail(f"search_people({term!r}) found {found.brief()}; the server's user directory {held}")
        exact = tools.ok("search_people", query=carol.user_id)
        exact_ids = [p.get("person") for p in exact.get("people") or []]
        if carol.user_id not in exact_ids:
            raise Fail(f"search_people({carol.user_id}) found {exact_ids}")
        return f"{term!r}: {listed}, as the server's directory search; carol's ID finds her"

    tool("search_people", people)

    def rooms() -> str:
        term = f"Lobby {tag}"
        found = tools.ok("search_public_rooms", query=term)
        listed = sorted(r.get("id") for r in found.get("rooms") or [])
        held = sorted(r.get("room_id") for r in alice.call("POST", "/_matrix/client/v3/publicRooms", {
            "filter": {"generic_search_term": term}, "limit": 50}).get("chunk", []))
        if listed != held or held != [lobby]:
            raise Fail(f"search_public_rooms({term!r}) found {found.brief()}; the server's directory {held}")
        return f"{term!r}: {listed}, as the server's directory search"

    tool("search_public_rooms", rooms)

    # Read Only: every write refuses and the server shows no change.
    def read_only() -> str:
        second_invite = bob.create_room(f"F3 second invite {tag}", invite=[alice.user_id])
        t.wait("the app to see bob's second invitation", lambda: any(
            c.get("id") == second_invite for c in tools.ok("list_conversations")["conversations"] or []), 60, interval=2)

        def snapshot() -> Dict[str, Any]:
            return {"plain room": [e["event_id"] for e in events(bob, plain)],
                    "encrypted room": [e["event_id"] for e in events(bob, secret)],
                    "rooms with dave": rooms_shared(alice, dave), "dave's invitations": sorted(invites_of(dave)),
                    "second public room": alice.membership(lobby_two, alice.user_id),
                    "second invitation": alice.membership(second_invite, alice.user_id),
                    "plain room's name": room_name(bob, plain), "display name": display_name(alice)}

        before = snapshot()
        writes = write_tools(catalog)
        if not writes:
            raise Fail("the catalogue listed before the approval holds no tool whose readOnlyHint is false: no write "
                       f"could be tried ({sorted(tool.get('name') for tool in catalog)})")
        attempts = [(tool["name"], arguments) for tool in writes for arguments in write_attempts(
            tool, [plain, secret, lobby_two, second_invite], dave.user_id, f"F3 read only {tag}", "op_" + "A" * 22)]
        if fault == "readonly":
            # A write that got through, as the server sees one: alice's own session writes into the plain room.
            alice.send_text(plain, f"F3 read only got through {tag}")
            t.note("F3_FAULT=readonly: alice's API session wrote into the plain room during the Read Only calls")
        answers = [(name, tools.call(name, **arguments)) for name, arguments in attempts]
        t.note(f"Read Only: {len(attempts)} calls of the catalogue's {len(writes)} write tools "
               f"({', '.join(tool['name'] for tool in writes)})")
        listed = sorted(tool.get("name") for tool in client.list_tools())
        # Any write that got through has had time to reach the server once the operations it started settle.
        for _, answer in answers:
            if not answer.is_error and answer.get("operation"):
                try:
                    tools.settled("get_operation", 30, operation=answer["operation"])
                except Fail:
                    pass
        after = snapshot()
        accepted = [f"{name} answered {answer.brief(200)}" for name, answer in answers if not answer.is_error]
        changed = {k: ({"added": [x for x in after[k] if x not in before[k]],
                        "gone": [x for x in before[k] if x not in after[k]]} if isinstance(before[k], list)
                       else {"was": before[k], "now": after[k]}) for k in before if before[k] != after[k]}
        if accepted or changed:
            raise Fail(f"under Read Only {len(accepted)} write(s) were accepted: {accepted}; the server changed: "
                       f"{changed}")
        refusals = sorted({f"{name}: {answer.code or answer.text[:60]}" for name, answer in answers})
        return f"every write refused ({'; '.join(refusals)}); the server shows no change in {list(before)}" + (
            f"; tools listed under Read Only: {listed}" if listed is not None else "")

    if approve_scope == "Read Only":
        tool("Read Only", read_only)

    # Read and Send, raised in the client's own section of Settings › Agents.
    try:
        if approve_scope != "Read Only":
            raise StopIteration  # approved Read and Send already
        mcp_client.set_scope(t, app, "Read and Send", status="Can read")
        t.wait("list_accounts to read access read_and_send", lambda: (tools.ok("list_accounts")["accounts"] or [{}])[
            0].get("access") == "read_and_send", 30, interval=1)
        scope["access"] = "read_and_send"
        writes = True
    except StopIteration:
        writes = True
    except Fail as failure:
        failures.append(f"Read and Send: the scope could not be raised, so no write tool ran: {failure}")
        t.note(f"NOT RUN the write tools: {failure}")
        writes = False

    if writes:
        tool("list_accounts at Read and Send", accounts)
    # Sending.
    sent_handle: List[str] = []

    def send_plain() -> str:
        text = f"F3 plain send {secrets.token_hex(4)}"
        proxy.twice_marker = text.encode() if fault == "twice" else b""
        report = tools.settled("send_message", conversation=plain, markdown=text)
        sent_handle.append(report["operation"])
        event_id = (report.get("outcome") or {}).get("event_id")
        t.wait("the message on the server", lambda: text in bodies_from(bob, plain, alice.user_id), 60)
        # Room for a second copy to land before counting: the proxy's own repeat answered, then SETTLE_S quiet seconds
        # for one the app makes.
        t.wait("any copy the proxy made to be answered", lambda: not proxy.duplicated or all(
            d["status"] for d in proxy.duplicated), 30)
        copies = [e for e in settled_events(t, bob, plain, alice.user_id, set())
                  if e.get("content", {}).get("body") == text]
        if len(copies) != 1 or copies[0]["event_id"] != event_id:
            raise Fail(f"the server holds “{text}” {len(copies)} times ({[c['event_id'] for c in copies]}); the "
                       f"operation's outcome names {event_id}" + (f"; the proxy repeated {proxy.duplicated}"
                                                                   if proxy.duplicated else ""))
        again = tools.ok("get_operation", operation=report["operation"])
        if again.get("state") != "succeeded" or (again.get("outcome") or {}).get("event_id") != event_id:
            raise Fail(f"get_operation of the send answered {again.brief()}")
        return f"once on the server as {event_id}, which the outcome and get_operation name"

    if writes:
        tool("send_message, plain room", send_plain)

    def send_secret() -> str:
        text = f"F3 secret send {secrets.token_hex(4)}"
        before = {e.get("event_id") for e in events(bob, secret)}
        report = tools.settled("send_message", conversation=secret, markdown=text)
        event_id = (report.get("outcome") or {}).get("event_id")
        held = event(bob, secret, event_id) if event_id else None
        if not held or held.get("type") != "m.room.encrypted" or text.encode() in json.dumps(held).encode():
            raise Fail(f"the server holds {event_id} as {held and held.get('type')}, not encrypted")
        # Every new event from alice, not only the one the outcome names: a second copy in clear would pass otherwise.
        hers = settled_events(t, bob, secret, alice.user_id, before)
        if [e.get("event_id") for e in hers] != [event_id] or any(
                e.get("type") != "m.room.encrypted" or text in json.dumps(e) for e in hers):
            raise Fail(f"{SETTLE_S} s after the send the server holds {len(hers)} new event(s) from alice in the "
                       f"encrypted room: {[(e.get('event_id'), e.get('type')) for e in hers]}; only {event_id}, "
                       f"encrypted and without the text, may be there")

        def decrypted() -> bool:
            nio.call(peer, "sync_once", timeout_ms=0)
            return any(m.get("event_id") == event_id and m.get("body") == text for m in nio.bodies(secret))

        try:
            t.wait("the nio peer to decrypt the message", decrypted, 60, interval=1)
        except Fail:
            seen = [m for m in nio.bodies(secret) if m.get("event_id") == event_id]
            raise Fail(f"the nio peer could not decrypt {event_id}: {seen}") from None
        return f"on the server as m.room.encrypted {event_id}; the cross-signed nio peer decrypts “{text}”"

    if writes:
        tool("send_message, encrypted room", send_secret)

    # Messaging a new person.
    def new_person() -> str:
        first_text, second_text = (f"F3 to carol {i} {secrets.token_hex(3)}" for i in (1, 2))
        first = tools.settled("message_person", person=carol.user_id, markdown=first_text)
        outcome = first.get("outcome") or {}
        chat = outcome.get("conversation")
        chat_id = chat.get("id") if isinstance(chat, dict) else chat
        shared = t.wait("a room with carol on the server", lambda: rooms_shared(alice, carol), 30)
        invited = invites_of(carol)
        if outcome.get("chat") != "created" or shared != [chat_id] or chat_id not in invited \
                or not invited[chat_id].get("content", {}).get("is_direct"):
            raise Fail(f"message_person answered {first.brief()}; the server: rooms with carol {shared}, carol's "
                       f"invitations {list(invited)} (is_direct {[i.get('content', {}).get('is_direct') for i in invited.values()]})")
        second = tools.settled("message_person", person=carol.user_id, markdown=second_text)
        again = second.get("outcome") or {}
        again_id = again.get("conversation").get("id") if isinstance(again.get("conversation"), dict) else \
            again.get("conversation")
        ids = [outcome.get("event_id"), again.get("event_id")]
        held = [event(alice, chat_id, e) if e else None for e in ids]
        if again.get("chat") != "existing" or again_id != chat_id or rooms_shared(alice, carol) != [chat_id] \
                or not all(h and h.get("sender") == alice.user_id for h in held):
            raise Fail(f"the second message_person answered {second.brief()}; the server: rooms with carol "
                       f"{rooms_shared(alice, carol)}, events {[(h or {}).get('type') for h in held]}")
        # A new chat is encrypted from its first message (MessagePersonToolTests): both events m.room.encrypted, with
        # no body and neither text anywhere in them.
        clear = [(h or {}).get("event_id") for h in held if (h or {}).get("type") != "m.room.encrypted"
                 or "body" in (h or {}).get("content", {}) or first_text in json.dumps(h) or second_text in json.dumps(h)]
        if clear:
            raise Fail(f"message_person's messages to carol are not both encrypted: {[(h or {}).get('type') for h in held]}"
                       f"; in clear or with a body: {clear}")
        return f"created {chat_id} (one invitation to carol, is_direct), then reused it; both messages " \
               f"{ids} are in it on the server as m.room.encrypted, neither text in clear"

    if writes:
        tool("message_person", new_person)

    # Joining, invitations, renaming, the display name.
    def join() -> str:
        report = tools.settled("join_conversation", conversation=lobby)
        held = alice.membership(lobby, alice.user_id)
        if held != "join":
            raise Fail(f"join_conversation answered {report.brief()}; the server's membership is {held}")
        return f"the server shows alice joined {lobby} ({(report.get('outcome') or {}).get('membership')})"

    if writes:
        tool("join_conversation", join)

    invite_room = bob.create_room(f"F3 invite {tag}", invite=[alice.user_id]) if writes else ""

    def respond() -> str:
        t.wait("list_conversations to show bob's invitation", lambda: any(
            c.get("id") == invite_room and c.get("membership") == "invited"
            for c in tools.ok("list_conversations")["conversations"] or []), 60, interval=2)
        report = tools.settled("respond_to_invite", conversation=invite_room, response="accept")
        held = alice.membership(invite_room, alice.user_id)
        if held != "join":
            raise Fail(f"respond_to_invite answered {report.brief()}; the server's membership is {held}")
        return f"accepted; the server shows alice joined {invite_room}"

    if writes:
        tool("respond_to_invite", respond)

    def rename() -> str:
        name = f"F3 renamed {secrets.token_hex(3)}"
        report = tools.settled("rename_conversation", conversation=plain, name=name)
        event_id = (report.get("outcome") or {}).get("event_id")
        held = event(bob, plain, event_id) if event_id else None
        if room_name(bob, plain) != name or not held or held.get("type") != "m.room.name":
            raise Fail(f"rename_conversation answered {report.brief()}; the server's name is {room_name(bob, plain)!r}")
        return f"the server's m.room.name is {name!r}, event {event_id}"

    if writes:
        tool("rename_conversation", rename)

    def name_myself() -> str:
        name = f"Alice F3 {secrets.token_hex(3)}"
        report = tools.settled("set_display_name", display_name=name)
        if display_name(alice) != name:
            raise Fail(f"set_display_name answered {report.brief()}; the server's profile says {display_name(alice)!r}")
        mine = tools.ok("get_my_profile")
        return f"the server's profile says {name!r}; get_my_profile reads {mine.get('display_name')!r}"

    if writes:
        tool("set_display_name", name_myself)

    # The operation tools, on a send queued while the server is out of reach.
    def operations() -> str:
        text = f"F3 withdrawn {secrets.token_hex(4)}"
        proxy.down()
        try:
            started = tools.ok("send_message", conversation=plain, markdown=text, wait_seconds=0)
            handle = started.get("operation")
            if started.get("state") not in ("queued", "running", "waiting") or not handle:
                raise Fail(f"send_message with the server out of reach answered {started.brief()}")
            report = tools.ok("get_operation", operation=handle)
            if report.get("state") not in ("queued", "running", "waiting"):
                raise Fail(f"get_operation of the queued send answered {report.brief()}")
            cancelled = tools.ok("cancel_operation", operation=handle)
            after = tools.ok("get_operation", operation=handle)
            problem = ""
            if cancelled.get("state") != "cancelled" or after.get("state") != "cancelled":
                # Whether the cancel only lands later: get_operation read again for a while, the server still cut off.
                seen = [after.get("state")]
                try:
                    t.wait("get_operation to report the send cancelled", lambda: seen.append(
                        tools.ok("get_operation", operation=handle).get("state")) or seen[-1] == "cancelled", 20, 1.0)
                except Fail:
                    pass
                problem = (f"cancel_operation answered {cancelled.brief()}, then get_operation {after.brief()}; read "
                           f"again over 20 s with the server cut off: {seen}")
        finally:
            proxy.up()
        later = f"F3 after the cut {secrets.token_hex(4)}"
        tools.settled("send_message", conversation=plain, markdown=later)
        t.wait("the next send on the server", lambda: later in bodies_from(bob, plain, alice.user_id), 90)
        final = tools.ok("get_operation", operation=handle)
        reached = text in bodies_from(bob, plain, alice.user_id)
        if problem or reached:
            raise Fail(f"{problem or 'the cancel answered cancelled'}; after the server came back and a later send "
                       f"arrived, the withdrawn send {'REACHED' if reached else 'did not reach'} the server and "
                       f"get_operation reads {final.brief()}")
        return f"queued ({started.get('state')}, waiting {started.get('waiting')}), reported {report.get('state')}, " \
               f"withdrawn (cancelled); after the server came back a later send arrived and the withdrawn one never did"

    if writes:
        tool("get_operation and cancel_operation", operations)

    t.note(f"{len(tools.calls)} tool calls; the proxy rewrote {proxy.rewritten} events and repeated "
           f"{len(proxy.duplicated)} send(s)")
    stand_in = getattr(mcp_client, "restored", lambda _: False)(t)
    if failures:
        raise Fail(f"{len(failures)} of the checks failed" + (" (on the runner's stand-in agent job)" if stand_in else "")
                   + ": " + " | ".join(failures))
    getattr(mcp_client, "not_the_record", lambda _: None)(t)
