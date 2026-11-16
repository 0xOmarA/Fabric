"""Row F4 of docs/ACCEPTANCE.md: new messages, mentions and invitations reach a connected MCP client, and the long-poll
tool `wait_for_events` gives the same to a client that cannot take pushed events.

The client is the MCP Python SDK running the test copy's bundled helper (`mcp_client.py`, written for rows F1 and F2);
the other person is bob on a matrix-nio device (Tests/Peers/nio), who sends the messages, the mention and the
encrypted message, and invites the account. Everything the row claims is checked against what the homeserver holds
(its client-server API as alice and bob), never against Fabric's own code.

Phases, each with its own evidence lines:
  1. app open: an unapproved client is refused and given no event; after approval, bob's message, his mention, his
     invitation and his encrypted message reach the client pushed (a `resources/updated` for the account's events
     resource, then a read of it) as the right kind, once, in the room's order, with the server's room, sender and event
     id, and the encrypted one with its decrypted text;
  2. long-poll: a wait returns when bob sends and not before; a wait with nothing to say ends at its timeout with no
     events; a call with a cursor returns exactly what came after it;
  3. reconnect: the client disconnects, bob sends twice, a new connection passes the old cursor and gets exactly those
     two, then nothing;
  4. app quit, only the agent running (launchd's job holds the account store): phases 1 to 3 again;
  5. messages missing: the account's link to the server is held (a proxy the account signed in through) while bob sends
     more messages than one sync carries; the client is told `messages_missing` for that room and recovers every one of
     them by reading (`read_messages`);
  6. another account: carol is signed in after the approval, so the grant does not cover her; her room's events never
     reach the client.
In phases 1 and 4 a live-events connection of the same client (the helper with `--claude-channel`) declares the
`claude/channel` capability and is pushed nothing: design 8.7 and 4.2 push only once the person turns "Push events into
Claude Code sessions" on, an option Settings offers only for Claude Code (this client is the Python SDK), and never push
a message in a group room, which both of bob's messages here are.

To see the row fail on purpose, run it with F4_BREAK set (scripts/acceptance.sh passes the environment through):
  F4_BREAK=duplicate  the row's record of what the client was given counts one delivery twice: "once" must fail;
  F4_BREAK=lost       the reconnecting client starts from now instead of its cursor: "nothing lost" must fail;
  F4_BREAK=scope      the row treats bob's plain room as outside the client's scope: "never another room" must fail;
  F4_BREAK=channel    the row counts the live-events connection's other notices as channel pushes: "pushed nothing"
                      must fail.
"""

from __future__ import annotations

import json
import os
import secrets
import socket
import threading
import time
import urllib.parse
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row
from rows_d1_d2 import NioHost, NioPeer

BREAK = os.environ.get("F4_BREAK", "")
# More messages than one sync of the account carries (SyncFilterLimits.liveCount is 20), so the next sync after the
# held link is limited and the app places a gap.
BURST = 26
# The proxy's port: past the row's servers (kit's Server takes port_base + 0, 1, ...).
PROXY_OFFSET = 9
# How long the row waits for a push once the long-poll already has the events it should announce.
PUSH_WAIT = 8


# MARK: The account's link to the server, which the row can hold


class HeldLink:
    """A TCP proxy from 127.0.0.1:`port` to the row's tuwunel. While held, it reads nothing from either side, so the
    account's sync answers wait in the proxy and the server collects what is sent meanwhile. Stopped with the row (it
    adds itself to the row's watches)."""

    def __init__(self, t: Row, upstream: int, port: int):
        self.t, self.upstream, self.port = t, upstream, port
        self.url = f"http://127.0.0.1:{port}"
        self.flowing = threading.Event()
        self.flowing.set()
        self.closed = False
        self.sockets: List[socket.socket] = []
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(("127.0.0.1", port))
        self.listener.listen(64)
        threading.Thread(target=self._accept, daemon=True).start()
        t.watches.append(self)

    def _accept(self) -> None:
        while not self.closed:
            try:
                client, _ = self.listener.accept()
            except OSError:
                return
            try:
                server = socket.create_connection(("127.0.0.1", self.upstream), timeout=10)
                server.settimeout(None)
            except OSError:
                client.close()
                continue
            self.sockets += [client, server]
            threading.Thread(target=self._pipe, args=(client, server), daemon=True).start()
            threading.Thread(target=self._pipe, args=(server, client), daemon=True).start()

    def _pipe(self, source: socket.socket, target: socket.socket) -> None:
        try:
            while True:
                self.flowing.wait()
                data = source.recv(65536)
                if not data:
                    break
                self.flowing.wait()
                target.sendall(data)
        except OSError:
            pass
        finally:
            for end in (source, target):
                try:
                    end.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def hold(self) -> None:
        self.flowing.clear()

    def release(self) -> None:
        self.flowing.set()

    def stop(self) -> None:
        self.closed = True
        self.flowing.set()
        for end in [self.listener] + self.sockets:
            try:
                end.close()
            except OSError:
                pass


