"""Row D10: an encrypted message goes out behind a proxy that doubles the server's `Date` header.

The defect found on 2026-11-13 by J2's first proxy: a reverse proxy that adds its own `Date` to the server's makes
every answer carry two, which Foundation hands the app as one value (`Fri, 13 Nov 2026 03:37:56 GMT, Fri, 13 Nov 2026
03:37:57 GMT`) that is no HTTP date. The app then never learned the server's time, and every new encrypted send stayed
at "Waiting for encryption keys" for ever, with no request, no error and no log line. The row puts such a proxy in front
of tuwunel, signs the app in through it, and sends an encrypted message; bob's nio, straight at tuwunel, decrypts it.
"""

from __future__ import annotations

import http.client
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from types import SimpleNamespace
from typing import Any

import kit
import steps
from kit import Fail, Row, row
import json

from rows_d8 import HOP, NioHost, accept, read_chunked, send, sent_by, tag, wait_new


class DoubledDateProxy:
    """An HTTP proxy on the instance's port base + 7 in front of the row's tuwunel that forwards every request and
    answers with two `Date` headers: its own (Python's `send_response` adds one) and tuwunel's, which it passes on as
    received. It counts the answers it gave and how many carried two dates. It stops with the row."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        self.upstream = upstream_port
        self.url = f"http://127.0.0.1:{port}"
        self.lock = threading.Lock()
        self.answers = 0
        self.doubled = 0
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                pass

            def do_GET(self) -> None:
                proxy.handle(self)

            do_PUT = do_POST = do_DELETE = do_HEAD = do_OPTIONS = do_GET

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                pass  # a client that drops a kept-alive connection

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def handle(self, h: BaseHTTPRequestHandler) -> None:
        if h.headers.get("Transfer-Encoding", "").lower() == "chunked":
            body = read_chunked(h.rfile)
        else:
            length = int(h.headers.get("Content-Length") or 0)
            body = h.rfile.read(length) if length else b""
        headers = {k: v for k, v in h.headers.items() if k.lower() not in HOP}
        connection = http.client.HTTPConnection("127.0.0.1", self.upstream, timeout=200)
        try:
            connection.request(h.command, h.path, body=body if (body or h.command in ("POST", "PUT")) else None, headers=headers)
            response = connection.getresponse()
            data = response.read()
            status, answer_headers = response.status, response.getheaders()
        except OSError:
            status, answer_headers, data = 502, [("Content-Type", "application/json")], b'{"errcode":"M_UNKNOWN"}'
        finally:
            connection.close()
        dates = 1  # send_response adds the proxy's own
        try:
            h.send_response(status)
            for key, value in answer_headers:
                if key.lower() in HOP or key.lower() == "server":
                    continue
                if key.lower() == "date":
                    dates += 1
                h.send_header(key, value)
            h.send_header("Content-Length", str(len(data)))
            h.end_headers()
            if h.command != "HEAD":
                h.wfile.write(data)
        except OSError:
            return
        with self.lock:
            self.answers += 1
            if dates >= 2:
                self.doubled += 1


# Seconds after the send before every event alice sent is counted.
SETTLE_S = 15


@row("D10", "An encrypted message goes out behind a proxy that doubles the server's Date header", unlocked=True)
def d9(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = DoubledDateProxy(t, server.port, t.instance.port_base + 7)
    host = NioHost(t)
    bob1 = host.open(bob, device_name="bob's laptop")
    # Fabric's default policy shares room keys only with devices their owner signed (row D6).
    bob1.call("ext_ei_verify_identity", password=bob.password)
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    name = f"Doubled {tag()}"
    room = bob1.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    accept(t, app, name)
    t.wait("alice's join", lambda: bob.membership(room, alice.user_id) == "join", 30)
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")

    words = f"behind the proxy {tag()}"
    pressed = time.monotonic()
    send(app, words)
    event = wait_new(t, bob, room, alice.user_id, set(), "alice's message", timeout=30)
    took = time.monotonic() - pressed
    if event.get("type") != "m.room.encrypted":
        raise Fail(f"alice's message reached the server as {event.get('type')}, not m.room.encrypted")
    opened = bob1.wait_decrypt(t, room, event, "bob's nio decrypts alice's message")
    body = (opened.get("content") or {}).get("body", "")
    if words not in body:
        raise Fail(f"bob's nio decrypted {event['event_id']} to “{body[:200]}”, not “{words}”")
    # Every event alice sent, after a quiet period: one, encrypted, the text in none of them. A second copy in clear
    # beside the encrypted one would otherwise pass.
    settle = time.monotonic()
    while time.monotonic() - settle < SETTLE_S:
        time.sleep(1)
    hers = [e for e in sent_by(bob, room, alice.user_id) if "state_key" not in e]
    t.check(len(hers) == 1 and hers[0]["event_id"] == event["event_id"] and hers[0].get("type") == "m.room.encrypted"
            and not any(words in json.dumps(e) for e in hers),
            f"{SETTLE_S} s after the send the server holds {len(hers)} event(s) from alice in the room "
            f"({[(e['event_id'], e.get('type')) for e in hers]}): the one encrypted message, its text in no event")
    with proxy.lock:
        answers, doubled = proxy.answers, proxy.doubled
    t.check(answers > 0 and doubled == answers,
            f"the proxy on {proxy.url} gave {doubled} of its {answers} answers two Date headers (its own and tuwunel's), "
            f"which the app reads as one value with two dates")
    t.check(took <= 30, f"alice's message reached tuwunel {took:.1f} s after Send, as m.room.encrypted ({event['event_id']}), "
                        f"and bob's nio decrypted it to the text alice typed")
