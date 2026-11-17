"""B29. A conversation whose newest stretch is only joins and profile changes shows one set of rows and stays still.

The owner's report of 2026-11-16, 21:13: opened fresh, with nothing arriving, the message list of such a conversation
swapped about three times a second between "two screens of messages ending at a folded line" and "one folded line"
until he left it, and the Mac's log showed AppKit's "Running new animation" every 66 ms for as long. The cause was the
window of the conversation: counted in stored events, the newest 400 folded to one line, the list asked for older
rows, the window moved back and dropped that line, and the list, now at the end of a window short of the newest rows,
asked for newer ones (fixed on develop 2026-11-17, 01:43; the window tests reproduce it with generated data).

Seeded while the app runs, so its store holds every event of the stretch in order (its live sync takes 20 events at a
time; the row sends 10, then waits for the app's next `/sync` through its recording proxy before the next ten):
- a room of 60 ordinary messages, then 450 joins and profile changes of ten people (more than one window's 400 stored
  events), nothing after them;
- a second room whose thread has 150 replies, then 450 thread events that draw nothing (an unknown state event that
  names the thread, which the timeline hides).
The app is then quit and launched again, so both open fresh from the store. Each is opened from another conversation,
and once the list has shown the same rows for a second, it is read by Accessibility every half second for five
seconds: the same first and last row and the same scroll bar value every time; and the test copy's log over those
seconds holds no run of AppKit's animation lines (the fault logged fifteen a second). A watch of fewer than three reads
proves nothing and is not met. Every read is timed; one slower than ten seconds, or one the driver gives up on, is
reported with how late the test copy's timer frames ran meanwhile (its log line for a frame more than 250 ms late), so
a window that stood still is told apart from a slow read under load. The thread is opened with its
root's Reply in Thread and its card is read the same way. What the proxy saw the app ask meanwhile is noted.

Not here: the rows at a window's ends ("Older messages", "Newer messages"), which need a stretch longer than the
window's cap of 10,000 stored events; seeding and syncing that many costs minutes of server calls, so the window tests
(`WindowEdgeRowTests`, a cap of 500) carry them.
"""

from __future__ import annotations

import secrets
import subprocess
import time
from datetime import datetime
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import rows_b6 as b6
import rows_b7 as b7
import steps
from kit import Fail, Row, row

# The ordinary messages before the stretch.
OLDER = 60
# The people whose joins and profile changes make the stretch, and how many events it holds in all.
PEOPLE = 10
STRETCH = 450
# The thread's replies, then the thread events that draw nothing.
REPLIES = 150
HIDDEN = 450
# Events sent before the row waits for the app's next sync (its live sync takes 20 at a time).
BURST = 10
# How long the list is read, and how often.
WATCH = 5.0
SAMPLE = 0.5
# Fewer reads than this in the watch prove nothing: the check is not met.
LEAST_READS = 3
# A read that takes longer than this is reported with how late the app's timer frames ran meanwhile.
SLOW_READ = 10.0
# The test copy's line for a timer frame that ran late (TimerFrameSource.noteLateness): the main thread was busy.
LATE_FRAME = "a timer frame ran"
# AppKit's line for each animation it starts, and how many of them five quiet seconds may hold.
ANIMATION = "Running new animation"
QUIET_ANIMATIONS = 10
# The words of a gap row while history is missing (L10n timelineGapLoad, timelineGapLoading).
GAP_WORDS = ("Load missing messages", "Loading messages…")


def wait_for_sync(t: Row, proxy: b7.Recorder, since: int, what: str) -> None:
    """Waits until the app asks `/sync` again after request number `since`: the answer holding what was sent before
    reached it, so the next events start a new answer."""
    t.wait(f"the app's next /sync after {what}", lambda: len(proxy.asked("/sync", since)) > 0, 60, interval=0.1)


def send_paced(t: Row, proxy: b7.Recorder, sends: List[Callable[[], Any]], what: str) -> None:
    """Runs `sends` BURST at a time, each burst followed by the app's next `/sync`."""
    for start in range(0, len(sends), BURST):
        mark = len(proxy.seen)
        for send in sends[start:start + BURST]:
            send()
        wait_for_sync(t, proxy, mark, f"{what} {start + 1} to {min(start + BURST, len(sends))}")


def set_state(user: matrix.User, room: str, kind: str, key: str, content: Dict[str, Any]) -> None:
    user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/{kind}/{matrix.quote(key)}", content)


def thread_relation(root: str) -> Dict[str, Any]:
    return {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}


def scroll_value(app: kit.App, table_path: str) -> Optional[str]:
    """The value of the vertical scroll bar of the scroll area holding the table at `table_path`; None when it shows
    none (the rows fit)."""
    tree = app.tree()
    areas = [n for n in tree if n["role"] == "AXScrollArea" and table_path.startswith(n["path"] + "/")]
    if not areas:
        return None
    area = max(areas, key=lambda n: n["path"].count("/"))["path"]
    bars = [n for n in tree if n["role"] == "AXScrollBar" and n["path"].startswith(area + "/")]
    values = [str(n.get("value")) for n in bars if n.get("value") is not None]
    return values[0] if values else None