class ProxiedServer:
    """What `steps.sign_in` needs of a server: the address the app is given."""

    def __init__(self, url: str):
        self.url = url


# MARK: The client's answers


def structured(answer: Any) -> Dict[str, Any]:
    """The structured result of a tool call (mcp_client answers {"is_error", "structured", "content", "meta"}; a raw
    connection's answer is the JSON-RPC result)."""
    if isinstance(answer, dict):
        for key in ("structured", "structuredContent", "structured_content"):
            if isinstance(answer.get(key), dict):
                return answer[key]
        if isinstance(answer.get("result"), dict):
            return structured(answer["result"])
        content = answer.get("content")
        if isinstance(content, list) and content and isinstance(content[0], dict) and "text" in content[0]:
            try:
                parsed = json.loads(content[0]["text"])
                if isinstance(parsed, dict):
                    return parsed
            except (TypeError, ValueError):
                pass
        return answer
    for attribute in ("structuredContent", "structured_content"):
        value = getattr(answer, attribute, None)
        if isinstance(value, dict):
            return value
    raise Fail(f"the client's answer has no structured result: {answer!r:.300}")


def refused(answer: Any) -> str:
    """The error text of a tool answer that is an error, or ""."""
    if isinstance(answer, dict):
        error = answer.get("is_error") or answer.get("isError")
        if error:
            content = answer.get("content") or []
            text = " ".join(c.get("text", "") for c in content if isinstance(c, dict))
            return text or json.dumps(answer)[:300]
        if "error" in answer and answer["error"]:
            return json.dumps(answer["error"])[:300]
    if getattr(answer, "isError", False):
        return " ".join(getattr(c, "text", "") for c in getattr(answer, "content", []) or [])
    return ""


def call(client: Any, name: str, arguments: Dict[str, Any]) -> Dict[str, Any]:
    answer = client.call(name, arguments)
    error = refused(answer)
    if error:
        raise Fail(f"{name} {json.dumps(arguments)[:200]} was refused: {error[:400]}")
    return structured(answer)


class RawPush:
    """A second connection of the same client program, spoken in raw JSON-RPC lines through the SDK peer's raw mode
    (mcp_peer.py `raw`), because the SDK peer has no subscribe command: a 2025-11-25 `initialize`, then
    `resources/subscribe` to the URIs the row watches. The server writes its pushes on this connection between
    answers; `probe` sends a `ping` and keeps every notification read before the ping's answer. `arguments`
    ["--claude-channel"] starts the helper in its live-events mode (the Claude Code channel)."""

    def __init__(self, t: Row, client: Any, helper: str, label: str, arguments: Optional[List[str]] = None):
        self.t, self.client, self.label = t, client, label
        self.next = 0
        self.notes: List[Dict[str, Any]] = []
        client.command("raw", {"action": "start", "command": helper, "args": list(arguments or [])})
        answer = self.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                             "clientInfo": {"name": "f4-push", "version": "1.0"}})
        self.handshake = answer.get("result", {})
        self.line({"jsonrpc": "2.0", "method": "notifications/initialized"}, 0)

    def line(self, message: Dict[str, Any], answers: int) -> List[Dict[str, Any]]:
        got = self.client.command("raw", {"action": "line", "text": json.dumps(message), "answers": answers},
                                  timeout=120)
        self.notes += got.get("notifications", [])
        return got.get("answers", [])

    def request(self, method: str, params: Dict[str, Any]) -> Dict[str, Any]:
        self.next += 1
        answers = self.line({"jsonrpc": "2.0", "id": self.next, "method": method, "params": params}, 1)
        answer = answers[0] if answers else {}
        if "error" in answer:
            raise Fail(f"{self.label}: {method} was refused: {json.dumps(answer['error'])[:300]}")
        return answer

    def probe(self) -> List[Dict[str, Any]]:
        """Every notification this connection was sent so far, after one ping."""
        self.request("ping", {})
        return list(self.notes)

    def updated(self, part: str) -> List[str]:
        return [n.get("params", {}).get("uri", "") for n in self.notes
                if n.get("method") == "notifications/resources/updated" and part in n.get("params", {}).get("uri", "")]

    def read(self, uri: str) -> Dict[str, Any]:
        answer = self.request("resources/read", {"uri": uri})
        return answer.get("result", {})

    def end(self) -> None:
        try:
            self.client.command("raw", {"action": "end"}, timeout=30)
        except Fail:
            pass


def events_uri(account: str, cursor: Optional[str] = None) -> str:
    uri = f"fabric://account/{urllib.parse.quote(account, safe='')}/events"
    return uri + (f"?after={urllib.parse.quote(cursor, safe='')}" if cursor else "")


# MARK: What the client was given


