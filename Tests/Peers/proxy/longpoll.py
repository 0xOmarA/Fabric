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
The listeners of one tenant (or of one upstream, for listeners without a tenant) share the choices, as they share
``Writes``: the app and the agent sync one account with one token through listeners of their own, and a poll the agent
abandoned at a yield stays parked at its listener while the app syncs. Its asks after each of the app's writes carry
the app's ``online``; with a choice of its listener's own they would set the agent's ``offline`` again, each such
write is news for the app's next poll, and its answer is a write that makes the parked poll ask again, without end.

**Presence the client filtered out.** A client whose filter asks for no presence (``excludes_presence``: Fabric's
agent, skeleton and snapshot filters send ``"presence": {"types": []}``) gets every ``/sync`` answer without its
``presence``, and presence alone is no news for it. tuwunel 1.9.3 reads only a presence filter's ``senders`` and
``not_senders`` (``matches_user_id``), so it sends such a client presence anyway, the user's own among it, and it
writes the user's own presence again at a ``/sync`` once the last write is 30 s old in real time
(``maybe_ping_presence``). Passed on, that refresh would answer a parked poll at a moment set by how long the run took,
not by the test. A client whose filter keeps presence gets it as the server sent it.

So the number of ``/sync`` requests a client makes depends only on its own events and the test's advances: another
tenant's activity on a shared server can neither end a long poll early nor change the token it returns.

