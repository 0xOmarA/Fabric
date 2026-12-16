"""HTTP fixtures for acceptance rows that run on the local dummy server."""

from __future__ import annotations

import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class QuietHTTPHandler(BaseHTTPRequestHandler):
    """Keep connections alive without printing request paths or tokens to stderr."""

    protocol_version = "HTTP/1.1"

    def log_message(self, *args: object) -> None:
        pass


class QuietLoopbackServer(ThreadingHTTPServer):
    """A local listener for rows that expect the client to cancel in-flight requests."""

    daemon_threads = True

    def __init__(self, port: int, handler: type[BaseHTTPRequestHandler]) -> None:
        super().__init__(("127.0.0.1", port), handler)

    def handle_error(self, request: object, client_address: object) -> None:
        # Dropped connections are routine when the app cancels a long poll.
        pass

    def start(self) -> None:
        # Some rows wrap the socket in TLS between construction and serving.
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def stop(self) -> None:
        self.shutdown()
        self.server_close()
