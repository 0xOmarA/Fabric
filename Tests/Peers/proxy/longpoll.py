"""The virtual long poll of a listener: ``/sync`` long polls end on the listener's clock, not the server's.

A listener opened with ``long_poll: virtual`` answers a ``GET /sync`` that carries a ``timeout`` above zero itself:

* It asks the server with the same query but a long upstream ``timeout`` (``UPSTREAM_TIMEOUT_MILLISECONDS``), so the
  server answers at once when something for the user arrives and otherwise holds the request.
* An answer with news for the user (``has_news``) to the client's own ``since`` goes to the client as it is. An empty
  one (the server's own timeout, or a wakeup with nothing for this user) is swallowed and the server is asked again
  from its ``next_batch``; after ``EMPTY_ANSWER_LIMIT`` empty answers in one long poll the listener stops asking (a
  server that answers every long poll at once must not make it ask in a loop) and only waits for the timeout.
* News from such a later token is not passed on: the listener asks the server once more from the client's ``since``
  with ``timeout=0`` and passes that answer on. A swallowed answer may have passed over an event the server had not
  finished writing when it built it (its ``next_batch`` counts the event, its rooms do not show it yet), and the
  answer from the client's own token holds everything since, so the client never loses an event the listener's asks
  stepped over.
* When the listener's clock has moved the request's ``timeout`` past the moment the listener began the long poll (after
  any request delay or freeze), the listener stops asking and asks the
  server once more from the client's ``since`` with ``timeout=0``: an answer with news goes to the client as it is,
  an empty one with ``next_batch`` set to the client's ``since`` (the spec lets a server answer a timed-out poll with
  the token it was given). That last answer is the server's own, so nothing that arrived meanwhile is lost.

So the number of ``/sync`` requests a client makes depends only on its own events and the test's advances: another
tenant's activity on a shared server can neither end a long poll early nor change the token it returns. While it
waits for the timeout the request is a sleeper on the listener's clock, so it counts as parked.

A request without ``since`` (an initial sync) is handled the same way, except that the listener asks again without
``since`` too (an answer from a token would not be the initial sync the client asked for) and its last answer keeps the
server's ``next_batch``: there is no token to keep.
"""

import json
import re

SYNC_PATH = re.compile(r"/_matrix/client/(r0|v3)/sync$")
# The timeout the listener asks the server with: longer than a test waits, so the server answers only for news.
UPSTREAM_TIMEOUT_MILLISECONDS = 90_000
# How many empty answers one long poll swallows before it stops asking and waits for its timeout.
EMPTY_ANSWER_LIMIT = 4
# Top-level members of a sync answer that are no news for the client: the token and the key counts a server sends
# with every answer.
QUIET_MEMBERS = {
    "next_batch",
    "device_one_time_keys_count",
    "device_unused_fallback_key_types",
    "org.matrix.msc2732.device_unused_fallback_key_types",
}
# Top-level members whose news is an ``events`` list.
EVENT_MEMBERS = {"presence", "account_data", "to_device"}


def timeout_of(method, path, query):
    """The long poll's timeout in milliseconds, or ``None`` when the request is no long poll: not a ``GET /sync``, or
    a ``timeout`` that is absent, not a whole number or not above zero."""
    if method != "GET" or SYNC_PATH.search(path) is None:
        return None
    try:
        timeout = int(query.get("timeout", "0"))
    except ValueError:
        return None
    return timeout if timeout > 0 else None


def upstream_query(query, since, timeout_milliseconds):
    """The query of an ask to the server: the client's, with ``since`` (dropped when ``None``) and ``timeout``."""
    asked = {key: value for key, value in query.items() if key not in ("since", "timeout")}
    if since is not None:
        asked["since"] = since
    asked["timeout"] = str(timeout_milliseconds)
    return asked


def document_of(status, payload):
    """The answer's JSON object when it is a 200 with one, else ``None``."""
    if status != 200:
        return None
    try:
        document = json.loads(payload)
    except ValueError:
        return None
    return document if isinstance(document, dict) else None


def has_news(document):
    """Whether a sync answer carries anything for the client beyond its token and key counts.

    A room in any section counts when any ``events`` list in it is non-empty; ``presence``, ``account_data`` and
    ``to_device`` when their ``events`` are; ``device_lists`` when ``changed`` or ``left`` is. Any other member that is
    present and not empty counts too, so an answer the listener does not understand is never swallowed.
    """
    for key, value in document.items():
        if key in QUIET_MEMBERS or _is_empty_value(value):
            continue
        if key == "rooms" and isinstance(value, dict):
            if any(_room_has_events(room) for section in value.values() if isinstance(section, dict) for room in section.values()):
                return True
        elif key in EVENT_MEMBERS and isinstance(value, dict):
            if not _is_empty_value(value.get("events")):
                return True
        elif key == "device_lists" and isinstance(value, dict):
            if not _is_empty_value(value.get("changed")) or not _is_empty_value(value.get("left")):
                return True
        else:
            return True
    return False


def with_next_batch(document, since):
    """The answer's bytes with ``next_batch`` replaced by ``since``."""
    document["next_batch"] = since
    return json.dumps(document, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def _room_has_events(room):
    if isinstance(room, dict):
        return any(
            (key == "events" and not _is_empty_value(value)) or (key != "events" and _room_has_events(value))
            for key, value in room.items()
        )
    return False


def _is_empty_value(value):
    return value is None or (isinstance(value, (dict, list, str)) and len(value) == 0)
