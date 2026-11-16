"""A stand-in for tuwunel that the harness's readiness and template tests launch in its place (ES 1.13.1).

Usage: python fake_tuwunel.py --versions-status <status> [--registration] [--drop-reused-connections] -c <configuration>

Binds an ephemeral port on 127.0.0.1, logs tuwunel's listening line ``Listening on ["tcp:127.0.0.1:PORT"]`` once the
socket listens, and answers every GET with ``versions-status`` and an empty JSON object. Each request is logged
as ``REQUEST <method> <path>`` before it is answered, so a test counts exactly what the harness asked. Only the
harness's requests count: one whose ``Host`` is not ``127.0.0.1:PORT`` or that carries a Fetch-metadata header
(``Sec-Fetch-*``, which browsers and Node's ``fetch`` send and no harness client does; Deno's and Bun's ``fetch`` send
none) is a stray from another local process probing new loopback ports, logged as ``STRAY <method> <path>`` and
answered 421. The configuration is not read. It runs until a signal ends it, as tuwunel does under its lifeline.

With ``--registration`` it also stands in for the server a template is built on (``TemplateBuilder``): it answers
``POST /_matrix/client/v3/register`` as tuwunel's two-step registration does (401 with the registration-token stage
for a request without ``auth``, then 200 with the account), exits with status 0 on ``SIGTERM`` as tuwunel's clean
stop does, and appends what it did to ``journal`` beside the configuration file (``launch`` when it listens,
``register <username>`` when it registers), so a test reads every start of every process in that folder in order.

With ``--drop-reused-connections`` it keeps each connection open after an answer (HTTP/1.1 keep-alive, one thread per
connection) and closes a connection, without an answer, when a second request arrives on it, logging ``DROPPED
<method> <path>``: what a client meets when it sends on a pooled connection the server closed as idle (tuwunel's,
after 30 seconds), at once and on every reuse, so the harness's handling of it is checked without waiting.
"""

import argparse
import http.server
import json
import os
import signal
import sys

REGISTER_PATH = "/_matrix/client/v3/register"


def journal_writer(configuration):
    """A function that appends one line to the journal beside ``configuration``."""
    path = os.path.join(os.path.dirname(os.path.abspath(configuration)), "journal")

    def write(line):
        with open(path, "a", encoding="utf-8") as journal:
            journal.write(line + "\n")

    return write


def handler_for(status, journal, drop_reused=False):
    """A request handler class that logs each request, answers GETs with ``status`` and, with a ``journal``,
    registration requests as tuwunel does (a stray 421); with ``drop_reused``, it keeps connections open and drops the
    second request of each without an answer."""

    class Handler(http.server.BaseHTTPRequestHandler):
        """Logs and answers every request."""

        protocol_version = "HTTP/1.1" if drop_reused else "HTTP/1.0"

        def setup(self):
            super().setup()
            self.answered = 0

        def handle_one_request(self):
            if not drop_reused or self.answered == 0:
                super().handle_one_request()
                self.answered += 1
                return
            # A request on a connection that already carried one: read its request line, log it and close.
            line = self.rfile.readline(65537).decode("iso-8859-1").split()
            if line:
                sys.stderr.write("DROPPED %s\n" % " ".join(line[:2]))
                sys.stderr.flush()
            self.close_connection = True

        def do_GET(self):
            own = self._own()
            sys.stderr.write("%s GET %s\n" % ("REQUEST" if own else "STRAY", self.path))
            sys.stderr.flush()
            self._answer(status if own else 421, {})

        def do_POST(self):
            own = self._own()
            sys.stderr.write("%s POST %s\n" % ("REQUEST" if own else "STRAY", self.path))
            sys.stderr.flush()
            length = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(length) or b"{}")
            if not own:
                self._answer(421, {})
            elif journal is None or self.path != REGISTER_PATH:
                self._answer(404, {"errcode": "M_UNRECOGNIZED"})
            elif "auth" not in body:
                self._answer(401, {"session": "stand-in", "flows": [{"stages": ["m.login.registration_token"]}], "params": {}})
            else:
                journal("register %s" % body["username"])
                self._answer(
                    200,
                    {"user_id": "@%s:fabric.test" % body["username"], "device_id": "STANDIN", "access_token": "stand-in-token"},
                )

        def _own(self):
            """Whether the request is the harness's: addressed to this listener and carrying no Fetch-metadata header."""
            return self.headers.get("Host") == "127.0.0.1:%d" % self.server.server_address[1] and not any(
                name.lower().startswith("sec-fetch-") for name in self.headers.keys()
            )

        def _answer(self, answer_status, document):
            payload = json.dumps(document).encode("utf-8")
            self.send_response(answer_status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def log_message(self, format, *args):
            """Keeps the default access log out of the log; each request is logged once above."""

    return Handler


def main():
    """Listens, logs the listening line and serves until ended."""
    parser = argparse.ArgumentParser()
    parser.add_argument("--versions-status", type=int, required=True)
    parser.add_argument("--registration", action="store_true")
    parser.add_argument("--drop-reused-connections", action="store_true")
    parser.add_argument("-c", dest="configuration", required=True)
    arguments = parser.parse_args()
    journal = journal_writer(arguments.configuration) if arguments.registration else None
    if journal is not None:
        signal.signal(signal.SIGTERM, lambda number, frame: sys.exit(0))
    handler = handler_for(arguments.versions_status, journal, arguments.drop_reused_connections)
    server_class = http.server.ThreadingHTTPServer if arguments.drop_reused_connections else http.server.HTTPServer
    server = server_class(("127.0.0.1", 0), handler)
    if journal is not None:
        journal("launch")
    print('INFO tuwunel_router::serve: Listening on ["tcp:127.0.0.1:%d"]' % server.server_address[1], flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
