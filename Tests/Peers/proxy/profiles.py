"""Proxy profiles: whole-server behaviours applied to every JSON response.

A profile is a dictionary with a ``name`` and its parameters. Several can be active; they apply in the
order they were set.

* ``spec-minimum``: every omissible optional field removed (``spec_minimum.py``); ``use_state_after`` is
  dropped from ``/sync`` requests, so the server falls back to ``state``.
* ``lazy-everywhere``: membership events for users who sent none of the response's timeline events are
  removed from state, in every room, encrypted ones included.
* ``hostile``: duplicated events, rooms listed in two sections, timestamps in the far future and malformed
  items spliced into timelines.
* ``skewed-age``: ``unsigned.age`` and ``origin_server_ts`` shifted, and optionally the ``Date`` header, the
  way clock skew between federated servers shows up on tuwunel.

A listener that answers server time from its virtual clock (``set_server_time``) rewrites ``unsigned.age`` with
``virtual_ages`` and takes the ``Date`` from its clock before any profile applies, so ``skewed-age`` shifts and
``spec-minimum`` omits on top of the virtual values.
"""

import copy
import email.utils

import spec_minimum

PROFILE_NAMES = ("spec-minimum", "lazy-everywhere", "hostile", "skewed-age")

MALFORMED_ITEMS = [
    {"content": {}, "sender": "@malformed:fabric.test"},
    42,
    None,
    "not an event",
    {
        "type": "m.room.message",
        "event_id": "$malformed-content",
        "sender": "@malformed:fabric.test",
        "origin_server_ts": 1,
        "content": "not an object",
    },
    {
        "type": "m.room.message",
        "event_id": "$long-sender",
        "sender": "@" + "x" * 300 + ":fabric.test",
        "origin_server_ts": 1,
        "content": {"msgtype": "m.text", "body": "poison"},
    },
]

TEN_YEARS_MS = 10 * 365 * 24 * 3600 * 1000


class ProfileError(ValueError):
    """An unknown profile or a parameter of the wrong shape."""


def validate(profile):
    name = profile.get("name")
    if name not in PROFILE_NAMES:
        raise ProfileError(f"unknown profile {name!r}; known: {', '.join(PROFILE_NAMES)}")


def rewrite_request(profiles, method, path, query):
    """The query as forwarded upstream."""
    if any(profile["name"] == "spec-minimum" for profile in profiles) and path.endswith("/sync"):
        return {key: value for key, value in query.items() if key != "use_state_after"}
    return query


def rewrite_document(profiles, context, document):
    """The response document after every active profile."""
    for profile in profiles:
        name = profile["name"]
        if name == "spec-minimum":
            operation = context.spec.find(context.method, context.path)
            if operation is not None:
                document = spec_minimum.prune(context.spec, operation, document)
        elif name == "lazy-everywhere":
            document = _lazy_everywhere(document)
        elif name == "hostile":
            document = _hostile(document, profile)
        elif name == "skewed-age":
            document = _skew(document, profile)
    return document


def rewrite_date_header(profiles, date):
    """The ``Date`` header value ``date`` (the server's, or the listener clock's when the server sent none or the
    listener answers server time from its clock) after ``skewed-age`` profiles with a date shift; ``None`` when they
    leave it unchanged."""
    shift = sum(
        profile.get("date_shift_seconds") or 0 for profile in profiles if profile["name"] == "skewed-age"
    )
    if not shift:
        return None
    return email.utils.formatdate(email.utils.parsedate_to_datetime(date).timestamp() + shift, usegmt=True)


