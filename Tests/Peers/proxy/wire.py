"""The bytes of each request a listener served, as its client sent them (the ``capture_wire`` and ``wire`` commands).

A request is kept before any rule, profile or emulation of the listener sees it: its method, its request target
exactly as it arrived (path and query, never decoded), its HTTP version, every header in the order the client wrote
them with their bytes, and its body. Header bytes are read as Latin-1, which maps each byte to one code point, so a
test that compares two clients' headers compares their bytes; the body travels in base64.
"""

import base64


class WireLog:
    """The requests of one listener as they arrived, indexed by the listener's request log."""

    def __init__(self):
        self._requests = []

    def keep(self, index, request, body):
        """Keeps ``request`` (an aiohttp request whose ``body`` was read) under the log index ``index``."""
        self._requests.append(
            {
                "index": index,
                "method": request.method,
                "target": request.raw_path,
                "version": f"{request.version.major}.{request.version.minor}",
                "headers": [[name.decode("latin-1"), value.decode("latin-1")] for name, value in request.raw_headers],
                "body": base64.b64encode(body).decode("ascii"),
            }
        )

    def since(self, index):
        """The kept requests whose log index is ``index`` or later, in arrival order."""
        return [kept for kept in self._requests if kept["index"] >= index]
