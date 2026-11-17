"""F8: a link to a message always opens the right message, for a connected program (the owner's report of 2026-11-17:
links to messages must always open the right message; agent access 15, branch `programs-get-links-to-messages`
6bb5491e70).

Fabric gives a connected program a link with every message (`read_messages`' `link`, the window's Copy Link's form),
and `get_message` with that link returns that message and its conversation. The row's own program, approved Read Only
with "Include encrypted conversations" unticked, so its grant hides the encrypted conversation:
(a) takes the link of bob's message from `read_messages` of the plain conversation (never from the pasteboard), hands it
    to `get_message`, and reads back the same event, the same conversation and the same link, held on this Mac;
(b) does the same for a reply in that conversation, so a link names its own message and not merely the conversation's
    newest;
(c) asks `get_message` for a link, written in the same form, to bob's message in the encrypted conversation the grant
    hides, and for one into a conversation alice never joined: each answers exactly as a link into a conversation that
    does not exist (the same error code, and the same words once the identifiers are taken out), so nothing tells the
    program that either message exists;
(d) a message whose event ID is not well formed gets no link in `read_messages`, and `get_message` refuses a link to it
    as not a message link (`not_a_message_link`): such a link names no message at all. The row's own forwarder stands in for a hostile server: the app
    signs in through it, and it rewrites one message's event ID, in everything the server sends, to `HOSTILE_ID` (and
    back in what the app sends), which Fabric stores as received (event IDs are opaque to clients).
Nothing comes to the front, nothing is clicked in the window but the approval sheet, and no pasteboard is read.
"""

from __future__ import annotations

import http.client
import json
import re
import secrets
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple

import kit
import mcp_client
import nio_peers
import rows_b12 as b12
import steps
from kit import Fail, Row, row

NOT_FOUND = "conversation_not_found"
NOT_A_LINK = "not_a_message_link"
# An event ID a hostile server could send: the sigil, then a space, quotes and markup.
HOSTILE_ID = '$not well formed "id"<b>'


class RewritingForwarder:
    """The address the app signs in to: forwards everything to the server, and rewrites one event ID (`real`, set before
    the app's first sync) to `fake` in every answer, and `fake` back to `real` in every request, so the app holds the
    message under `fake` and the server still finds it. Answers are asked for uncompressed."""

    def __init__(self, t: Row, upstream_port: int, port: int, fake: str):
        self.url = f"http://127.0.0.1:{port}"
        self.fake = fake
        self.real: Optional[str] = None
        self.rewritten = 0
        forwarder = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                path, body = forwarder.back(self.path), forwarder.back_body(body)
                headers = {k: v for k, v in self.headers.items()
                           if k.lower() not in ("host", "connection", "content-length", "accept-encoding")}
                if body or self.command in ("POST", "PUT"):
                    headers["Content-Length"] = str(len(body))
                upstream = http.client.HTTPConnection("127.0.0.1", upstream_port, timeout=300)
                try:
                    upstream.request(self.command, path, body=body or None, headers=headers)
                    answer = upstream.getresponse()
                    data, status, answer_headers = answer.read(), answer.status, answer.getheaders()
                except OSError as error:
                    data, status, answer_headers = str(error).encode(), 502, []
                finally:
                    upstream.close()
                data = forwarder.out(data)
                try:
                    self.send_response(status)
                    for key, value in answer_headers:
                        if key.lower() not in ("transfer-encoding", "connection", "content-length", "content-encoding"):
                            self.send_header(key, value)
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    self.close_connection = True

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = forward

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.cleanups.append(self.stop)

    @staticmethod
    def escaped(text: str) -> bytes:
        """`text` as it stands inside a JSON string."""
        return json.dumps(text)[1:-1].encode()

    def out(self, data: bytes) -> bytes:
        """An answer with `real` written as `fake`."""
        if not self.real:
            return data
        real, fake = self.escaped(self.real), self.escaped(self.fake)
        if real in data:
            self.rewritten += 1
            return data.replace(real, fake)
        return data

    def back(self, path: str) -> str:
        """A request target with `fake` (as the app escapes it in a path) written back as `real`."""
        if not self.real:
            return path
        return path.replace(urllib.parse.quote(self.fake, safe=""), urllib.parse.quote(self.real, safe="")).replace(
            urllib.parse.quote(self.fake), urllib.parse.quote(self.real))

    def back_body(self, body: bytes) -> bytes:
        return body.replace(self.escaped(self.fake), self.escaped(self.real)) if self.real and body else body

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()
# What a link names: a room ID and an event ID, in a matrix.to link or a matrix: URI.
# A trailing full stop or colon is the sentence's, not the identifier's.
IDS = re.compile(r"[!$][A-Za-z0-9._~%:=+/\-]*[A-Za-z0-9_~%=+/\-]")


