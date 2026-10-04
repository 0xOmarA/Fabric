"""FixtureHTTP for URL previews (ES 1.13.5): serves one folder on 127.0.0.1 so tuwunel can build OpenGraph
previews of pages the test wrote.

Usage: python fixture_http.py <folder>

Binds an ephemeral port, prints ``{"port": N}`` as its first line on standard output, serves GET requests
for files under the folder, and exits when standard input closes (the harness's lifeline), so a crashed
test leaves no server behind.
"""

import functools
import http.server
import json
import sys
import threading


def main():
    folder = sys.argv[1]
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=folder)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    print(json.dumps({"port": server.server_address[1]}), flush=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    sys.stdin.read()
    server.shutdown()


if __name__ == "__main__":
    main()
