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
and once the window has drawn the same rows for a second, it is read fully by Accessibility from outside (one walk of
the window: the list's first and last row, its scroll bar's value, its row count), then watched by the app's in-app read
of the rows it draws (`axdrive rows`, B30's read, which costs no walk of every element) every half second for at least
five seconds and until three reads, at most 45, then read fully again: every watch read the same, both full reads the
same, and the test copy's log over the watch holds no run of AppKit's animation lines (the fault logged fifteen a
second). Fewer than three reads prove nothing: not met, with the reads' times. Every read is timed; one slower than ten seconds, or one the driver gives up on, is
reported with how late the test copy's timer frames ran meanwhile (its log line for a frame more than 250 ms late), so
a window that stood still is told apart from a slow read under load. The thread is opened with its
root's Reply in Thread and its card is read the same way. What the proxy saw the app ask meanwhile is noted.

Then a window's ends: the app is launched again with a window cap of CAP stored events (`FABRIC_SUITE_WINDOW_CAP`, a
test copy's setting; the shipped cap is 10,000, which would cost minutes of server calls to reach). The newest CAP events
of the first room are joins and profile changes, so its window cannot reach the messages before them: opened fresh, the
list ends at its top in "Older messages" and holds still. Show Older Messages brings the messages into the same
timeline as the folded activity and leaves the transcript stable, with no "Newer messages" control at its foot.
"""

from __future__ import annotations

import secrets
import subprocess
import time
from datetime import datetime
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import rows_activity_lines as activity
import rows_b6 as b6
import rows_b7 as b7
import rows_b30 as b30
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
# How long the list is watched at least, how often it is read, and how long the watch may last while it has fewer than
# LEAST_READS reads (a slow read under load lengthens the watch; past the ceiling the check is not met).
WATCH = 5.0
SAMPLE = 0.5
WATCH_CEILING = 45.0
# Fewer reads than this in the watch prove nothing: the check is not met.
LEAST_READS = 3
# A read that takes longer than this is reported with how late the app's timer frames ran meanwhile.
SLOW_READ = 10.0
# A full read from outside that takes the driver's messaging timeout (axdrive's AXDRIVE_TIMEOUT, 5 s) or longer may hold
# an answer that timed out: axdrive then leaves that element without children, so its subtree is missing from the read
# and nothing says so (the lead's gate, 2026-11-18: 16.4 s and 17.3 s reads of the thread card lost 10 and 3 of its 172
# elements while the drawn rows stayed the same). Such a read is taken again, at most WHOLE_TRIES times in all.
WHOLE_READ = 5.0
WHOLE_TRIES = 3
# The test copy's line for a timer frame that ran late (TimerFrameSource.noteLateness): the main thread was busy.
LATE_FRAME = "a timer frame ran"
# AppKit's line for each animation it starts, and how many of them five quiet seconds may hold.
ANIMATION = "Running new animation"
QUIET_ANIMATIONS = 10
# The words of a gap row while history is missing (L10n timelineGapLoad, timelineGapLoading).
# The window cap of the third launch (`FABRIC_SUITE_WINDOW_CAP`): the 400 a window reads, under the stretch's 450.
CAP_VARIABLE = "FABRIC_SUITE_WINDOW_CAP"
CAP = 400
# The rows at a window's ends and their buttons (L10n timelineOlderMessages, timelineShowOlderMessages, timelineNewerMessages, timelineShowNewerMessages).
OLDER_ROW, SHOW_OLDER = "Older messages", "Show Older Messages"
NEWER_ROW = "Newer messages"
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


def scroll_value(tree: List[Dict[str, Any]], table_path: str) -> Optional[str]:
    """The value of the vertical scroll bar of the scroll area holding the table at `table_path` in `tree`; None when
    it shows none (the rows fit)."""
    areas = [n for n in tree if n["role"] == "AXScrollArea" and table_path.startswith(n["path"] + "/")]
    if not areas:
        return None
    area = max(areas, key=lambda n: n["path"].count("/"))["path"]
    bars = [n for n in tree if n["role"] == "AXScrollBar" and n["path"].startswith(area + "/")]
    values = [str(n.get("value")) for n in bars if n.get("value") is not None]
    return values[0] if values else None


def transcript_sample(app: kit.App) -> Tuple[str, str, Optional[str], int]:
    """The conversation's list as Accessibility reads it now, from one walk of the window: its first and last row's
    words, its scroll bar's value, and how many rows it lists."""
    tree = app.tree()
    table = steps.conversation_in(tree).table
    texts = [n.get("description") or n.get("title") or n.get("value") for n in tree
             if table and n["path"].startswith(table + "/") and (n.get("description") or n.get("title") or n.get("value"))]
    return (texts[0] if texts else "", texts[-1] if texts else "", scroll_value(tree, table) if table else None, len(texts))


def card_sample(app: kit.App) -> Tuple[str, str, Optional[str], int]:
    """The thread card's list, read the same way from one walk of the window (b6.card_words walks it twice, and the
    sample walked it four times: 6 s a sample on 2026-11-17 while a check compiled beside it)."""
    tree = app.tree()
    card = b6.thread_card_in(tree)
    inside = [n for n in tree if card and n["path"].startswith(card["path"] + "/")]
    words = [" ".join(n.get(k) or "" for k in ("title", "description", "value")).strip()[:100] for n in inside
             if any(n.get(k) for k in ("title", "description", "value"))]
    table = next((n["path"] for n in inside if n["role"] == "AXTable"), None)
    return (words[0] if words else "", words[-1] if words else "", scroll_value(tree, table) if table else None, len(words))


def drawn_rows(app: kit.App, room: str, thread: Optional[str]) -> Tuple[Tuple[str, str, str, Tuple[int, ...], Any], ...]:
    """The rows the indicated conversation or thread draws now, as the app reads them in-app (`axdrive rows`, B30's
    read, which answers from the drawn row views, not a walk of every element): the event, label, cell kind, frame and window
    of each row its list shows."""
    step = "the window's drawn rows read in-app for the watch"
    if step not in app.row.in_app_steps:
        app.row.in_app_steps.append(step)
    return tuple((r.get("event") or "", r.get("label") or "", r.get("kind") or "", tuple(round(v) for v in r.get("frame") or []), r.get("window"))
                 for r in b30.transcript_rows(b30.record_now(app), room, thread) if r.get("shown"))


def watch(read: Callable[[], Any], clock: Callable[[], float] = time.monotonic,
          pause: Callable[[float], None] = time.sleep) -> Tuple[List[Any], List[float], float]:
    """Reads `read` every SAMPLE seconds until it has LEAST_READS reads and WATCH seconds have passed, or until
    WATCH_CEILING seconds have passed: the reads, how long each took, and how long the watch lasted."""
    began = clock()
    samples: List[Any] = []
    durations: List[float] = []
    while True:
        start = clock()
        samples.append(read())
        durations.append(clock() - start)
        lasted = clock() - began
        if (len(samples) >= LEAST_READS and lasted >= WATCH) or lasted >= WATCH_CEILING:
            return samples, durations, lasted
        pause(SAMPLE)


def verdict(what: str, samples: List[Any], durations: List[float], lasted: float) -> List[str]:
    """The problems of a watch: fewer than LEAST_READS reads (they prove nothing: not met), or reads that differ."""
    problems = []
    took = ", ".join(f"{d:.1f}" for d in durations)
    if len(samples) < LEAST_READS:
        problems.append(f"{what}: NOT MET: {len(samples)} reads in {lasted:.0f} s (the watch ends at {WATCH_CEILING:.0f} s), "
                        f"fewer than {LEAST_READS}, prove nothing (the reads took {took} s)")
    distinct = sorted(set(samples), key=samples.index)
    if len(distinct) > 1:
        problems.append(f"{what}: the list changed with nothing arriving: {len(distinct)} different reads in {lasted:.0f} s "
                        f"({'; '.join(str(d)[:200] for d in distinct[:4])})")
    return problems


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


def whole_read(read: Callable[[], Any], clock: Callable[[], float] = time.monotonic, limit: float = WHOLE_READ,
               tries: int = WHOLE_TRIES) -> Tuple[Optional[Any], List[float]]:
    """Runs `read` until one answers in under `limit` seconds, at most `tries` times: a quicker read cannot hold an
    answer the driver timed out on. Returns that read's value, or None when none was quick, and each read's seconds."""
    took: List[float] = []
    for _ in range(tries):
        began = clock()
        value = read()
        took.append(clock() - began)
        if took[-1] < limit:
            return value, took
    return None, took


def holds_still(t: Row, app: kit.App, proxy: b7.Recorder, what: str, full: Callable[[], Tuple[str, str, Optional[str], int]],
                room: str, thread: Optional[str] = None) -> None:
    """Waits until the window's drawn rows (`drawn_rows`, an in-app read) are the same twice a second apart, reads the
    list `full`y from outside (Accessibility, the whole window), watches the drawn rows (`watch`: at least LEAST_READS
    reads over at least WATCH seconds, at most WATCH_CEILING), then reads the list fully again. Every drawn-rows read
    must be the same, both full reads must be the same, and the test copy's log over the watch must hold fewer than
    QUIET_ANIMATIONS of AppKit's animation lines. Notes which read was used, how long each took (a slow one with how
    late the app's frames ran) and what the app asked the server meanwhile."""
    seen: Dict[str, Any] = {"last": None}
    settling: List[float] = []

    def settled() -> bool:
        now = timed_read(t, app, what, lambda: drawn_rows(app, room, thread), settling)
        same = now == seen["last"] and len(now) > 0
        seen["last"] = now
        return same

    try:
        t.wait(f"{what}: the same drawn rows a second apart", settled, 30, interval=1.0)
    except Fail:
        raise Fail(f"{what}: the window never drew the same rows a second apart in 30 s (last read {str(seen['last'])[:300]})") from None
    outside: List[float] = []

    def whole(when: str) -> Tuple[str, str, Optional[str], int]:
        value, took = whole_read(lambda: timed_read(t, app, what, full, outside))
        if value is None:
            raise Fail(f"{what}: the driver could not read the list whole {when}: its {len(took)} full reads took "
                       f"{', '.join(f'{d:.1f}' for d in took)} s, each the driver's {WHOLE_READ:.0f} s messaging timeout "
                       f"or more, so an answer of each may have timed out and left elements out (not a list that changed)")
        if len(took) > 1:
            t.note(f"{what}: {len(took) - 1} full read(s) {when} took the messaging timeout or more and were taken again")
        return value

    first = whole("at the start")
    start = datetime.now()
    mark = len(proxy.seen)
    samples, durations, lasted = watch(lambda: timed_read(t, app, what, lambda: drawn_rows(app, room, thread), []))
    asked = [line for line in proxy.seen[mark:] if "/sync" not in line]
    animations = t.log(f'processIdentifier == {app.pid} AND eventMessage CONTAINS "{ANIMATION}"', since=start)
    last = whole("at the end")
    t.note(f"{what}: watched by the app's in-app read of its drawn rows (axdrive rows, as B30): {len(samples)} reads over "
           f"{lasted:.1f} s, {len(set(samples))} different, {len(samples[0])} rows drawn; read fully from outside "
           f"(Accessibility) at the start and the end: first {first[0][:80]!r}, last {first[1][:80]!r}, scroll bar {first[2]}, "
           f"{first[3]} rows; {len(animations)} animation lines in the log; the app asked the server {len(asked)} times "
           f"besides /sync{': ' + ', '.join(asked[:5]) if asked else ''}")
    t.note(f"{what}: reads took {', '.join(f'{d:.1f}' for d in settling)} s settling, "
           f"{', '.join(f'{d:.1f}' for d in durations)} s in the watch, {', '.join(f'{d:.1f}' for d in outside)} s for the full reads")
    problems = verdict(what, samples, durations, lasted)
    if first != last:
        problems.append(f"{what}: the full reads at the start and the end differ: {first} then {last}")
    if len(animations) >= QUIET_ANIMATIONS:
        problems.append(f"{what}: {len(animations)} lines of “{ANIMATION}” in {lasted:.0f} quiet seconds")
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
    # alice read the conversation up to bob's last message (the owner's case: he had read it; only joins came after).
    last_id = next(e["event_id"] for e in alice.messages(room, 10) if (e.get("content") or {}).get("body") == last_message)
    alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(last_id)}", {})
    t.note(f"alice's read receipt at the last message before the stretch ({last_id})")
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
    t.wait(f"“{folded}” with no gap row", lambda: not any(w in s for s in steps.conversation(app).texts for w in GAP_WORDS), 120)
    app.quit()
    app = t.launch(agent=False)
    t.note("the app quit and launched again on the same data folder: both conversations open fresh from its store")
    try:
        open_from(t, app, other, folded)
        t.wait(f"the last message before the stretch in “{folded}”",
               lambda: any(last_message in text for text in steps.conversation(app).texts) or None, 60)
        holds_still(t, app, proxy, f"“{folded}”", lambda: transcript_sample(app), room)
        open_from(t, app, other, threaded)
        way = b6.reply_in_thread(t, app, root_text)
        t.note(f"the thread card opened through {way}")
        t.wait("a reply in the thread card", lambda: any(f"reply {REPLIES - 1} {tag}" in w for w in b6.card_words(app)) or None, 60)
        holds_still(t, app, proxy, "the thread card", lambda: card_sample(app), thread_room, root)
        app.quit()
        app = t.launch(agent=False, extra_env={CAP_VARIABLE: str(CAP)})
        t.note(f"the app launched again with a window cap of {CAP} stored events ({CAP_VARIABLE})")
        window_ends(t, app, proxy, other, folded, last_message, room)
        mark = len(proxy.seen)
        activity.write_doc(alice, {"joins_and_leaves": "hide", "profile_changes": "hide"})
        wait_for_sync(t, proxy, mark, "the account hid joins and profile changes")
        app.quit()
        app = t.launch(agent=False, extra_env={CAP_VARIABLE: str(CAP)})
        open_from(t, app, other, folded)
        t.wait("the capped room opens directly on the last visible message",
               lambda: shows(app, last_message) or None, 60)
        if any(shows(app, text) for text in (OLDER_ROW, NEWER_ROW, "and 9 others")):
            raise Fail(f"“{folded}” shows a local history control or folded activity with the recent activity hidden")
        app.in_app_picture("history-with-activity-hidden", "the room opened directly on its last visible message")
    except Fail as failure:
        raise Fail(f"{failure} (the window's tree then: {b7.dump_tree(t, app, 'failure')})") from None