class Feed:
    """Every event one client was given, in the order it was given them, and the newest cursor."""

    def __init__(self, t: Row, client: Any, account: str, cursor: str, label: str):
        self.t, self.client, self.account, self.cursor, self.label = t, client, account, cursor, label
        self.events: List[Dict[str, Any]] = []
        self.answers = 0

    def take(self, answer: Dict[str, Any]) -> List[Dict[str, Any]]:
        got = list(answer.get("events", []))
        if BREAK == "duplicate" and got and not any(e.get("_f4_doubled") for e in self.events):
            got.append(dict(got[-1], _f4_doubled=True))
        self.events.extend(got)
        self.cursor = answer.get("cursor", self.cursor)
        self.answers += 1
        return got

    def wait(self, timeout: int, **filters: Any) -> Tuple[Dict[str, Any], float]:
        """One `wait_for_events` after the newest cursor; the answer and the seconds it took."""
        started = time.monotonic()
        answer = call(self.client, "wait_for_events", dict(after=self.cursor, timeout_seconds=timeout, **filters))
        took = time.monotonic() - started
        self.take(answer)
        return answer, took

    def read(self, push: "RawPush") -> Dict[str, Any]:
        """One read of the account's events resource after the newest cursor, on the pushed connection."""
        answer = resource_json(push.read(events_uri(self.account, self.cursor)))
        self.take(answer)
        return answer

    def until(self, what: str, done: Callable[[List[Dict[str, Any]]], bool], timeout: float) -> None:
        """Long-polls until `done(events)` holds."""
        deadline = time.monotonic() + timeout
        while not done(self.events):
            left = deadline - time.monotonic()
            if left <= 0:
                raise Fail(f"{what} did not happen within {timeout:g} s on {self.label}; it was given "
                           f"{describe(self.events)}")
            self.wait(int(min(max(left, 1), 30)))


def resource_json(contents: Any) -> Dict[str, Any]:
    """The JSON object of a resource read (its first text content)."""
    items = contents
    if isinstance(contents, dict):
        items = contents.get("contents", [contents])
    elif hasattr(contents, "contents"):
        items = contents.contents
    for item in items or []:
        text = item.get("text") if isinstance(item, dict) else getattr(item, "text", None)
        if text:
            return json.loads(text)
    raise Fail(f"the events resource answered no text: {contents!r:.300}")


def ident(value: Any) -> str:
    return value.get("id", "") if isinstance(value, dict) else (value or "")


def event_id(event: Dict[str, Any]) -> str:
    return event.get("event_id") or ident(event.get("message", {}).get("event_id"))


def describe(events: List[Dict[str, Any]]) -> str:
    if not events:
        return "no events"
    return "; ".join(f"{e.get('kind')} {ident(e.get('conversation'))[:14]} {event_id(e)[:14]} {e.get('revision')}"
                     for e in events[-12:]) + (f" (and {len(events) - 12} earlier)" if len(events) > 12 else "")


def of(events: List[Dict[str, Any]], eid: str) -> List[Dict[str, Any]]:
    return [e for e in events if event_id(e) == eid]


def text_of(event: Dict[str, Any]) -> str:
    return (event.get("message") or {}).get("text_preview") or ""


# MARK: What the server holds


def held(user: matrix.User, room: str, eid: str) -> Optional[Dict[str, Any]]:
    """The event `eid` of `room` as the server gives it to `user`, or None."""
    try:
        return user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/event/{matrix.quote(eid)}")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def server_order(user: matrix.User, room: str, eids: List[str]) -> List[str]:
    """`eids` in the order the server's timeline of `room` holds them."""
    timeline = [e.get("event_id") for e in reversed(user.messages(room, 100))]
    return [e for e in timeline if e in eids]


def send_mention(peer: NioPeer, room: str, target: matrix.User, text: str) -> str:
    """bob mentions `target` the way a client does: the Matrix ID in the body and `m.mentions`."""
    content = {"msgtype": "m.text", "body": f"{target.user_id} {text}", "m.mentions": {"user_ids": [target.user_id]}}
    return peer.call("send_event", room=room, type="m.room.message", content=content)["event_id"]


# MARK: The checks


class Sent:
    """What bob did in one round: each item is (kind, room, event_id or "", text)."""

    def __init__(self) -> None:
        self.items: List[Tuple[str, str, str, str]] = []

    def add(self, kind: str, room: str, eid: str, text: str = "") -> None:
        self.items.append((kind, room, eid, text))