def transcript_sample(app: kit.App) -> Tuple[str, str, Optional[str], int]:
    """The conversation's list as Accessibility reads it now: its first and last row's words, its scroll bar's value,
    and how many rows it lists."""
    texts = b7.transcript_texts(app)
    table = b7.transcript(app.tree())
    return (texts[0] if texts else "", texts[-1] if texts else "", scroll_value(app, table) if table else None, len(texts))


def card_sample(app: kit.App) -> Tuple[str, str, Optional[str], int]:
    """The thread card's list, read the same way."""
    words = b6.card_words(app)
    card = b6.thread_card(app)
    tree = app.tree()
    table = next((n["path"] for n in tree if card and n["role"] == "AXTable" and n["path"].startswith(card["path"] + "/")), None)
    return (words[0] if words else "", words[-1] if words else "", scroll_value(app, table) if table else None, len(words))


def latest_frame(t: Row, app: kit.App, start: datetime, end: datetime) -> str:
    """How late the test copy's timer frames ran between `start` and `end`, from its log: the largest lateness it
    logged, or that none ran later than the logged limit (250 ms), so the main thread never stood still that long."""
    entries = t.log(f'processIdentifier == {app.pid} AND eventMessage CONTAINS "{LATE_FRAME}"', since=start)
    stop = end.strftime("%Y-%m-%d %H:%M:%S.%f")
    late = [int(e["eventMessage"].split(LATE_FRAME, 1)[1].split()[0]) for e in entries
            if e.get("timestamp", "")[:26] <= stop and e["eventMessage"].split(LATE_FRAME, 1)[1].split()[0].isdigit()]
    if not late:
        return "no timer frame of the app ran more than 250 ms late meanwhile (its main thread kept running)"
    return f"the app's timer frames ran up to {max(late)} ms late meanwhile ({len(late)} late frames: its main thread stood still)"


def timed_read(t: Row, app: kit.App, what: str, read: Callable[[], Any], durations: List[float]) -> Any:
    """Runs `read`, adds how long it took to `durations`, and reports a read slower than SLOW_READ seconds with how
    late the app's timer frames ran meanwhile; a read the driver gave up on fails the row with the same evidence."""
    start = datetime.now()
    began = time.monotonic()
    try:
        value = read()
    except subprocess.TimeoutExpired as expired:
        took = time.monotonic() - began
        durations.append(took)
        raise Fail(f"{what}: a read of the app's window did not answer in {took:.0f} s ({expired.cmd}); "
                   f"{latest_frame(t, app, start, datetime.now())}") from None
    took = time.monotonic() - began
    durations.append(took)
    if took > SLOW_READ:
        t.note(f"{what}: a read took {took:.1f} s; {latest_frame(t, app, start, datetime.now())}")
    return value


def holds_still(t: Row, app: kit.App, proxy: b7.Recorder, what: str, read: Callable[[], Tuple[str, str, Optional[str], int]]) -> None:
    """Waits until `read` gives the same answer twice a second apart, then reads it every SAMPLE seconds for WATCH
    seconds: every answer must be the same, there must be at least LEAST_READS of them (fewer prove nothing and the
    check is not met), and the test copy's log over those seconds must hold fewer than QUIET_ANIMATIONS of AppKit's
    animation lines. Notes how long each read took (a slow one with how late the app's frames ran) and what the app
    asked the server meanwhile."""
    seen: Dict[str, Any] = {"last": None}
    durations: List[float] = []

    def settled() -> bool:
        now = timed_read(t, app, what, read, durations)
        same = now == seen["last"] and now[3] > 0
        seen["last"] = now
        return same

    try:
        t.wait(f"{what}: the same rows a second apart", settled, 20, interval=1.0)
    except Fail:
        raise Fail(f"{what}: the list never showed the same rows a second apart in 20 s (last read {seen['last']})") from None
    start = datetime.now()
    mark = len(proxy.seen)
    samples: List[Tuple[str, str, Optional[str], int]] = []
    began = time.monotonic()
    watched: List[float] = []
    while time.monotonic() - began < WATCH:
        samples.append(timed_read(t, app, what, read, watched))
        time.sleep(SAMPLE)
    if not samples:
        raise Fail(f"{what}: NOT MET: no read in {WATCH:.0f} s")
    asked = [line for line in proxy.seen[mark:] if "/sync" not in line]
    animations = t.log(f'processIdentifier == {app.pid} AND eventMessage CONTAINS "{ANIMATION}"', since=start)
    distinct = sorted(set(samples), key=samples.index)
    t.note(f"{what}: {len(samples)} reads over {WATCH:.0f} s, {len(distinct)} different: first {distinct[0][0][:80]!r}, "
           f"last {distinct[0][1][:80]!r}, scroll bar {distinct[0][2]}, {distinct[0][3]} rows; {len(animations)} animation "
           f"lines in the log; the app asked the server {len(asked)} times besides /sync{': ' + ', '.join(asked[:5]) if asked else ''}")
    t.note(f"{what}: reads took {', '.join(f'{d:.1f}' for d in durations + watched)} s (settling, then the watch)")
    problems = []
    if len(samples) < LEAST_READS:
        problems.append(f"{what}: NOT MET: {len(samples)} reads in {WATCH:.0f} s, fewer than {LEAST_READS}, prove nothing "
                        f"(the reads took {', '.join(f'{d:.1f}' for d in watched)} s)")
    if len(distinct) > 1:
        problems.append(f"{what}: the list changed with nothing arriving: {len(distinct)} different reads in {WATCH:.0f} s "
                        f"({'; '.join(f'first {d[0][:60]!r}, last {d[1][:60]!r}, scroll {d[2]}, {d[3]} rows' for d in distinct[:4])})")
    if len(animations) >= QUIET_ANIMATIONS:
        problems.append(f"{what}: {len(animations)} lines of “{ANIMATION}” in {WATCH:.0f} quiet seconds")
    if problems:
        raise Fail(" | ".join(problems))