**Parked.** While it waits for the timeout the request is a sleeper on the listener's clock (its deadline is taken
when the request comes, after any request delay or freeze, so an advance while an ask is out still counts), and it
counts as parked (``Park``) only while the server's last empty answer to it was built after every write the server
had answered so far, so that only a write the server answers later can end it. An answer with news the server gives a
long poll leaves for the listener a while after the write that made the news, which the server answered first (it
writes before it answers): a sign-in's key uploads and account data answer the user's own parked polls so (CR-W13-161).
So the listeners count the server's answers to requests that may write (``Writes``, one count for the listeners of a
tenant, or of an upstream when they have none, ``may_write``), the first ask of a virtual long poll among them (the
server applies the request's ``set_presence`` there, before it builds the answer), and ``note_write`` counts a write
the test made straight at the server. An empty answer parks the poll only when no write was answered while its ask was
out (one answered meanwhile may be missing from it; for the first ask, no write but its own), and a write answered
while it is parked ends the park and makes the listener ask the server again with the client's query and
``timeout=0``: an answer with news goes to the client as it is, an empty one parks the poll again (CR-W13-165). The
long upstream ask stays out meanwhile. So while a settle reads every open request parked, no answer with news is on
its way to a parked poll for a write any listener of the tenant carried or the test noted. Any news counts, presence
included: tuwunel 1.9.3 wakes no long poll for presence alone, but the listener answers as a server that wakes one for
every kind of news. Not counted: a write a counterpart makes at the server on its own, and the presence refresh
tuwunel makes at a ``/sync`` of the listener's own once the user's presence is 30 s old in real time
(``maybe_ping_presence``): counting the listener's own asks would make two parked polls ask again for each other
without end. A client whose filter asks for no presence never sees that refresh (**Presence the client filtered out**).

A request without ``since`` (an initial sync) is handled the same way, except that the listener asks again without
``since`` too (an answer from a token would not be the initial sync the client asked for) and its last answer keeps the
server's ``next_batch``: there is no token to keep.
"""

import asyncio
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


class Writes:
    """How many answers the server gave to requests that may have written news for a user of the listeners sharing
    the count: a tenant's listeners, or those of an upstream that have no tenant (``ProxyHost.writes_for``). The
    server makes a write's news visible before it answers the request that wrote it, so an ask a listener sends after
    the count moved sees that news; one out while it moved may not. ``answered`` wakes the ``beyond`` waiters and calls
    every watcher (the listeners' ``Changes.notify``), so a waiting command sees the parks the write ended."""

    def __init__(self):
        self.count = 0
        self._waiters = set()
        self._watchers = set()

    def answered(self):
        """Counts one answer to a request that may have written."""
        self.count += 1
        waiters, self._waiters = self._waiters, set()
        for waiter in waiters:
            if not waiter.done():
                waiter.set_result(None)
        for watcher in list(self._watchers):
            watcher()

    async def beyond(self, count):
        """Returns once the count moved past ``count`` (at once when it already did)."""
        while self.count == count:
            waiter = asyncio.get_running_loop().create_future()
            self._waiters.add(waiter)
            try:
                await waiter
            finally:
                self._waiters.discard(waiter)

    def watch(self, watcher):
        """Calls ``watcher`` at every answer from now on."""
        self._watchers.add(watcher)

    def unwatch(self, watcher):
        self._watchers.discard(watcher)


class Park:
    """Whether a virtual long poll is parked: waiting on something only the test ends. It holds from the server's empty
    answer to an ask sent with no write answered while it was out (``confirm``, at the count of ``writes`` then) until
    the next write answered (the count moves on) or an ask that answers with news or an error (``ended``): in between,
    only a write the server answers later (the test's stimulus) or the clock reaching the poll's deadline ends it.
    Before that answer it does not hold, since the server may already be sending news. ``notify`` wakes the listener's
    waiting commands when it changes."""

    def __init__(self, writes, notify):
        self._writes = writes
        self._notify = notify
        # The write count the park was confirmed at, ``None`` while it is not.
        self._confirmed = None

    def holds(self):
        """Whether the server's last empty answer was built after every write it had answered so far."""
        return self._confirmed is not None and self._confirmed == self._writes.count

    def confirm(self, count):
        """An empty answer with no write answered since its ask went out but those up to ``count``: parked until the
        count moves past it."""
        self._confirmed = count
        self._notify()

    def ended(self):
        """An ask answered with news or an error: the long poll goes on to answer the client and is no longer parked."""
        self._confirmed = None
        self._notify()

    async def doubted(self):
        """Returns once a write was answered after the park was confirmed: its news may be on its way."""
        await self._writes.beyond(self._confirmed)


# The methods that write nothing at a server (HTTP's safe methods). The client-server API keeps them so, except that
# ``GET /sync`` applies its ``set_presence``.
SAFE_METHODS = ("GET", "HEAD", "OPTIONS")


def may_write(method, path):
    """Whether a request may write news at the server: any but a safe method, and every ``/sync``."""
    return method not in SAFE_METHODS or SYNC_PATH.search(path) is not None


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
    """The presence each access token last set at the server, so the later asks of the listeners that share it (a
    tenant's, ``ProxyHost.presence_for``) do not set an older one.

    A client's ``/sync`` sets its ``set_presence`` (``online`` when absent) once, when the request reaches the server;
    tuwunel 1.9.3 applies it to the request's device at every ``/sync`` it answers (``maybe_ping_presence``, before it
    waits). The listener asks the server more than once for one request (an empty answer swallowed, news from a later
    token, the timeout, a torn answer), so an ask that repeated the request's own ``set_presence`` would undo a choice
    the client made meanwhile: a ``PUT /presence/{userId}/status`` (the user chose away) or a later ``/sync`` with
    another ``set_presence``. Each ask instead carries the token's latest choice, recorded when the request that makes
    it reaches any listener sharing the choices (and taken back when the server refuses it), so a request nothing
    overtook asks exactly as the client did and every ask sent after a choice arrived carries it.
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


# The type of every presence event (spec ``m.presence``), which a presence filter's ``types`` and ``not_types`` name.
PRESENCE_TYPE = "m.presence"


def excludes_presence(query):
    """Whether the ``/sync`` request of ``query`` asks for no presence: its ``filter`` is an inline JSON filter whose
    ``presence`` lists ``types`` none of which matches ``m.presence``, or ``not_types`` one of which does (spec
    ``filter.yaml``, ``EventFilter``: ``*`` matches any run of characters, an empty ``types`` matches nothing). A
    request without a filter, a filter ID, or a filter the listener cannot read keeps presence as far as the listener
    knows: ``False``."""
    text = query.get("filter")
    if text is None:
        return False
    try:
        document = json.loads(text)
    except ValueError:
        return False
    presence = document.get("presence") if isinstance(document, dict) else None
    if not isinstance(presence, dict):
        return False
    types = presence.get("types")
    if isinstance(types, list) and not any(_type_matches(pattern, PRESENCE_TYPE) for pattern in types):
        return True
    not_types = presence.get("not_types")
    return isinstance(not_types, list) and any(_type_matches(pattern, PRESENCE_TYPE) for pattern in not_types)


def _type_matches(pattern, event_type):
    """Whether a filter's type ``pattern`` matches ``event_type``, each ``*`` matching any run of characters."""
    if not isinstance(pattern, str):
        return False
    return re.fullmatch(".*".join(re.escape(part) for part in pattern.split("*")), event_type) is not None


def without_presence(document):
    """The answer's bytes without its ``presence``."""
    document.pop("presence", None)
    return json.dumps(document, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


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
