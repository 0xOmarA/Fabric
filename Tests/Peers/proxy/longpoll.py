"""The virtual long poll of a listener: ``/sync`` long polls end on the listener's clock, not the server's.

A listener opened with ``long_poll: virtual`` answers a ``GET /sync`` that carries a ``timeout`` above zero itself:

* It first asks the server with the client's query and ``timeout=0``: an answer with news for the user
  (``has_news``), or an error, goes to the client as it is (news the server already had when the request came).
* After an empty one it asks the server with the same query but a long upstream ``timeout``
  (``UPSTREAM_TIMEOUT_MILLISECONDS``), so the server answers at once when something for the user arrives and
  otherwise holds the request.
* An answer with news to the client's own ``since`` goes to the client as it is. An empty one (the server's own
  timeout, or a wakeup with nothing for this user) is swallowed and the server is asked again from its
  ``next_batch``; after ``EMPTY_ANSWER_LIMIT`` empty answers in one long poll the listener stops asking (a server
  that answers every long poll at once must not make it ask in a loop) and only waits for the timeout.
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

**Torn answers.** tuwunel 1.9.3 retires an event's count and wakes the long polls waiting for it in ``append_pdu``,
and sets the room's current state only afterwards (``build_and_append_pdu``'s ``set_room_state``). An answer built in
between carries the new state event in its timeline and, in ``state_after``, the room's state from before it (the
state of the room's last event falls back to the room's current state, ``shortstatehash_after``): the state the event
replaced, or no change at all (seen 2026-11-03: an unban in the timeline with the ban in ``state_after``, a ban with an
empty ``state_after``). A client that follows MSC4222 keeps that older state, and the stream never sends the room's
state again. The more tenants write to a shared server, the more often an answer lands in that window, but a server
of a test's own has it too (seen for a guest's join). So every ``/sync`` answer of every listener (long polls virtual
or forwarded, catch-ups and initial syncs alike) is checked before it goes to the client: an answer ``torn`` finds (a room's ``state_after`` does not hold the last state event its
timeline has under some type and state key) is asked again with the client's own query and ``timeout=0``, at most
``TORN_ANSWER_LIMIT`` times, and the first answer that is not torn goes to the client. Nothing waits on a clock for it: the ask after a torn answer reaches the server after the room's state was
set, and the limit only stops a server that keeps answering torn (one whose state resolution rejected a timeline
event) from being asked in a loop; its last answer then goes to the client as it is.

**Presence.** Every ask carries the presence the client's token chose last (``PresenceChoices``), not the
``set_presence`` of the request it serves: tuwunel applies ``set_presence`` at every ``/sync`` it answers, while a
client's request applies it once, when it starts, so an ask that repeated a long poll's ``online`` after the user
chose away would make the user online again. Until something else chooses, the latest choice is the request's own.

So the number of ``/sync`` requests a client makes depends only on its own events and the test's advances: another
tenant's activity on a shared server can neither end a long poll early nor change the token it returns. While it
waits for the timeout the request is a sleeper on the listener's clock, and it counts as parked (``Park``) only from
the moment the server answered an ask of it with no news: an answer the server gives a request it has news for is on
its way to the listener a while after the request came, so a long poll counted as parked from its start would let a
settle end with news that already existed still in transit (found in CR-W13-161, changed in CR-W13-165). Its
deadline is taken when the request comes (after any request delay or freeze), so an advance while the first ask is
out still counts.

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
# How many times a torn answer is asked again before the last one goes to the client as it is.
TORN_ANSWER_LIMIT = 8
# The members of a room in a sync answer that hold the room's state after its timeline (MSC4222, stable and unstable).
STATE_AFTER_MEMBERS = ("state_after", "org.matrix.msc4222.state_after")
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


class Park:
    """Whether a virtual long poll is parked: waiting on something only the test ends. That holds from the moment the
    server answered one of its asks with no news (``no_news``) until an ask answers with news or an error (``ended``):
    in between, only a write after that answer (the test's stimulus) or the clock reaching the poll's deadline ends it.
    Before the server's first answer it does not hold, since the server may already be sending news. ``notify`` wakes
    the listener's waiting commands at each change."""

    def __init__(self, notify):
        self._told_no_news = False
        self._notify = notify

    def holds(self):
        """Whether the server's last answer to the long poll said it had no news, with no answer since."""
        return self._told_no_news

    def no_news(self):
        """The server answered an ask with nothing for the client: the long poll is parked from now on."""
        self._told_no_news = True
        self._notify()

    def ended(self):
        """An ask answered with news or an error: the long poll goes on to answer the client and is no longer parked."""
        self._told_no_news = False
        self._notify()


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


def upstream_query(query, since, timeout_milliseconds, presence=None):
    """The query of an ask to the server: the client's, with ``since`` (dropped when ``None``) and ``timeout``, and
    with ``set_presence`` set to ``presence`` when that is given and differs from what the client's query sets
    (``PresenceChoices.current``)."""
    asked = {key: value for key, value in query.items() if key not in ("since", "timeout")}
    if since is not None:
        asked["since"] = since
    asked["timeout"] = str(timeout_milliseconds)
    if presence is not None and presence != query.get("set_presence", DEFAULT_PRESENCE):
        asked["set_presence"] = presence
    return asked


# The presence a ``/sync`` request without ``set_presence`` sets (spec: the client is marked online).
DEFAULT_PRESENCE = "online"
PRESENCE_PATH = re.compile(r"/_matrix/client/(r0|v3)/presence/[^/]+/status$")


class PresenceChoices:
    """The presence each access token last set at the server, so the listener's later asks do not set an older one.

    A client's ``/sync`` sets its ``set_presence`` (``online`` when absent) once, when the request reaches the server;
    tuwunel 1.9.3 applies it to the request's device at every ``/sync`` it answers (``maybe_ping_presence``, before it
    waits). The listener asks the server more than once for one request (an empty answer swallowed, news from a later
    token, the timeout, a torn answer), so an ask that repeated the request's own ``set_presence`` would undo a choice
    the client made meanwhile: a ``PUT /presence/{userId}/status`` (the user chose away) or a later ``/sync`` with
    another ``set_presence``. Each ask instead carries the token's latest choice, recorded when the request that makes
    it reaches the listener (and taken back when the server refuses it), so a request nothing overtook asks exactly as
    the client did and every ask sent after a choice arrived carries it.
    """

    def __init__(self):
        self._by_token = {}

    def began(self, context, body):
        """Records the presence the request of ``context`` sets as it goes to the server: a ``GET /sync``'s
        ``set_presence``, a ``PUT /presence/{userId}/status``'s ``presence``. Returns the ``PresenceChoice`` to hand to
        ``answered``, ``None`` for a request that sets none."""
        choice = _presence_set_by(context, body)
        if choice is None:
            return None
        recorded = PresenceChoice(context.token, self._by_token.get(context.token), choice)
        self._by_token[context.token] = choice
        return recorded

    def answered(self, recorded, status):
        """Takes ``recorded`` back when the server refused its request (any status but 200) and nothing chose since."""
        if recorded is None or status == 200 or self._by_token.get(recorded.token) != recorded.choice:
            return
        if recorded.previous is None:
            del self._by_token[recorded.token]
        else:
            self._by_token[recorded.token] = recorded.previous

    def current(self, context):
        """The presence the token last set, ``None`` when it set none through this listener."""
        return self._by_token.get(context.token)


class PresenceChoice:
    """One recorded choice: the token, the choice before it (``None``: none) and the choice."""

    def __init__(self, token, previous, choice):
        self.token = token
        self.previous = previous
        self.choice = choice


def _presence_set_by(context, body):
    if context.token is None:
        return None
    if context.method == "GET" and SYNC_PATH.search(context.path) is not None:
        return context.query.get("set_presence", DEFAULT_PRESENCE)
    if context.method != "PUT" or PRESENCE_PATH.search(context.path) is None:
        return None
    try:
        document = json.loads(body)
    except ValueError:
        return None
    if isinstance(document, dict) and isinstance(document.get("presence"), str):
        return document["presence"]
    return None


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


def torn(document, every_state_type=False):
    """Whether a sync answer was built while the server had appended a state event but not yet set the room's state:
    some room of ``rooms.join`` or ``rooms.leave`` that carries ``state_after`` (MSC4222: the state at the end of the
    timeline, every state change since the client's token included) does not end where its timeline ends. For the
    last state event of the timeline under each type and state key, ``state_after`` lists another event under that key
    (the state the timeline replaced), or lists none where the answer's filter keeps the key: an ``m.room.member``
    event always (every client filter the listener serves keeps member events in the state, and a changed member is
    always in the delta), any other type only when ``every_state_type`` says the client's state filter keeps every
    type (``keeps_every_state_type``): a filter that restricts types or senders may leave the key out, so its absence
    then proves nothing. tuwunel 1.9.3 answers in its window with the key left out as well as with the replaced
    event, and with ``"state_after": {}``, for a power level, a canonical alias or a room's creation state as for a
    member; a client that keeps every type would keep the older state for good."""
    rooms = document.get("rooms")
    if not isinstance(rooms, dict):
        return False
    for section in ("join", "leave"):
        entries = rooms.get(section)
        if not isinstance(entries, dict):
            continue
        for room in entries.values():
            if isinstance(room, dict) and _room_is_torn(room, every_state_type):
                return True
    return False


def _room_is_torn(room, every_state_type):
    after = _state_after(room)
    if after is None:
        return False
    timeline = room.get("timeline")
    events = timeline.get("events") if isinstance(timeline, dict) else None
    if not isinstance(events, list):
        return False
    last = {}
    for event in events:
        if isinstance(event, dict) and isinstance(event.get("state_key"), str):
            last[(event.get("type"), event["state_key"])] = event.get("event_id")
    for key, event_id in last.items():
        if key in after:
            if after[key] != event_id:
                return True
        elif every_state_type or key[0] == "m.room.member":
            return True
    return False


# The members of a room state filter that can leave a state event out of ``state_after`` (spec ``filter.yaml``,
# ``StateFilter``): its types and senders, ``contains_url`` and ``limit``. ``lazy_load_members`` and
# ``include_redundant_members`` concern member events only, which ``torn`` checks under every filter.
STATE_FILTER_RESTRICTIONS = ("types", "not_types", "senders", "not_senders", "contains_url", "limit")


def keeps_every_state_type(query):
    """Whether the ``/sync`` request of ``query`` keeps every state event in ``state_after``: its ``filter`` is an
    inline JSON filter (Fabric sends its filters inline, never uploaded) whose ``room.state`` has none of
    ``STATE_FILTER_RESTRICTIONS``, an empty ``not_types`` and ``not_senders`` aside. A request without a filter keeps
    every type too. A filter ID, or a filter the listener cannot read, may restrict anything: ``False``."""
    text = query.get("filter")
    if text is None:
        return True
    try:
        document = json.loads(text)
    except ValueError:
        return False
    if not isinstance(document, dict):
        return False
    room = document.get("room", {})
    state = room.get("state", {}) if isinstance(room, dict) else None
    if not isinstance(state, dict):
        return False
    for member in STATE_FILTER_RESTRICTIONS:
        if member not in state:
            continue
        if member in ("not_types", "not_senders") and state[member] == []:
            continue
        return False
    return True


def _state_after(room):
    """The room's ``state_after`` as a map from type and state key to event ID, or ``None`` when it has none. A
    ``state_after`` without ``events`` lists no change (tuwunel leaves an empty list out: ``"state_after": {}``)."""
    for member in STATE_AFTER_MEMBERS:
        state = room.get(member)
        events = state.get("events", []) if isinstance(state, dict) else None
        if isinstance(events, list):
            return {
                (event.get("type"), event.get("state_key")): event.get("event_id")
                for event in events
                if isinstance(event, dict) and isinstance(event.get("state_key"), str)
            }
    return None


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
