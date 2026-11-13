"""Request counters and the request log of the fault proxy.

``/sync`` requests are counted per access token and separated by whether they carry ``since``: a
continuation is the request a second sync loop would make, so two in flight for one token is the signal
tests look for (C19, C55, C75). Tokens appear as given; they are test accounts' tokens.
"""

import re
import time

LOG_LIMIT = 20000
SIGILLED = re.compile(r"^[!$@#].*")
SYNC_PATH = re.compile(r"/_matrix/client/(r0|v3)/sync$")


class Entry:
    """One request, from arrival to answer.

    ``status`` stays ``None`` until the proxy has chosen the answer's status (it may still be waiting for the
    server, a delay or a hold) and for good when it drops the connection without one; ``finished`` turns true
    once the handler is done with the request, so a reader can wait for the entries it inspects instead of
    reading one mid-flight.
    """

    def __init__(self, index, context, bytes_in, started):
        self.index = index
        self.method = context.method
        self.path = context.path
        self.query = context.query
        self.token = context.token
        self.range = context.range
        self.if_range = context.if_range
        self.sync_kind = context.since if SYNC_PATH.search(context.path) else None
        self.bytes_in = bytes_in
        self.bytes_out = 0
        self.status = None
        self.faults = []
        self.started = started
        self.duration = None
        self.wall_started = time.time()
        self.wall_seconds = None

    def describe(self):
        described = {
            "index": self.index,
            "method": self.method,
            "path": self.path,
            "query": {key: value for key, value in self.query.items() if key != "access_token"},
            "token": self.token,
            "status": self.status,
            "bytes_in": self.bytes_in,
            "bytes_out": self.bytes_out,
            "faults": self.faults,
            "started": self.started,
            "duration": self.duration,
            "finished": self.duration is not None,
            "wall_started_ms": round(self.wall_started * 1000),
            "wall_ms": None if self.wall_seconds is None else round(self.wall_seconds * 1000),
        }
        headers = {"range": self.range, "if_range": self.if_range}
        described.update({name: value for name, value in headers.items() if value is not None})
        return described


class Counters:
    """Counts and logs the requests of one listener."""

    def __init__(self, clock, log_limit=LOG_LIMIT):
        self._clock = clock
        self._log_limit = log_limit
        self.reset()

    def reset(self):
        self._entries = []
        self._offset = 0
        self._requests = {}
        self._operations = {}
        self._syncs = {}
        self._bytes_in = 0
        self._bytes_out = 0

    def begin(self, context, bytes_in):
        entry = Entry(self._offset + len(self._entries), context, bytes_in, self._clock.now())
        self._entries.append(entry)
        if len(self._entries) > self._log_limit:
            del self._entries[0]
            self._offset += 1
        key = f"{context.method} {context.path}"
        self._requests[key] = self._requests.get(key, 0) + 1
        operation = f"{context.method} {operation_of(context.path)}"
        self._operations[operation] = self._operations.get(operation, 0) + 1
        self._bytes_in += bytes_in
        if entry.sync_kind is not None:
            sync = self._syncs.setdefault((entry.token, entry.sync_kind), {"total": 0, "in_flight": 0, "max": 0})
            sync["total"] += 1
            sync["in_flight"] += 1
            sync["max"] = max(sync["max"], sync["in_flight"])
        return entry

    def end(self, entry):
        entry.duration = self._clock.now() - entry.started
        entry.wall_seconds = time.time() - entry.wall_started
        self._bytes_out += entry.bytes_out
        if entry.sync_kind is not None:
            sync = self._syncs.get((entry.token, entry.sync_kind))
            if sync is not None:
                sync["in_flight"] -= 1

    def snapshot(self):
        return {
            "requests": dict(self._requests),
            "operations": dict(self._operations),
            "syncs": [
                {
                    "token": token,
                    "since": kind,
                    "total": sync["total"],
                    "in_flight": sync["in_flight"],
                    "max_in_flight": sync["max"],
                }
                for (token, kind), sync in self._syncs.items()
            ],
            "bytes_in": self._bytes_in,
            "bytes_out": self._bytes_out,
        }

    def next_index(self):
        """The index the next request gets: a mark for ``entries_since`` that stays right once the log has
        dropped its oldest entries, where the number of entries held stops growing at the limit."""
        return self._offset + len(self._entries)

    def entries_since(self, index):
        return [entry.describe() for entry in self._entries if entry.index >= index]

    def unfinished(self, indices):
        """The indices among ``indices`` whose entries are still in flight. An index the log no longer holds (it
        dropped its oldest entries) or never held counts as finished: nothing is left to wait for."""
        held = {entry.index: entry for entry in self._entries}
        return [index for index in indices if index in held and held[index].duration is None]

    def entries_at(self, indices):
        """The entries the log still holds among ``indices``, in log order."""
        wanted = set(indices)
        return [entry.describe() for entry in self._entries if entry.index in wanted]


def operation_of(path):
    """The path with identifiers collapsed: ``/rooms/!a:x/send/m.room.message/42`` has the operation
    ``/rooms/{id}/send/{type}/{txn}``."""
    segments = path.split("/")
    result = []
    for position, segment in enumerate(segments):
        previous = segments[position - 1] if position else ""
        if SIGILLED.match(segment) or segment.startswith("%21") or segment.startswith("%24"):
            result.append("{id}")
        elif previous == "send" or (position >= 2 and segments[position - 2] == "send"):
            result.append("{type}" if previous == "send" else "{txn}")
        else:
            result.append(segment)
    return "/".join(result)