def shows(app: kit.App, words: str) -> bool:
    return any(words in text for text in steps.conversation(app).texts)


def window_ends(t: Row, app: kit.App, proxy: b7.Recorder, other: str, folded: str, last_message: str, room: str) -> None:
    """The capped window joins the older messages and folded activity after one press."""
    open_from(t, app, other, folded)
    t.wait(f"“{OLDER_ROW}” at the top of “{folded}”", lambda: shows(app, OLDER_ROW) or None, 60)
    if shows(app, last_message):
        raise Fail(f"“{folded}” under a cap of {CAP} shows the last message before the stretch, which lies beyond the window")
    holds_still(t, app, proxy, f"“{folded}” at its window's older end", lambda: transcript_sample(app), room)
    app.in_app_picture("history-before-continuation", "the capped transcript before Show Older Messages")
    press_transcript_button(app, SHOW_OLDER)
    t.wait(f"the last message before the stretch after {SHOW_OLDER}",
           lambda: shows(app, last_message) or None, 60)
    holds_still(t, app, proxy, f"“{folded}” after {SHOW_OLDER}", lambda: transcript_sample(app), room)
    shown = drawn_rows(app, room, None)
    if not any(kind == "timeline.compact" and "and 9 others" in label for _, label, kind, _, _ in shown):
        raise Fail(f"“{folded}” dropped the folded activity after {SHOW_OLDER}")
    if shows(app, NEWER_ROW):
        raise Fail(f"“{folded}” shows “{NEWER_ROW}” even though the timeline reaches the folded activity at the live end")
    app.in_app_picture("history-after-continuation", "the joined transcript showing earlier messages and folded activity")


def press_transcript_button(app: kit.App, label: str) -> None:
    """Press the named boundary button below the conversation's table in this tree."""
    tree = app.tree()
    table = steps.conversation_in(tree).table
    button = next((n for n in tree if table and n["path"].startswith(table + "/")
                   and n["role"] == "AXButton" and kit.name_of(n) == label), None)
    if button is None:
        raise Fail(f"the transcript has no {label} button")
    app.press(f"path={button['path']};role=AXButton;exact={label}")