def round_of_events(t: Row, peer: NioPeer, bob: matrix.User, alice: matrix.User, rooms: Dict[str, str],
                    tag: str) -> Sent:
    """bob's message, mention, invitation and encrypted message, each confirmed on the server."""
    sent = Sent()
    words = f"plain {tag} {secrets.token_hex(3)}"
    sent.add("message", rooms["plain"], peer.call("send_text", room=rooms["plain"], body=words)["event_id"], words)
    words = f"look here {tag} {secrets.token_hex(3)}"
    sent.add("mention", rooms["plain"], send_mention(peer, rooms["plain"], alice, words), words)
    invited = peer.call("create_room", name=f"F4 invite {tag}", invite=[alice.user_id])["room_id"]
    t.wait(f"the server to hold alice's invitation to {invited}", lambda: bob.membership(invited, alice.user_id) == "invite",
           30)
    sent.add("invite", invited, "")
    words = f"secret {tag} {secrets.token_hex(3)}"
    sent.add("message", rooms["secret"], peer.call("send_text", room=rooms["secret"], body=words)["event_id"], words)
    encrypted = held(bob, rooms["secret"], sent.items[-1][2])
    t.check(encrypted is not None and encrypted.get("type") == "m.room.encrypted" and words not in json.dumps(encrypted),
            f"the server holds bob's message in the encrypted room as m.room.encrypted, without its text "
            f"({sent.items[-1][2]})")
    for kind, room, eid, _ in sent.items:
        if eid:
            t.check(held(alice, room, eid) is not None and held(alice, room, eid).get("sender") == bob.user_id,
                    f"the server holds {eid} from {bob.user_id} in {room}")
    return sent


def arrived(sent: Sent) -> Callable[[List[Dict[str, Any]]], bool]:
    """Whether every item of `sent` is among `events` (the encrypted message with its text)."""

    def done(events: List[Dict[str, Any]]) -> bool:
        for kind, room, eid, text in sent.items:
            if kind == "invite":
                if not any(e.get("kind") == "invite" and ident(e.get("conversation")) == room for e in events):
                    return False
            elif not any(text and text in text_of(e) for e in of(events, eid)):
                return False
        return True

    return done


def check_round(t: Row, feed: Feed, sent: Sent, bob: matrix.User, alice: matrix.User, rooms: Dict[str, str],
                start: int, how: str) -> None:
    """Every item of `sent` reached the feed (from event `start` on) as the right kind, once, in its room's order,
    with the server's room and sender; the encrypted message with its decrypted text."""
    given = feed.events[start:]
    lines = []
    for kind, room, eid, text in sent.items:
        if kind == "invite":
            mine = [e for e in given if e.get("kind") == "invite" and ident(e.get("conversation")) == room]
            t.check(len(mine) == 1, f"{how}: the invitation to {room} arrived once as kind invite "
                                    f"(given {len(mine)}: {describe(mine)})")
            invite = mine[0]
            t.check(ident(invite.get("sender")) == bob.user_id and invite.get("inviter") in (bob.user_id, None)
                    and invite.get("account") == alice.user_id,
                    f"{how}: the invitation names the server's inviter {bob.user_id} on account {alice.user_id} "
                    f"(sender {ident(invite.get('sender'))}, inviter {invite.get('inviter')})")
            lines.append(f"invite {room}")
            continue
        mine = of(given, eid)
        revisions = [e.get("revision") for e in mine]
        t.check(len(revisions) == len(set(revisions)) and len(mine) >= 1,
                f"{how}: {eid} arrived once per revision ({revisions})")
        kinds = {e.get("kind") for e in mine}
        t.check(kinds == {kind}, f"{how}: {eid} arrived as kind {kind} only (given {sorted(kinds)})")
        for event in mine:
            t.check(ident(event.get("conversation")) == room and ident(event.get("sender")) == bob.user_id
                    and event.get("account") == alice.user_id,
                    f"{how}: {eid} names the server's room {room} and sender {bob.user_id} "
                    f"(given {ident(event.get('conversation'))}, {ident(event.get('sender'))})")
        readable = [e for e in mine if text in text_of(e)]
        t.check(len(readable) == 1, f"{how}: {eid} carries bob's text in exactly one delivery "
                                    f"({[e.get('revision') for e in readable]})")
        lines.append(f"{kind} {eid[:12]} {'/'.join(revisions)}")
    for room in {r for k, r, e, _ in sent.items if e}:
        expected = server_order(alice, room, [e for k, r, e, _ in sent.items if r == room and e])
        given_order = []
        for event in given:
            eid = event_id(event)
            if eid in expected and eid not in given_order:
                given_order.append(eid)
        t.check(given_order == expected, f"{how}: the events of {room} came in the server's order {expected}")
    t.note(f"{how}: given {', '.join(lines)}")


def check_scope(t: Row, feed: Feed, alice: matrix.User, outside: List[str], how: str) -> None:
    """No event the client was given is of another account or of a room outside its scope."""
    stray = [e for e in feed.events if e.get("account") != alice.user_id or ident(e.get("conversation")) in outside]
    t.check(not stray, f"{how}: every one of the {len(feed.events)} events given is alice's and of a room the grant "
                       f"covers (outside: {outside}; stray: {describe(stray)})")


