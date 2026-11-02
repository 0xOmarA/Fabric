"""FixtureHTTP (ES 1.13.5): serves one folder on 127.0.0.1 so tuwunel can build OpenGraph previews of pages the
test wrote, or reach an application service whose answers the test wrote (`third_party_lookup.yaml`).

Usage: python fixture_http.py <folder>

Binds an ephemeral port, prints ``{"port": N}`` as its first line on standard output, serves GET requests
for files under the folder (the query string is not part of the file name), and exits when standard input
closes (the harness's lifeline), so a crashed test leaves no server behind.

Every GET is also reported on standard output as one line ``{"request": "<path with query>", "authorization":
"<Authorization header or null>"}`` before it is answered, so a test can check what the server forwarded.

Only the test's own requests are served and reported: those whose ``Host`` is the server's own address,
``127.0.0.1:<port>`` (the one tuwunel and the test are given), and that carry no Fetch-metadata header
(``Sec-Fetch-*``), which browsers and Node's ``fetch`` send and no client of a test does (Deno's and Bun's ``fetch``
send none, so only the ``Host`` rule stops them). Any local process can reach a loopback port, and some probe new ones
(Node's ``fetch`` of ``GET /`` for ``localhost:<port>``); such a stray is answered 421 without serving a file and
reported apart, as ``{"stray": "<path with query>"}``.
"""

import functools
import http.server
import json
import sys
import threading

_REPORT_LOCK = threading.Lock()


class ReportingHandler(http.server.SimpleHTTPRequestHandler):
    """Serves files and reports each GET with its query and authorization; answers a stray GET 421."""

    def do_GET(self):
        if not self.own():
            with _REPORT_LOCK:
                print(json.dumps({"stray": self.path}), flush=True)
            self.close_connection = True
            self.send_response(421)
            self.send_header("Connection", "close")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        with _REPORT_LOCK:
            print(json.dumps({"request": self.path, "authorization": self.headers.get("Authorization")}), flush=True)
        super().do_GET()

    def own(self):
        """Whether the request is the test's own: for this server's address and without Fetch-metadata headers."""
        if self.headers.get("Host") != "127.0.0.1:%d" % self.server.server_address[1]:
            return False
        return not any(name.lower().startswith("sec-fetch-") for name in self.headers.keys())


def main():
    folder = sys.argv[1]
    handler = functools.partial(ReportingHandler, directory=folder)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    print(json.dumps({"port": server.server_address[1]}), flush=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    sys.stdin.read()
    server.shutdown()


if __name__ == "__main__":
    main()
