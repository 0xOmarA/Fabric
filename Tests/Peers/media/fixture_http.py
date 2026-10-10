"""FixtureHTTP (ES 1.13.5): serves one folder on 127.0.0.1 so tuwunel can build OpenGraph previews of pages the
test wrote, or reach an application service whose answers the test wrote (`third_party_lookup.yaml`).

Usage: python fixture_http.py <folder>

Binds an ephemeral port, prints ``{"port": N}`` as its first line on standard output, serves GET requests
for files under the folder (the query string is not part of the file name), and exits when standard input
closes (the harness's lifeline), so a crashed test leaves no server behind.

Every GET is also reported on standard output as one line ``{"request": "<path with query>", "authorization":
"<Authorization header or null>"}`` before it is answered, so a test can check what the server forwarded.
"""

import functools
import http.server
import json
import sys
import threading

_REPORT_LOCK = threading.Lock()


class ReportingHandler(http.server.SimpleHTTPRequestHandler):
    """Serves files and reports each GET with its query and authorization."""

    def do_GET(self):
        with _REPORT_LOCK:
            print(json.dumps({"request": self.path, "authorization": self.headers.get("Authorization")}), flush=True)
        super().do_GET()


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