def open_from(t: Row, app: kit.App, other: str, name: str) -> None:
    """Opens `other`, then `name`, as a person coming from another conversation does."""
    for room in (other, name):
        steps.wait_shows_anywhere(t, app, room, 60)
        app.select(f"role=AXCell;label={room}")
        steps.wait_open(t, app, room, 30)


@row("B29", "A conversation whose newest stretch is only joins and profile changes shows one set of rows and stays still",
     unlocked=True)
def b29(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    people = [server.register(f"person{index}") for index in range(PEOPLE)]
    proxy = b7.Recorder(t, server.port)
    app = t.launch(agent=False)
    steps.sign_in(t, app, b7.Through(proxy.url), alice)
    tag = secrets.token_hex(2)
    other, folded, threaded = f"Other room {tag}", f"Folded room {tag}", f"Thread room {tag}"
    steps.open_room(t, app, alice, bob, other)

    room = bob.create_room(folded, invite=[alice.user_id] + [p.user_id for p in people])
    alice.join(room)
    steps.wait_shows_anywhere(t, app, folded, 60)
    last_message = f"the last message before the stretch {tag}"
    bodies = [f"message {index} before the stretch {tag}" for index in range(OLDER - 1)] + [last_message]
    send_paced(t, proxy, [lambda body=body: bob.send_text(room, body) for body in bodies], "messages")
    sends: List[Callable[[], Any]] = [lambda p=p: p.join(room) for p in people]
    for change in range(STRETCH - PEOPLE):
        person = people[change % PEOPLE]
        sends.append(lambda p=person, change=change: set_state(
            p, room, "m.room.member", p.user_id, {"membership": "join", "displayname": f"Person {change % PEOPLE} name {change}"}))
    send_paced(t, proxy, sends, "joins and profile changes")
    t.note(f"“{folded}”: {OLDER} messages, then {STRETCH} joins and profile changes of {PEOPLE} people, nothing after")

    thread_room = bob.create_room(threaded, invite=[alice.user_id])
    alice.join(thread_room)
    steps.wait_shows_anywhere(t, app, threaded, 60)
    root_text = f"the thread that ends in nothing {tag}"
    root = bob.send_text(thread_room, root_text)
    replies = [lambda index=index: bob.call(
        "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(thread_room)}/send/m.room.message/{secrets.token_hex(8)}",
        {"msgtype": "m.text", "body": f"reply {index} {tag}", "m.relates_to": thread_relation(root)}) for index in range(REPLIES)]
    send_paced(t, proxy, replies, "thread replies")
    markers = [lambda index=index: set_state(bob, thread_room, "org.example.marker", f"marker {index}",
                                             {"m.relates_to": thread_relation(root)}) for index in range(HIDDEN)]
    send_paced(t, proxy, markers, "thread events that draw nothing")
    t.note(f"“{threaded}”: a thread of {REPLIES} replies, then {HIDDEN} thread events of a kind the timeline hides")

    # The first opening lets the app fill any gap its syncs left (none is expected: the sends were paced), so the
    # store holds both stretches in order before the fresh opening below.
    open_from(t, app, other, folded)
    t.wait(f"“{folded}” with no gap row", lambda: not any(w in s for s in b7.transcript_texts(app) for w in GAP_WORDS), 120)
    app.quit()
    app = t.launch(agent=False)
    t.note("the app quit and launched again on the same data folder: both conversations open fresh from its store")
    try:
        open_from(t, app, other, folded)
        t.wait(f"the last message before the stretch in “{folded}”",
               lambda: any(last_message in text for text in b7.transcript_texts(app)) or None, 60)
        holds_still(t, app, proxy, f"“{folded}”", lambda: transcript_sample(app))
        open_from(t, app, other, threaded)
        way = b6.reply_in_thread(t, app, root_text)
        t.note(f"the thread card opened through {way}")
        t.wait("a reply in the thread card", lambda: any(f"reply {REPLIES - 1} {tag}" in w for w in b6.card_words(app)) or None, 60)
        holds_still(t, app, proxy, "the thread card", lambda: card_sample(app))
    except Fail as failure:
        raise Fail(f"{failure} (the window's tree then: {b7.dump_tree(t, app, 'failure')})") from None
