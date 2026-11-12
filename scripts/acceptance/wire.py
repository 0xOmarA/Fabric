"""A forwarding HTTP proxy between the app and the row's server: it records every request, can refuse connections
(the server unreachable, without touching the Mac's network), and can hold the answer to chosen requests after the
server has handled them (the app killed while it waits for a send's answer)."""

from __future__ import annotations

import http.client
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Callable, List, Optional, Tuple

HOP_HEADERS = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade", "te", "trailer"}


class Seen:
    """One request the proxy received: when, method, path, and what happened to it."""

    def __init__(self, method: str, path: str):
        self.at = time.monotonic()
        self.method = method
        self.path = path
        self.status: Optional[int] = None
        self.held = False

    def __repr__(self) -> str:
        return f"{self.method} {self.path.split('?')[0]} -> {self.status}{' (answer held)' if self.held else ''}"


class Proxy:
    """Listens on 127.0.0.1:`port` and forwards to 127.0.0.1:`upstream`.

    `hold`: a predicate over (method, path); a matching request is forwarded and the server's answer is kept from the
    app until `release_held()` (the connection then closes without an answer). `hold_before`: the same, but the
    request is never forwarded."""

    def __init__(self, port: int, upstream: int):
        self.port = port
        self.upstream = upstream
        self.url = f"http://127.0.0.1:{port}"
        self.seen: List[Seen] = []
        self.lock = threading.Lock()
        self.hold: Optional[Callable[[str, str], bool]] = None
        self.hold_before: Optional[Callable[[str, str], bool]] = None
        self.released = threading.Event()
        self.server: Optional[ThreadingHTTPServer] = None
        self.start()

    def start(self) -> None:
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args) -> None:  # noqa: D401 - quiet
                pass

            def _forward(self) -> None:
                seen = Seen(self.command, self.path)
                with proxy.lock:
                    proxy.seen.append(seen)
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else None
                headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_HEADERS and k.lower() != "host"}
                if proxy.hold_before and proxy.hold_before(self.command, self.path):
                    seen.held = True
                    proxy.released.wait()
                    self.close_connection = True
                    return
                upstream = http.client.HTTPConnection("127.0.0.1", proxy.upstream, timeout=120)
                try:
                    upstream.request(self.command, self.path, body=body, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                except OSError:
                    seen.status = 502
                    self.send_error(502)
                    return
                finally:
                    upstream.close()
                seen.status = answer.status
                if proxy.hold and proxy.hold(self.command, self.path):
                    seen.held = True
                    proxy.released.wait()
                    self.close_connection = True
                    return
                self.send_response(answer.status)
                for key, value in answer.getheaders():
                    if key.lower() not in HOP_HEADERS and key.lower() != "content-length":
                        self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = do_HEAD = _forward

        class Server(ThreadingHTTPServer):
            daemon_threads = True
            allow_reuse_address = True

        self.server = Server(("127.0.0.1", self.port), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def refuse(self) -> None:
        """Stops listening: every new connection is refused, as for a server that is down. Open connections are cut."""
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.server = None

    def accept(self) -> None:
        """Listens again."""
        if self.server is None:
            deadline = time.monotonic() + 10
            while True:
                try:
                    self.start()
                    return
                except OSError:
                    if time.monotonic() > deadline:
                        raise
                    time.sleep(0.1)

    def release_held(self) -> None:
        """Lets every held request go (its connection closes unanswered) and stops holding."""
        self.hold = self.hold_before = None
        self.released.set()
        self.released = threading.Event()

    def requests(self, method: Optional[str] = None, contains: str = "") -> List[Seen]:
        with self.lock:
            return [s for s in self.seen if (method is None or s.method == method) and contains in s.path]

    def close(self) -> None:
        self.release_held()
        self.refuse()


def port_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        return probe.connect_ex(("127.0.0.1", port)) != 0


def sends(proxy: Proxy) -> List[Tuple[str, Seen]]:
    """The room-event sends the proxy saw, with their transaction ids."""
    found = []
    for seen in proxy.requests("PUT", "/send/"):
        txn = seen.path.split("?")[0].rstrip("/").rsplit("/", 1)[-1]
        found.append((txn, seen))
    return found
