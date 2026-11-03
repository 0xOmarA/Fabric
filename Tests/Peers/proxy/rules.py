"""Rules of the fault proxy: which requests they match and which fault they apply.

A rule is ``{"match": {...}, "fault": {...}, "times": n}``.

Match keys (all optional, all must hold):
    method   HTTP method, such as "GET"
    path     regular expression searched in the request path (anchor it with ^ and $)
    since    "present" or "absent": whether the query carries ``since`` (separates /sync continuations)
    token    the access token of the request
    query    {"name": "value"} pairs the query must carry

Faults (``kind`` plus its parameters):
    delay              milliseconds, at = "request" | "first_byte" | "body"
    black_hole         accepts the request and never answers; the connection stays open
    drop_after_forward the request reaches the server, then the connection closes without an answer
    replace            status, body (text or JSON), content_type, headers, forward = "never" | "after"
    throttle           bytes_per_second
    duplicate          answers with the previous response body of the same path
    hold               name, until = null (release command) | {"path", "token", "status", "interval_seconds"}
    rewrite            rules (see jsonrewrite.py)
    truncate           at_byte
    drop_after_bytes   bytes: sends this many body bytes (of the ranged body when serve_ranges applies), then
                       closes the connection, so the client holds a partial download
    serve_ranges       answers ``Range`` requests from the upstream body (tuwunel serves no ranges): see
                       ranges.py for the parameters
    record             keeps the answer's status and body for the ``recorded`` command (a test learns what the
                       server handed the client, such as the tokens of a refresh)
    forward            url: sends the request (method, query, headers, body) to this absolute URL instead of the
                       upstream, as a reverse proxy's path route does; the legacy SSO harness relays a fixed
                       callback path to the broker's per-provider callback with it
    rate_limit         interval_milliseconds, burst: a token bucket on the listener's clock that holds ``burst``
                       requests and gains one every interval (``RateBucket``); a matching request the bucket has no
                       room for is answered 429 ``M_LIMIT_EXCEEDED`` with ``retry_after_ms`` and ``Retry-After``
                       (whole seconds, rounded up) without reaching the server, and does not use up the bucket

Every matching rule applies, in the order the rules were added. ``times`` limits how many requests a rule
affects (omitted: unlimited).
"""

import re

from ranges import VALIDATORS

KINDS = {
    "delay": {"milliseconds"},
    "black_hole": set(),
    "drop_after_forward": set(),
    "replace": set(),
    "throttle": {"bytes_per_second"},
    "duplicate": set(),
    "hold": set(),
    "rewrite": {"rules"},
    "truncate": {"at_byte"},
    "drop_after_bytes": {"bytes"},
    "serve_ranges": set(),
    "record": set(),
    "forward": {"url"},
    "rate_limit": {"interval_milliseconds", "burst"},
}


class RuleError(ValueError):
    """A malformed rule or command."""


class RuleSet:
    """The ordered rules of a proxy."""

    def __init__(self):
        self._rules = {}
        self._next = 1

    def add(self, match, fault, times):
        kind = fault.get("kind")
        if kind not in KINDS:
            raise RuleError(f"unknown fault {kind!r}; known: {', '.join(sorted(KINDS))}")
        missing = KINDS[kind] - fault.keys()
        if missing:
            raise RuleError(f"fault {kind} needs {', '.join(sorted(missing))}")
        if fault.get("at", "request") not in ("request", "first_byte", "body"):
            raise RuleError(f"unknown delay position {fault['at']!r}")
        if kind == "serve_ranges" and fault.get("validator", "etag") not in VALIDATORS:
            raise RuleError(f"unknown validator {fault['validator']!r}; known: {', '.join(VALIDATORS)}")
        if "path" in match:
            try:
                re.compile(match["path"])
            except re.error as error:
                raise RuleError(f"path pattern does not compile: {error}") from error
        if kind == "rate_limit":
            fault = {**fault, "bucket": RateBucket(fault["interval_milliseconds"], fault["burst"])}
        identifier = self._next
        self._next += 1
        self._rules[identifier] = {"match": match, "fault": fault, "times": times, "applied": 0}
        return identifier

    def remove(self, identifier):
        if identifier not in self._rules:
            raise RuleError(f"no rule {identifier}")
        del self._rules[identifier]

    def clear(self):
        self._rules.clear()

    def holds(self, fault):
        """Whether the rule ``fault`` came from is still in the set: a rule the test removed (or cleared) no longer
        rewrites the answer of a request it matched while it was there, which is still in flight."""
        return any(rule["fault"] is fault for rule in self._rules.values())

    def take_matching(self, context):
        """The faults of every eligible rule that matches the request, marking each as applied."""
        faults = []
        for rule in self._rules.values():
            if rule["times"] is not None and rule["applied"] >= rule["times"]:
                continue
            if _matches(rule["match"], context):
                rule["applied"] += 1
                faults.append(rule["fault"])
        return faults


class RateBucket:
    """A token bucket of ``burst`` requests that gains one every ``interval`` milliseconds, kept as the generic cell
    rate algorithm's theoretical arrival time, so it needs no refill task and no fractions: whole milliseconds on the
    listener's clock in, whole milliseconds out."""

    def __init__(self, interval, burst):
        if not _is_count(interval) or interval < 1:
            raise RuleError("rate_limit needs an interval of at least 1 millisecond")
        if not _is_count(burst) or burst < 1:
            raise RuleError("rate_limit needs a burst of at least 1 request")
        self.interval = interval
        self.burst = burst
        self._arrival = None

    def take(self, now):
        """Takes room for one request at ``now``; returns ``None`` when there was room, else the milliseconds until
        there is (the request takes nothing)."""
        arrival = now if self._arrival is None else max(self._arrival, now)
        allowed_at = arrival - (self.burst - 1) * self.interval
        if now < allowed_at:
            return allowed_at - now
        self._arrival = arrival + self.interval
        return None


def _is_count(value):
    return isinstance(value, int) and not isinstance(value, bool)


def _matches(match, context):
    if "method" in match and match["method"].upper() != context.method:
        return False
    if "path" in match and re.search(match["path"], context.path) is None:
        return False
    if match.get("since", context.since) != context.since:
        return False
    if "token" in match and match["token"] != context.token:
        return False
    return all(context.query.get(key) == value for key, value in match.get("query", {}).items())