def check_once(t: Row, feed: Feed, how: str) -> None:
    """No delivery repeats: each (event, revision), and each invitation, is given once over the whole run."""
    keys = []
    for e in feed.events:
        keys.append((e.get("kind"), event_id(e) or ident(e.get("conversation")), e.get("revision")))
    repeated = sorted({k for k in keys if keys.count(k) > 1})
    t.check(not repeated, f"{how}: none of the {len(keys)} deliveries repeats (repeated: {repeated})")


def blocking_wait(t: Row, feed: Feed, peer: NioPeer, room: str, tag: str, how: str) -> None:
    """A wait returns when bob sends, and not before; a wait with nothing to say ends at its timeout with nothing."""
    quiet, took = feed.wait(4)
    t.check(quiet.get("outcome") == "timeout" and not quiet.get("events") and took >= 3.5,
            f"{how}: a 4 s wait with nothing new ended at its timeout after {took:.1f} s with no events "
            f"(outcome {quiet.get('outcome')}, applied {quiet.get('applied_timeout_seconds')} s)")
    box: Dict[str, Any] = {}

    def waiting() -> None:
        try:
            box["answer"], box["took"] = feed.wait(60, conversations=[room])
        except Exception as error:  # noqa: BLE001 - the main thread reports it
            box["error"] = error
        box["ended"] = time.monotonic()

    started = time.monotonic()
    worker = threading.Thread(target=waiting, daemon=True)
    worker.start()
    worker.join(5)
    t.check(worker.is_alive(), f"{how}: a 60 s wait with nothing new was still waiting after 5 s")
    words = f"wake {tag} {secrets.token_hex(3)}"
    sent_at = time.monotonic()
    eid = peer.call("send_text", room=room, body=words)["event_id"]
    worker.join(90)
    if "error" in box:
        raise box["error"]
    t.check("answer" in box, f"{how}: the waiting call answered within 90 s of bob's message")
    answer = box["answer"]
    t.check(box["ended"] > sent_at and [event_id(e) for e in answer.get("events", [])] == [eid]
            and text_of(answer["events"][0]).find(words) >= 0,
            f"{how}: the waiting call returned {box['ended'] - sent_at:.1f} s after bob sent (it waited "
            f"{box['ended'] - started:.1f} s), with exactly his message {eid}")


# MARK: The row