def structured(answer: Dict[str, Any]) -> Dict[str, Any]:
    return answer.get("structured") or {}


def message_of(answer: Dict[str, Any], event: str) -> Optional[Dict[str, Any]]:
    """The message `event` of a `read_messages` answer."""
    return next((m for m in structured(answer).get("messages", []) if m.get("id") == event), None)


def relinked(link: str, room: str, event: str, into_room: str, into_event: str) -> str:
    """`link`, Fabric's link to `event` in `room`, rewritten to name `into_event` in `into_room` in the same form (its
    escaping and its routing servers kept): the link a program would hold to another message."""
    swapped = link
    for old, new in ((room, into_room), (event, into_event)):
        for form in (old, old.replace("!", "%21").replace("$", "%24").replace(":", "%3A")):
            if form in swapped:
                swapped = swapped.replace(form, new if form == old else
                                          new.replace("!", "%21").replace("$", "%24").replace(":", "%3A"))
                break
        else:
            raise Fail(f"Fabric's link {link} does not name {old}, so no link of its form can be made to another message")
    return swapped


def words_without_ids(answer: Dict[str, Any], named: Tuple[str, ...] = ()) -> str:
    """What an error answer says, with every room and event ID taken out (and each of `named`, an identifier the
    pattern cannot tell, such as one that is not well formed)."""
    text = " ".join(block.get("text", "") for block in answer.get("content", []) if isinstance(block, dict))
    for identifier in named:
        text = text.replace(identifier, "<id>")
    return IDS.sub("<id>", text).strip()


def judge_no_link(read: Dict[str, Any], words: str, fake: str) -> Tuple[List[str], str]:
    """(d), first half: the message holding `words` in a `read_messages` answer carries no link; it must carry the
    forwarder's `fake` ID, or the stand-in never reached the app. Returns the problems and what was read."""
    message = next((m for m in structured(read).get("messages", []) if words in str(m.get("text") or "")), None)
    if message is None:
        return [], "read_messages does not list the message whose event ID is not well formed (so it gives no link)"
    if message.get("id") != fake:
        return [f"the message the forwarder rewrote reads the event ID {message.get('id')}, not {fake!r}: the stand-in "
                f"for a hostile server did not reach the app"], "the rewrite did not take"
    if message.get("link"):
        return [f"read_messages gives the message whose event ID is not well formed ({fake!r}) the link "
                f"{message.get('link')}"], "it carries a link"
    return [], f"read_messages lists the message under {fake!r} with no link"


def judge_not_a_link(answer: Dict[str, Any]) -> List[str]:
    """(d), second half: a link to a message whose event ID is not well formed is refused as not a message link."""
    if not answer.get("is_error"):
        return [f"get_message with a link to an event ID that is not well formed answered a message: "
                f"{json.dumps(structured(answer))[:200]}"]
    if mcp_client.error_code(answer) != NOT_A_LINK:
        return [f"get_message refused a link to an event ID that is not well formed with "
                f"{mcp_client.error_code(answer) or '-'}, not {NOT_A_LINK}"]
    return []


def judge_round_trip(link: str, room: str, event: str, answer: Dict[str, Any]) -> List[str]:
    """(a) and (b): `get_message` with `link` answered `event` in `room`, with the same link, held."""
    if answer.get("is_error"):
        return [f"get_message with the link {link} was refused: {mcp_client.answer_words(answer)}"]
    got = structured(answer)
    problems: List[str] = []
    message = got.get("message") or {}
    if message.get("id") != event:
        problems.append(f"get_message with the link to {event} answered the message {message.get('id')}")
    if (got.get("conversation") or {}).get("id") != room:
        problems.append(f"get_message with the link into {room} answered the conversation {(got.get('conversation') or {}).get('id')}")
    if message.get("link") != link:
        problems.append(f"get_message's message carries the link {message.get('link')}, not the one it was given ({link})")
    if got.get("held") is not True:
        problems.append(f"get_message says the message is not held on this Mac (held {got.get('held')})")
    return problems


def judge_hidden(name: str, hidden: Dict[str, Any], nowhere: Dict[str, Any], named: Tuple[str, ...] = ()) -> List[str]:
    """(c) and (d): a link into `name` answers as a link into no conversation."""
    problems: List[str] = []
    if not hidden.get("is_error"):
        return [f"get_message with a link into {name} answered a message: {json.dumps(structured(hidden))[:200]}"]
    if mcp_client.error_code(hidden) != NOT_FOUND or mcp_client.error_code(nowhere) != NOT_FOUND:
        problems.append(f"a link into {name} answered {mcp_client.error_code(hidden) or '-'} and one into no conversation "
                        f"{mcp_client.error_code(nowhere) or '-'}, not both {NOT_FOUND}")
    if words_without_ids(hidden, named) != words_without_ids(nowhere, named):
        problems.append(f"a link into {name} answers “{words_without_ids(hidden, named)}”, a link into no conversation "
                        f"“{words_without_ids(nowhere, named)}”: the program can tell them apart")
    return problems