def rewrite_answer_date(headers, profiles, date_source, clock):
    """Sets the ``Date`` of a forwarded answer in ``headers``, a plain dictionary, after the listener's server time
    (``date_source``: ``server`` or ``virtual_clock``) and ``profiles``. The server's own ``Date`` is found whatever
    the case of its name: aiohttp's C parser names it ``Date``, its pure-Python parser keeps the server's spelling
    (tuwunel sends ``date``), and a missed one would be replaced by ``clock``'s. A ``skewed-age`` date shift starts
    from the server's ``Date`` (``clock``'s when the server sent none or the listener answers server time from it),
    and the result replaces the server's header rather than standing beside it. An answer the profiles and the
    server time leave unchanged keeps its header as it came."""
    names = [name for name in headers if name.lower() == "date"]
    served = headers[names[0]] if names else None
    date = clock.http_date() if date_source == "virtual_clock" or served is None else served
    shifted = rewrite_date_header(profiles, date)
    if shifted is None and date == served:
        return
    for name in names:
        del headers[name]
    headers["Date"] = shifted or date


def virtual_ages(document, clock):
    """``document`` with every ``unsigned.age`` of an event that carries ``origin_server_ts`` replaced by the virtual
    time since the event was sent (``VirtualClock.age_milliseconds``); an event without an age keeps having none."""
    if isinstance(document, dict):
        unsigned = document.get("unsigned")
        timestamp = document.get("origin_server_ts")
        if isinstance(unsigned, dict) and _is_number(unsigned.get("age")) and _is_number(timestamp):
            unsigned["age"] = clock.age_milliseconds(timestamp)
        for value in document.values():
            virtual_ages(value, clock)
    elif isinstance(document, list):
        for item in document:
            virtual_ages(item, clock)
    return document


def _sections(document):
    rooms = document.get("rooms") if isinstance(document, dict) else None
    return rooms if isinstance(rooms, dict) else {}


def _timeline_events(room):
    timeline = room.get("timeline") if isinstance(room, dict) else None
    events = timeline.get("events") if isinstance(timeline, dict) else None
    return events if isinstance(events, list) else []


def _lazy_everywhere(document):
    if not isinstance(document, dict):
        return document
    for room in (_sections(document).get("join") or {}).values():
        senders = {event.get("sender") for event in _timeline_events(room) if isinstance(event, dict)}
        for part in ("state", "state_after"):
            container = room.get(part)
            if isinstance(container, dict) and isinstance(container.get("events"), list):
                container["events"] = [
                    event for event in container["events"] if not _is_unneeded_member(event, senders)
                ]
    if isinstance(document.get("chunk"), list):
        senders = {event.get("sender") for event in document["chunk"] if isinstance(event, dict)}
        if isinstance(document.get("state"), list):
            document["state"] = [event for event in document["state"] if not _is_unneeded_member(event, senders)]
    return document


def _is_unneeded_member(event, senders):
    return (
        isinstance(event, dict) and event.get("type") == "m.room.member" and event.get("state_key") not in senders
    )


def _hostile(document, profile):
    if not isinstance(document, dict):
        return document
    corpus = profile.get("malformed_items", MALFORMED_ITEMS)
    sections = _sections(document)
    for room in (sections.get("join") or {}).values():
        events = _timeline_events(room)
        events.extend(copy.deepcopy(events))
        for event in events:
            if isinstance(event, dict) and isinstance(event.get("origin_server_ts"), int):
                event["origin_server_ts"] += TEN_YEARS_MS
        events.extend(copy.deepcopy(corpus))
    joined = sections.get("join") or {}
    if joined:
        invites = sections.setdefault("invite", {})
        for room_id in joined:
            invites.setdefault(room_id, {"invite_state": {"events": []}})
    return document


def _skew(document, profile):
    age = profile.get("age_shift_ms", 0)
    timestamp = profile.get("timestamp_shift_ms", 0)
    _shift(document, age, timestamp)
    return document


def _shift(node, age, timestamp):
    if isinstance(node, dict):
        unsigned = node.get("unsigned")
        if isinstance(unsigned, dict) and _is_number(unsigned.get("age")):
            unsigned["age"] += age
        if _is_number(node.get("origin_server_ts")):
            node["origin_server_ts"] += timestamp
        for value in node.values():
            _shift(value, age, timestamp)
    elif isinstance(node, list):
        for item in node:
            _shift(item, age, timestamp)


def _is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)
