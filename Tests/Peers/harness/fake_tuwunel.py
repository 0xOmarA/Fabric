"""A stand-in for tuwunel that the harness's readiness tests launch in its place (ES 1.13.1).

Usage: python fake_tuwunel.py --versions-status <status> -c <configuration>

Binds an ephemeral port on 127.0.0.1, logs tuwunel's listening line ``Listening on ["tcp:127.0.0.1:PORT"]`` once the
socket listens, and answers every request with ``versions-status`` and an empty JSON object. Each request is logged
as ``REQUEST <method> <path>`` before it is answered, so a test counts exactly what the harness asked. Only the
harness's requests count: one whose ``Host`` is not ``127.0.0.1:PORT`` or that carries a Fetch-metadata header
(``Sec-Fetch-*``, which browsers and Node's ``fetch`` send and no harness client does; Deno's and Bun's ``fetch`` send
none) is a stray from another local process probing new loopback ports, logged as ``STRAY <method> <path>`` and
answered 421. The configuration is ignored. It runs until a signal ends it, as tuwunel does under its lifeline.
"""

import argparse
import http.server
import sys


def handler_for(status):
    """A request handler class that logs each request and answers ``status`` (a stray 421)."""

    class Handler(http.server.BaseHTTPRequestHandler):
        """Logs and answers every GET."""

        def do_GET(self):
            own = self.headers.get("Host") == "127.0.0.1:%d" % self.server.server_address[1] and not any(
                name.lower().startswith("sec-fetch-") for name in self.headers.keys()
            )
            sys.stderr.write("%s GET %s\n" % ("REQUEST" if own else "STRAY", self.path))
            sys.stderr.flush()
            body = b"{}"
            self.send_response(status if own else 421)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, format, *args):
            """Keeps the default access log out of the log; each request is logged once above."""

    return Handler


def main():
    """Listens, logs the listening line and serves until ended."""
    parser = argparse.ArgumentParser()
    parser.add_argument("--versions-status", type=int, required=True)
    parser.add_argument("-c", dest="configuration", required=True)
    arguments = parser.parse_args()
    server = http.server.HTTPServer(("127.0.0.1", 0), handler_for(arguments.versions_status))
    print('INFO tuwunel_router::serve: Listening on ["tcp:127.0.0.1:%d"]' % server.server_address[1], flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