@row("F8", "A program's link to a message opens that message: read_messages gives it, get_message reads it back, and a "
           "hidden conversation answers as none (the owner's message links)", unlocked=True)
def f8(t: Row) -> None:
    tag = secrets.token_hex(3)
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    nio = nio_peers.NioHost(t).open(bob)
    nio.call("ext_ei_verify_identity", password=bob.password)
    plain_name, secret_name, outside_name = f"F8 Plain {tag}", f"F8 Secret {tag}", f"F8 Outside {tag}"
    plain = bob.create_room(plain_name, invite=[alice.user_id])
    secret = nio.call("create_room", name=secret_name, invite=[alice.user_id], encrypted=True)["room_id"]
    outside = bob.create_room(outside_name)
    alice.join(plain)
    alice.join(secret)
    first = bob.send_text(plain, f"the first plan {tag}")
    second = bob.send_text(plain, f"the second plan {tag}")
    newest = bob.send_text(plain, f"the newest word {tag}")
    unseen = bob.send_text(outside, f"a room alice never joined {tag}")
    hostile_words = f"a message from a hostile server {tag}"
    forwarder = RewritingForwarder(t, server.port, t.instance.port_base + 7, HOSTILE_ID)
    forwarder.real = bob.send_text(plain, hostile_words)
    after_hostile = bob.send_text(plain, f"the word after it {tag}")

    app = t.launch()
    device = steps.sign_in(t, app, b12.Endpoint(forwarder.url), alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    steps.wait_shows_anywhere(t, app, plain_name, 60)
    steps.wait_shows_anywhere(t, app, secret_name, 60)
    nio.sync()
    hidden_event = nio.call("send_text", room=secret, body=f"a sealed plan {tag}")["event_id"]
    mcp_client.agent_settled(t, app)
    client = mcp_client.connect(t, app, label="f8-links")
    client.initialize()
    mcp_client.approve(t, app, client, "Read Only", include_encrypted=False)
    problems: List[str] = []

    read = t.wait("read_messages of the plain conversation to give bob's messages with their links", lambda: (
        lambda answer: answer if all(message_of(answer, e) for e in (first, second, newest, after_hostile)) else None)(
        client.call("read_messages", {"conversation": plain})), 60, interval=2.0)
    links = {event: (message_of(read, event) or {}).get("link") for event in (first, second, newest)}
    t.note(f"read_messages gave the links {links}")
    for event, what in ((first, "the first message"), (second, "a message between two others")):
        link = links[event]
        if not link:
            problems.append(f"read_messages gave {what} ({event}) no link")
            continue
        answer = client.call("get_message", {"link": link})
        found = judge_round_trip(link, plain, event, answer)
        t.note(f"get_message with the link to {what} answered {(structured(answer).get('message') or {}).get('id')} in "
               f"{(structured(answer).get('conversation') or {}).get('id')}" + (f": {found}" if found else ""))
        problems += found

    model = links[first]
    if model:
        nowhere = client.call("get_message", {"link": relinked(model, plain, first, f"!nothere{tag}:localhost",
                                                               f"$nothing{tag}")})
        for name, room, event in (("the encrypted conversation the grant hides", secret, hidden_event),
                                  ("a conversation alice never joined", outside, unseen)):
            answer = client.call("get_message", {"link": relinked(model, plain, first, room, event)})
            found = judge_hidden(name, answer, nowhere)
            t.note(f"a link into {name} answered “{mcp_client.answer_words(answer)}”; into no conversation "
                   f"“{mcp_client.answer_words(nowhere)}”")
            problems += found
    # (d) the message whose event ID is not well formed.
    found, account = judge_no_link(read, hostile_words, HOSTILE_ID)
    t.note(f"the forwarder rewrote {forwarder.rewritten} answer(s); {account}")
    problems += found
    if model:
        answer = client.call("get_message", {"link": relinked(model, plain, first, plain, HOSTILE_ID)})
        found = judge_not_a_link(answer)
        t.note(f"a link to the message whose event ID is not well formed answered “{mcp_client.answer_words(answer)}”")
        problems += found
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("each link read_messages gave opened its own message in its own conversation, and links into a hidden "
           "conversation and into one alice never joined answered as a link into none")