@row("F4", "New messages, mentions and invitations reach a connected client; the long-poll tool", unlocked=True)
def f4(t: Row) -> None:
    import mcp_client  # written for rows F1 and F2; imported here so the runner lists rows without it

    problems: List[str] = []
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    link = HeldLink(t, server.port, t.instance.port_base + PROXY_OFFSET)
    app = t.launch()
    device = steps.sign_in(t, app, ProxiedServer(link.url), alice)
    t.wait("the app's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    settle_agent(t, app, mcp_client)

    nio = NioHost(t)
    peer = nio.open(bob, "bob's nio")
    rooms = {"plain": bob.create_room("F4 plain", invite=[alice.user_id]),
             "secret": peer.call("create_room", name="F4 secret", encrypted=True, invite=[alice.user_id])["room_id"]}
    for room in rooms.values():
        alice.join(room)
    peer.sync()
    steps.wait_shows_anywhere(t, app, "F4 plain", 60)
    steps.wait_shows_anywhere(t, app, "F4 secret", 60)

    # 1. An unapproved client is given nothing; then it is approved and bob's events reach it, pushed and long-polled.
    client = mcp_client.connect(t, app, label="f4-sdk")
    client.initialize()
    early = f"before approval {secrets.token_hex(3)}"
    early_id = peer.call("send_text", room=rooms["plain"], body=early)["event_id"]
    unapproved = client.call("wait_for_events", {"timeout_seconds": 0})
    t.check(bool(mcp_client.request_code(unapproved)),
            f"an unapproved client's wait_for_events was refused client_not_approved, request "
            f"{mcp_client.request_code(unapproved)}")
    t.check(early_id not in json.dumps(unapproved) and early not in json.dumps(unapproved),
            "the refusal carries none of bob's message")
    mcp_client.approve(t, app, client, "Read Only", code=mcp_client.request_code(unapproved))
    start = call(client, "wait_for_events", {"timeout_seconds": 0})
    t.check(not start.get("events") and bool(start.get("cursor")),
            f"the approved client's first wait (timeout 0, no cursor) answered a cursor and no events "
            f"(outcome {start.get('outcome')})")
    feed = Feed(t, client, alice.user_id, start["cursor"], "the approved client")
    pusher = mcp_client.connect(t, app, label="f4-push")
    push = RawPush(t, pusher, str(mcp_client.helper(t)), "the pushed connection")
    push.request("resources/subscribe", {"uri": events_uri(alice.user_id)})
    for room in rooms.values():
        push.request("resources/subscribe", {"uri": conversation_uri(alice.user_id, room)})
    channel = RawPush(t, mcp_client.connect(t, app, label="f4-channel"), str(mcp_client.helper(t)),
                      "the live-events connection", ["--claude-channel"])
    t.note(f"the live-events connection declared {json.dumps(channel.handshake.get('capabilities', {}).get('experimental', {}))}")
    t.check(not of(feed.events, early_id), f"the message bob sent before the approval ({early_id}) was not given")

    sent = round_of_events(t, peer, bob, alice, rooms, "open")
    pushed(t, feed, push, sent, bob, alice, rooms, "app open", problems)
    check_channel(t, channel, sent, "app open", problems)

    # 2. Long-poll with the app open.
    blocking_wait(t, feed, peer, rooms["plain"], "open", "app open, long-poll")

    # 3. Disconnect, bob sends twice, reconnect with the cursor.
    reconnect(t, mcp_client, app, feed, peer, rooms["plain"], "app open")

    # 4. The app quits; the agent alone serves.
    app_pid = app.pid
    app.quit()
    agent_pid = t.agent_pid()
    t.check(agent_pid is not None and agent_pid != app_pid and kit.running(agent_pid),
            f"after Quit, launchd's job {t.instance.label} still runs the agent (pid {agent_pid})")
    t.wait("the agent to hold the account store alone", lambda: set(t.store_writers()) == {agent_pid}, 60)
    t.note(f"the account store is open for writing only by the agent, pid {agent_pid}")
    sent = round_of_events(t, peer, bob, alice, rooms, "quit")
    pushed(t, feed, push, sent, bob, alice, rooms, "app quit", problems)
    check_channel(t, channel, sent, "app quit", problems)
    blocking_wait(t, feed, peer, rooms["plain"], "quit", "app quit, long-poll")
    reconnect(t, mcp_client, None, feed, peer, rooms["plain"], "app quit")

    # 5. Messages missing: the link is held while bob sends more than one sync carries.
    missing(t, feed, link, bob, alice, rooms["plain"])

    # 6. Another account's events never reach the client. An account that cannot be added fails the leg, and the
    # checks of the whole run still run.
    try:
        outside = other_account(t, feed, carol, bob, alice)
    except Fail as failure:
        problems.append(f"another account: {failure}")
        outside = []
    if BREAK == "scope":
        outside.append(rooms["plain"])
    check_scope(t, feed, alice, outside, "over the whole run")
    check_once(t, feed, "over the whole run")
    push.end()
    channel.end()
    if problems:
        raise Fail("every long-poll check held, but: " + " | ".join(problems))
    mcp_client.not_the_record(t)


def settle_agent(t: Row, app: kit.App, mcp_client: Any) -> None:
    """Waits for the app's agent registration to settle. On a loaded Mac it can end "notRunning(noLiveAgent)" while
    launchd runs the job anyway (f1-f2.md entry 2, known and for awareness): then the row notes it and goes on once
    launchd runs the job with the copy's Mach service, which is what a client needs."""
    try:
        t.note(f"the app's agent registration settled: {mcp_client.agent_settled(t, app)}")
    except Fail as failure:
        t.note(f"the app's agent registration did not settle (f1-f2.md entry 2): {str(failure)[:240]}")
        state = t.wait("launchd to run the agent job with its Mach service",
                       lambda: (lambda s: s if s["has_service"] and s["pid"].isdigit() else None)(
                           mcp_client.agent_service(t)), 90, interval=1)
        t.note(f"launchd runs {t.instance.label} with {state['service']} (pid {state['pid']}); the row goes on")


def conversation_uri(account: str, room: str) -> str:
    return f"fabric://account/{urllib.parse.quote(account, safe='')}/conversation/{urllib.parse.quote(room, safe='')}"


def pushed(t: Row, feed: Feed, push: RawPush, sent: Sent, bob: matrix.User, alice: matrix.User,
           rooms: Dict[str, str], how: str, problems: List[str]) -> None:
    """bob's round reaches the client on the long-poll, and pushed: once the long-poll has it, the pushed connection
    has been sent a `resources/updated` of the account's events resource (one brief wait, since the events exist by
    then), and a read of that resource from the round's starting cursor gives the same round. A missing push is kept
    in `problems` as "no push arrived" and the row goes on."""
    first, start_cursor = len(feed.events), feed.cursor
    seen = len(push.updated("/events"))
    before = len(push.updated(""))
    feed.until(f"bob's message, mention, invitation and encrypted message on the long-poll ({how})", arrived(sent), 120)
    check_round(t, feed, sent, bob, alice, rooms, first, f"{how}, long-poll")
    try:
        t.wait(f"a resources/updated of the events resource on {push.label} ({how})",
               lambda: push.probe() is not None and len(push.updated("/events")) > seen, PUSH_WAIT, interval=1)
    except Fail:
        others = sorted(set(push.updated("")[before:]))
        problems.append(f"{how}: no push arrived: the pushed connection, subscribed to the events resource, was sent no "
                        f"resources/updated for it (only {others or 'nothing'})")
        t.note(f"{how}: NO PUSH ARRIVED for the events resource within {PUSH_WAIT} s of the long-poll having the "
               f"round; update notices meanwhile: {others or 'none'}")
        return
    mirror = Feed(t, None, feed.account, start_cursor, push.label)
    for _ in range(5):
        mirror.read(push)
        if arrived(sent)(mirror.events):
            break
    check_round(t, mirror, sent, bob, alice, rooms, 0, f"{how}, pushed")
    check_once(t, mirror, f"{how}, pushed")


def check_channel(t: Row, channel: RawPush, sent: Sent, how: str, problems: List[str]) -> None:
    """The live-events connection (`--claude-channel`) declared the `claude/channel` capability and is pushed nothing
    for bob's round (design 8.7, 4.2): this client never turned "Push events into Claude Code sessions" on, an option
    Settings offers only for Claude Code, and bob's two messages are in group rooms (one of them encrypted), which are
    never pushed. Read after the long-poll and the pushed connection have the whole round, when a push of it would
    already have been written (the agent writes a channel push before the same event's resource updates); a ping on the
    connection collects what it was sent."""
    declared = channel.handshake.get("capabilities", {}).get("experimental", {})
    t.check("claude/channel" in declared, f"{how}: the live-events connection declared claude/channel ({json.dumps(declared)})")
    notes = channel.probe()
    method = (lambda n: n.get("method") != "notifications/claude/channel") if BREAK == "channel" else \
        (lambda n: n.get("method") == "notifications/claude/channel")
    lines = [n for n in notes if method(n)]
    events = [eid or room for kind, room, eid, _ in sent.items]
    if lines:
        problems.append(f"{how}, live-events connection: pushed {len(lines)} notifications/claude/channel for a client "
                        f"that never turned pushes on: {json.dumps(lines)[:300]}")
        t.note(f"{how}: LIVE-EVENTS ROUTE pushed {len(lines)} line(s) although pushes are off")
    else:
        t.note(f"{how}: the live-events connection was pushed nothing for bob's {len(events)} events (pushes off, "
               f"group rooms); its notices meanwhile: {sorted({n.get('method') for n in notes}) or 'none'}")


def reconnect(t: Row, mcp_client: Any, app: Optional[kit.App], feed: Feed, peer: NioPeer, room: str, how: str) -> None:
    """The client disconnects; bob sends twice; a new connection with the old cursor gets exactly those two, then
    nothing more."""
    kept = feed.cursor
    feed.client.close()
    words = [f"while away {how} {secrets.token_hex(3)}" for _ in range(2)]
    eids = [peer.call("send_text", room=room, body=w)["event_id"] for w in words]
    client = mcp_client.connect(t, app)
    client.initialize()
    feed.client = client
    if BREAK == "lost":
        feed.cursor = call(client, "wait_for_events", {"timeout_seconds": 0})["cursor"]
    start = len(feed.events)
    deadline = time.monotonic() + 60
    while len(feed.events) - start < 2 and time.monotonic() < deadline:
        feed.wait(10)
    given = [event_id(e) for e in feed.events[start:]]
    t.check(given == eids, f"{how}, reconnected with the cursor kept from before: given exactly bob's two messages "
                           f"{eids} (given {given})")
    after, _ = feed.wait(0)
    t.check(not after.get("events"), f"{how}: a further call with the new cursor gives nothing ({describe(after.get('events', []))})")
    t.note(f"{how}: the cursor kept across the disconnect ({len(kept)} characters) resumed exactly after the last event")


def missing(t: Row, feed: Feed, link: HeldLink, bob: matrix.User, alice: matrix.User, room: str) -> None:
    """bob sends BURST messages while the account's link is held; the client is told messages may be missing in that
    room, and reading recovers every one of them."""
    start = len(feed.events)
    link.hold()
    words = [f"burst {i:02d} {secrets.token_hex(2)}" for i in range(BURST)]
    eids = [bob.send_text(room, w) for w in words]
    t.note(f"held the account's link while bob sent {BURST} messages over the API")
    link.release()
    feed.until("a messages_missing event", lambda events: any(e.get("kind") == "messages_missing" for e in events[start:]),
               120)
    gap = [e for e in feed.events[start:] if e.get("kind") == "messages_missing"]
    t.check(all(ident(e.get("conversation")) == room for e in gap),
            f"the client was told messages_missing for {room} ({describe(gap)})")
    delivered = {event_id(e) for e in feed.events[start:]}
    t.note(f"after the hold, {len(delivered & set(eids))} of the {BURST} messages came as events and "
           f"{len(gap)} messages_missing event(s)")
    texts = read_all(t, feed.client, room, words)
    t.check(all(w in texts for w in words),
            f"reading the conversation recovers all {BURST} messages sent while the link was held "
            f"({sum(w in texts for w in words)} found)")


def read_all(t: Row, client: Any, room: str, words: List[str]) -> List[str]:
    """The texts `read_messages` gives for `room`, newest pages first, until every one of `words` is found or the
    history ends."""
    texts: List[str] = []
    arguments: Dict[str, Any] = {"conversation": room, "limit": 50}
    for _ in range(10):
        page = call(client, "read_messages", arguments)
        for message in page.get("messages", []):
            texts.append(str(message.get("text") or message.get("body") or json.dumps(message)))
        if all(any(w in x for x in texts) for w in words):
            break
        more = page.get("older_cursor")
        if not more:
            break
        arguments = {"conversation": room, "limit": 50, "before": more}
    return [w for w in words if any(w in x for x in texts)]


def add_account(t: Row, app: kit.App, shown: matrix.User) -> str:
    """Starts adding an account; returns the way it took. First the rail tile's account menu through the in-app menu
    step (the menu closes by itself for an outside client, since a test copy is never frontmost); when that menu is
    not one the tile carries (built and popped up by its action), the Add Account… row of Settings' section list."""
    tile = f"role=AXButton;exact={shown.user_id}"
    app.wait_for(f"the rail account tile labelled {shown.user_id}", 30, role="AXButton", exact=shown.user_id)
    try:
        titles = [i.get("title", "") for i in app.in_app_menu_items(tile, "account menu")]
        pick = next((x for x in titles if x.startswith("Add Account")), None)
        if pick:
            app.in_app_menu(tile, pick, "account menu")
            return "the rail tile's account menu › Add Account… (in-app menu step)"
        t.note(f"the rail tile's menu, read in-app, offers {titles}: no Add Account…")
    except Fail as failure:
        t.note(f"the rail tile's account menu is out of reach of the in-app menu step: {str(failure)[:200]}")
    name = kit.plist_value(t.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")

    def rows() -> List[Dict[str, Any]]:
        tree = app.tree()
        lists = {n["path"] for n in tree if n.get("description") == "Settings sections"}
        return [n for n in tree if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] in lists]

    found = t.wait("the Settings section list", lambda: rows() if len(rows()) > 2 else None, 30, interval=1)
    # The row opens sign-in when pressed, never when selected (SettingsPaneList.swift, `accessibilityPerformPress`).
    # By its label; while the rows carry none, by place: the account rows (one here), then Add Account….
    named = next((n for n in found if "Add Account" in (n.get("title", "") + n.get("description", ""))), None)
    target = f"path={(named or found[1])['path']}"
    how = "by its label" if named else "as the second row (the rows carry no names)"
    if app.ax("press", target, check=False).returncode == 0:
        return f"Settings › section list › Add Account…, pressed {how}"
    # From outside the row answers no AXPress: AppKit's table exposes its own empty rows, not the row view that
    # implements the press (accessibility defect accounts-rooms.md 1). The app's own tree reaches the row view.
    app.in_app_step("press", target, "press Settings › Add Account… (outside refused: accessibility defect "
                                     "accounts-rooms.md 1)")
    return f"Settings › section list › Add Account…, pressed {how} through the in-app backend"


def other_account(t: Row, feed: Feed, carol: matrix.User, bob: matrix.User, alice: matrix.User) -> List[str]:
    """carol signs in as a second account after the approval (relaunching the app for it); bob writes to her; nothing
    of hers reaches the client. Returns her room."""
    app = t.launch()
    app.wait_for("the main window", 60, role="AXRadioButton", label="Home")
    try:
        t.note(f"added carol through {add_account(t, app, alice)}")
    except Fail as failure:
        app.quit()
        # Settings' Add Account… opens sign-in when pressed from outside (row K6S), so a failure here is the row's
        # finding, not a leg it may leave out.
        raise Fail(f"the second account could not be added through Settings' Add Account… (row K6S presses it from "
                   f"outside): {str(failure)[:200]}") from None
    steps.sign_in(t, app, ProxiedServer(bob.base), carol)
    t.wait("the app to hold two account stores", lambda: len(t.stores()) == 2, 60)
    room = bob.create_room("F4 carol", invite=[carol.user_id])
    carol.join(room)
    words = f"for carol {secrets.token_hex(3)}"
    eid = bob.send_text(room, words)
    t.wait("the server to hold bob's message to carol", lambda: held(carol, room, eid) is not None, 30)
    accounts = call(feed.client, "list_accounts", {})
    listed = json.dumps(accounts)
    t.check(carol.user_id not in listed and alice.user_id in listed,
            f"list_accounts names alice and not carol: {listed[:200]}")
    # carol's account syncs her room (the app's store for her holds it) before the client is asked once more.
    t.wait("carol's account to hold her room", lambda: steps.shows_anywhere(app, "F4 carol") or None, 60)
    feed.wait(10)
    t.check(not of(feed.events, eid) and words not in json.dumps(feed.events),
            f"carol's message {eid} never reached the client approved for alice only")
    app.quit()
    return [room]
