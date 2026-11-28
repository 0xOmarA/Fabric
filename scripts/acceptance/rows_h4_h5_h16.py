"""H4, H5 and H16: what a search term matches, on today's window (the toolbar search field, Return on its query row, the
results list), and what a new, edited or deleted message does to the results.

H4 and H5 are the owner's two reports of 2026-11-16 ("search" listed "research"; "sometimes it would match if a letter is
there"), as the spec states them (`docs/research/search-spec-proposal.md` M9, M16, M17, M24, M26). They are written so
they cannot pass by accident: every message that should be listed is required (a search that lists nothing fails), and
every listed card is read from the window's own text and classified against the message the row sent.

The query is typed into the field through Accessibility (`app.set`) and submitted with the query row of the suggestions
panel, the action Return performs (`rows_h.open_results`); no keystroke is posted.

The rule the rows hold the app to (the fix `search-matches-words`, on develop since 2026-11-17, O1's interim): a term
finds whole words and the beginnings of words, never the inside of a word ("search" finds "search" and "Searching", not
"research"; one letter finds the words that begin with it), in messages and in the names of conversations; whole words
are listed above beginnings; and a result marks only what matched, at the start of a word. Until the new engine lands
that is the bar; then M9's whole words only (the lead tells the row's author). The marks are read in the app from the
text fields' marked runs (`App.marks`), never from pixels.
"""

from __future__ import annotations

import json
import re
import secrets
import string
import time
import unicodedata
import uuid
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import rows_h as h
import steps
from kit import Fail, Row, row

# Settle time after the last change of the results list before it is read as final.
SETTLE = 3.0


# MARK: Words


def fold(text: str) -> str:
    """Lower case without accents, as the spec compares (M18, M19)."""
    decomposed = unicodedata.normalize("NFKD", text.lower())
    return "".join(c for c in decomposed if not unicodedata.combining(c))


def words(text: str) -> List[str]:
    """The text's words and compound parts: runs of letters and digits (`x-ray` gives `x` and `ray`, M11)."""
    return re.findall(r"[^\W_]+", fold(text))


def holds(text: str, term: str) -> str:
    """How `text` holds `term`: "whole" (a word or compound part equal to it), "beginning" (only as a word's beginning),
    "inside" (only inside a word, not at its beginning) or "absent"."""
    found = words(text)
    term = fold(term)
    if term in found:
        return "whole"
    if any(w.startswith(term) for w in found):
        return "beginning"
    return "inside" if term in fold(text) else "absent"


# MARK: Reading the results


def settled_results(t: Row, app: kit.App, what: str, until: Any, timeout: float = 60, settle: float = SETTLE) -> List[str]:
    """The results list's card labels once `until(labels)` holds and the list has not changed for `settle` seconds, or
    after `timeout`, whichever is first: what the window lists, in its order. A check that something is absent passes
    a longer `settle`, so a list still filling is not read as final."""
    deadline = time.monotonic() + timeout
    last: Optional[List[str]] = None
    since = time.monotonic()
    while True:
        rows = h.results(app)
        current = [h.labels(r) for r in rows] if rows is not None else None
        if current != last:
            last, since = current, time.monotonic()
        if current is not None and until(current) and time.monotonic() - since >= settle:
            return current
        if time.monotonic() > deadline:
            if current is None:
                raise Fail(f"{what}: no results list within {timeout:.0f} s")
            return current
        time.sleep(0.5)


def card_of(label: str, sent: Dict[str, str]) -> Optional[str]:
    """The sent text a card shows, by its label ("room, sender, time, text"): a part of the label that is the text, or
    the label's end; None for a card of no message the row sent (a conversation card's name may hold a message's text,
    "Searchlight crew" holds "searchlight", and is not that message)."""
    parts = [part.strip().lower() for part in label.split(", ")]
    matches = [text for text in sent if text.lower() in parts or label.lower().endswith(text.lower())]
    return max(matches, key=len) if matches else None


def judge(term: str, labels: List[str], sent: Dict[str, str], require_beginnings: bool = False) -> Tuple[List[str], List[str]]:
    """The problems of one results list for `term` over the row's messages (`sent`: text → where it was sent), and the
    notes: an inside-word card listed, a whole-word message missing (and, with `require_beginnings`, a message holding a
    word that begins with the term), a whole-word message below a card that does not hold the word whole, a card of no
    message the row sent."""
    problems, notes = [], []
    listed = [(label, card_of(label, sent)) for label in labels]
    whole = [text for text in sent if holds(text, term) == "whole"]
    kinds = [holds(text, term) if text else "conversation" for _, text in listed]
    for (label, text), kind in zip(listed, kinds):
        if text is None:
            # A card of no message the row sent is a conversation's: its name matches at a word's beginning (M26).
            name = conversation_name(label)
            if any(w.startswith(fold(term)) for w in words(name)):
                notes.append(f"the conversation “{name}”")
            else:
                problems.append(f"a card of no message the row sent whose name has no word beginning with “{term}”: "
                                f"“{label[:120]}”")
        elif kind in ("inside", "absent"):
            problems.append(f"“{text}” ({sent[text]}) is listed although it holds “{term}” only {'inside a word' if kind == 'inside' else 'not at all'}")
    shown = [text for _, text in listed]
    # The order rule is the messages': conversation cards are left out of it.
    messages = [(text, kind) for text, kind in zip(shown, kinds) if kind != "conversation"]
    for text in whole:
        if text not in shown:
            problems.append(f"“{text}” ({sent[text]}) holds “{term}” as a word and is not listed")
    if require_beginnings:
        for text in sent:
            if holds(text, term) == "beginning" and text not in shown:
                problems.append(f"“{text}” ({sent[text]}) holds a word beginning with “{term}” and is not listed")
    first_other = next((i for i, (_, kind) in enumerate(messages) if kind != "whole"), None)
    if first_other is not None:
        for i, (text, kind) in enumerate(messages):
            if kind == "whole" and i > first_other:
                problems.append(f"“{text}” holds “{term}” as a word and is listed at {i + 1} of the messages, below "
                                f"“{messages[first_other][0]}” ({messages[first_other][1]}) at {first_other + 1}")
    beginnings = [text for (_, text), kind in zip(listed, kinds) if kind == "beginning"]
    if beginnings:
        notes.append(f"word beginnings listed below the whole words (O1's interim): {beginnings}")
    return problems, notes


def conversation_name(label: str) -> str:
    """A conversation card's name: its label up to the first ", "."""
    return label.split(", ")[0]


def drawn_marks(app: kit.App, node: Dict[str, Any], what: str, tree: Optional[List[Dict[str, Any]]] = None) -> List[Dict[str, Any]]:
    """The marks of the card or row `node` (`App.marks`), read from the views that draw its text. A row a view draws
    (the panel's) is read whole. A result card's row is drawn by no view of its own ("the element path=w0/1/0/0/4 matches
    is drawn by no view", H4, 2026-11-18), and the view of its labelled cell holds no text field: its name, context and
    body are the texts beside that cell, each a text field, so each is read and their fields are joined. A failure other
    than "drawn by no view" is the row's."""
    tree = tree if tree is not None else app.tree()
    below = [n for n in tree if n["path"].startswith(node["path"] + "/")]
    texts = [n for n in below if n["role"] == "AXStaticText"]
    cells = sorted((n for n in below if n["role"] == "AXCell"), key=lambda n: n["path"].count("/"))

    def read(candidate: Dict[str, Any]) -> Optional[List[Dict[str, Any]]]:
        try:
            return app.marks(f"path={candidate['path']}", what)
        except Fail as failure:
            if "drawn by no view" not in str(failure):
                raise
            return None

    answers = [read(node)]
    if answers[0]:
        return answers[0]
    per_text = [read(text) for text in texts]
    answers += per_text
    fields = [field for found in per_text for field in (found or [])]
    if fields:
        return fields
    for cell in cells:
        answers.append(read(cell))
        if answers[-1]:
            return answers[-1]
    if all(found is None for found in answers):
        raise Fail(f"read in-app the marks of {what}: no view draws it or any text in it")
    return []


# The identifier of the timeline's message group: a results page card that holds one draws its body through the
# timeline's own row (SearchPageCardView.showRow), whose text view draws the matched words in its drawing
# (MessageTextView.matches), not as a text field's background runs; the in-app marks read sees text fields only.
TIMELINE_MESSAGE = "timeline.message"


def drawn_by_the_timeline(tree: List[Dict[str, Any]], node: Dict[str, Any]) -> bool:
    """Whether the card `node` draws its message through the timeline's row (a `timeline.message` group inside it)."""
    return any(n.get("identifier") == TIMELINE_MESSAGE and n["path"].startswith(node["path"] + "/") for n in tree)


def mark_problems(fields: List[Dict[str, Any]], term: str, what: str) -> List[str]:
    """What is wrong with the marks of one card or row (`App.marks`): a marked run that is not the term at the start of a
    word, and a card that marks nothing at all."""
    problems = []
    runs = [(field["text"], run) for field in fields for run in field.get("marked", [])]
    if not runs:
        return [f"{what} marks nothing"]
    for text, run in runs:
        start = run["start"]
        before = text[start - 1] if start > 0 else " "
        if fold(run["text"]) != fold(term) or before.isalnum():
            problems.append(f"{what} marks “{run['text']}” at {start} of “{text[:80]}”, not “{term}” at the start of a word")
    return problems


def panel_messages(app: kit.App) -> List[str]:
    """The suggestions panel's section headers that offer messages ("Messages"), and the rows under them."""
    tree = app.tree()
    panel = next((n for n in tree if n["role"] == "AXList" and h.SUGGESTIONS in h.labels(n)), None)
    if panel is None:
        return []
    found, section = [], ""
    for node in tree:
        if not node["path"].startswith(panel["path"] + "/"):
            continue
        if node["role"] == "AXStaticText" and node["path"].count("/") == panel["path"].count("/") + 1:
            section = h.labels(node)
            if "message" in section.lower():
                found.append(f"header “{section}”")
        elif node["role"] == "AXRow" and "message" in section.lower():
            found.append(h.labels(node))
    return found


def panel_named(app: kit.App) -> List[Tuple[str, str]]:
    """The panel's conversation and person rows as (section, shown name): rows other than the query row, the open
    address row and the message-a-person row; a row's label is its name, then ", " and its hint."""
    return panel_rows(app.tree())


def panel_rows(tree: List[Dict[str, Any]]) -> List[Tuple[str, str]]:
    """`panel_named` over one tree read. A section's heading is a text beside the panel's rows, at their depth, however
    deep the panel holds them: since 2026-11-18 the rows sit in a scroll area inside the list, one level deeper than
    before, and a heading looked for right under the list was never found, so the panel read as offering nothing."""
    panel = next((n for n in tree if n["role"] == "AXList" and h.SUGGESTIONS in h.labels(n)), None)
    if panel is None:
        return []
    inside = [n for n in tree if n["path"].startswith(panel["path"] + "/")]
    row_depths = {n["path"].count("/") for n in inside if n["role"] == "AXRow"}
    found, section = [], ""
    for node in inside:
        if node["role"] == "AXStaticText" and node["path"].count("/") in row_depths:
            section = h.labels(node)
        elif node["role"] == "AXRow" and section:
            found.append((section, h.labels(node).split(", ")[0]))
    return found


# MARK: H4


@row("H4", "A word never lists a message that holds it only inside another word (the owner's first report)", unlocked=True)
def h4(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    tag = secrets.token_hex(2)
    plain_name, secret_name = f"Word room {tag}", f"Sealed word room {tag}"
    room = bob.create_room(plain_name, invite=[alice.user_id])
    alice.join(room)
    sent: Dict[str, str] = {}

    def say(text: str, where: str, relates: Optional[Dict[str, Any]] = None) -> str:
        body: Dict[str, Any] = {"msgtype": "m.text", "body": text}
        if relates:
            body["m.relates_to"] = relates
        event = bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}",
                         body)["event_id"]
        sent[text] = where
        return event

    # search: the owner's own example, as the spec's H4 lists it.
    for text in ("the research is done", "researcher notes", "searchlight", "we search daily", "Search results",
                 "Searching the archive"):
        say(text, f"in “{plain_name}”")
    # Conversations named with the word inside a word and at a word's beginning.
    named = {f"Research desk {tag}": "inside", f"Searchlight crew {tag}": "beginning"}
    for name in named:
        alice.join(bob.create_room(name, invite=[alice.user_id]))
    # art: a plain pair.
    for text in ("modern art wins", "start the engine", "a partial answer"):
        say(text, f"in “{plain_name}”")
    # plan: inside a thread.
    root = say("trip ideas for spring", f"in “{plain_name}”, a thread's root")
    for text in ("the plan holds", "an airplane landed", "a clear explanation"):
        say(text, f"in “{plain_name}”, a reply in a thread", {"rel_type": "m.thread", "event_id": root})
    # port: in an encrypted conversation, sent by a matrix-nio peer.
    host = h.NioHost(t)
    try:
        peer = host.peer(bob)
        secret = host.call(peer, "create_room", {"name": secret_name, "invite": [alice.user_id], "encrypted": True})["room_id"]
        alice.join(secret)
        host.call(peer, "sync_once", {"timeout_ms": 0})
        for text in ("the port is open", "a support ticket", "report filed"):
            host.call(peer, "send_text", {"room": secret, "body": text})
            sent[text] = f"in the encrypted “{secret_name}”"
    finally:
        host.close()
    steps.wait_shows_anywhere(t, app, plain_name, 30)
    steps.wait_shows_anywhere(t, app, secret_name, 30)
    for name in named:
        steps.wait_shows_anywhere(t, app, name, 30)

    problems: List[str] = []
    # Conversations by name: `search` offers "Searchlight crew" and not "Research desk", and marks only "Search".
    h.type_query(t, app, "search")
    offered = panel_named(app)
    names = [name for _, name in offered]
    for name, kind in named.items():
        shown = any(name in n for n in names)
        if kind == "beginning" and not shown:
            problems.append(f"`search` while typing: the panel does not offer “{name}”, whose name has a word beginning with it")
        if kind == "inside" and shown:
            problems.append(f"`search` while typing: the panel offers “{name}”, whose name holds it only inside a word")
    wrong = [n for _, n in offered if not any(w.startswith("search") for w in words(n))]
    problems += [f"`search` while typing: the panel offers “{n}”, no word of whose name begins with it" for n in wrong]
    tree = app.tree()
    for node in tree:
        if node["role"] == "AXRow" and f"Searchlight crew {tag}" in h.labels(node):
            problems += mark_problems(drawn_marks(app, node, "the panel's Searchlight crew row", tree), "search",
                                      "the panel's row “Searchlight crew”")
    t.note(f"`search` while typing: the panel offers {names}")
    unread: List[str] = []
    for term in ("search", "art", "plan", "port"):
        mine = {text: where for text, where in sent.items() if holds(text, term) != "absent"}
        # The panel while typing: no message the term is only inside of (today's panel offers no messages at all).
        h.type_query(t, app, term)
        offered = panel_messages(app)
        bad = [m for m in offered if not m.startswith("header") and any(
            holds(text, term) == "inside" for text in mine if text.lower() in m.lower())]
        problems += [f"`{term}` while typing: the panel offers {m}" for m in bad]
        t.note(f"`{term}` while typing: the panel offers {len([m for m in offered if not m.startswith('header')])} message(s)"
               + (f" ({offered[:4]})" if offered else " (today's panel lists conversations and people only)"))
        # After Return: the results list.
        h.open_results(t, app, term)
        whole = [text for text in mine if holds(text, term) == "whole"]
        labels = settled_results(t, app, f"the results for `{term}`",
                                 lambda current: all(any(text.lower() in l.lower() for l in current) for text in whole))
        # A message is found by its whole words and their forms, as Slack's (critique-1124-file-names-by-any-part,
        # b6b8d3e640, 2026-11-26: "Searching" for `search`, never "searchlight"; file names match by any part, conversation
        # names at a word's beginning): a message holding the term only at a word's beginning is not required, and one
        # that is listed stays below the whole words (`judge`'s order rule).
        found, notes = judge(term, labels, sent)
        listed = [card_of(label, mine) or label[:60] for label in labels]
        tree = app.tree()
        for node in h.results(app) or []:
            text = card_of(h.labels(node), mine)
            if text and holds(text, term) in ("whole", "beginning"):
                if drawn_by_the_timeline(tree, node):
                    unread.append(f"`{term}`: the card of “{text}”")
                    continue
                found += mark_problems(drawn_marks(app, node, f"the card of “{text}”"), term, f"the card of “{text}”")
        t.note(f"`{term}` after Return lists, in order: {listed}" + (f"; {'; '.join(notes)}" if notes else ""))
        problems += [f"`{term}`: {p}" for p in found]
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    if unread:
        t.note(f"marks not read for {len(unread)} card(s) the timeline's row draws: {unread[:4]}")
        raise kit.Skip(f"the marks of {len(unread)} result card(s) were not read: the results page draws a message's body "
                       f"through the timeline's row, whose matched words the in-app marks read (text fields only) cannot "
                       f"see; the lists, their order and the panel passed")
    t.note("no listed card or offered conversation holds a term only inside another word; every message holding it as a "
           "whole word is listed, before any that holds a form of it; every card marks the term at a word's "
           "start and nothing else, for `search`, `art`, `plan` (thread replies) and `port` (an encrypted conversation)")


# MARK: H5


CHARACTERS = string.ascii_lowercase + string.digits


@row("H5", "One letter lists only words that begin with it, never a message only because a word holds the letter (the owner's second report)",
     unlocked=True)
def h5(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    for user, name in ((alice, "Alice Quigley"), (bob, "Bob Jarvis")):
        user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname", {"displayname": name})
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    tag = "".join(secrets.choice("bcdfghjkmnpqrstvwxz") for _ in range(4))
    rooms = {f"Quarterly budget {tag}": None, f"Weekend hikes {tag}": None}
    for name in rooms:
        rooms[name] = bob.create_room(name, invite=[alice.user_id])
        alice.join(rooms[name])
    room = rooms[f"Quarterly budget {tag}"]
    # Every letter and digit inside longer words and numbers, and each one alone in a message of its own.
    inside = ["the quick brown fox jumps over the lazy dog", "pack my box with five dozen liquor jugs",
              "invoice 1234567890 was paid", "the x-ray came back clean", "call ext 2468 or 13579"]
    alone = {c: f"note {c} here" for c in CHARACTERS}
    for text in inside + list(alone.values()):
        bob.send_text(room, text)
    sent = {text: "" for text in inside + list(alone.values())}
    for name in rooms:
        steps.wait_shows_anywhere(t, app, name, 30)

    problems: List[str] = []
    for c in CHARACTERS:
        h.type_query(t, app, c)
        offered = [m for m in panel_messages(app)]
        if offered:
            problems.append(f"`{c}` in the field: the panel offers messages ({offered[:3]})")
        named = panel_named(app)
        wrong = [(section, name) for section, name in named if section and not any(
            w.startswith(c) for w in words(name))]
        if wrong:
            problems.append(f"`{c}` in the field: the panel lists {', '.join(f'“{n}” ({s})' for s, n in wrong[:4])}, no word "
                            f"of whose name begins with “{c}” (M17, M26)")
        h.open_results(t, app, c)
        labels = settled_results(t, app, f"the results for `{c}`",
                                 lambda current: any(alone[c].lower() in l.lower() for l in current), timeout=40)
        listed = [card_of(label, sent) for label in labels]
        found, _ = judge(c, labels, {alone[c]: "", **{text: "" for text in listed if text}})
        # The rule since `search-matches-words`: one letter finds the words that begin with it, whole words first; a
        # message card holds such a word, a conversation card's name does (M26).
        extra = [text or label[:80] for text, label in zip(listed, labels)
                 if not any(w.startswith(c) for w in words(text if text else conversation_name(label)))]
        problems += [f"`{c}` after Return: {p}" for p in found if "holds" in p or "below" in p]
        if extra:
            problems.append(f"`{c}` after Return lists {len(extra)} card(s) with no word beginning with “{c}”: {extra[:4]}")
        t.note(f"`{c}`: the panel lists {len(named)} conversation or person row(s)"
               + (f", {len(wrong)} matched only inside or beyond their names" if wrong else "")
               + f"; Return lists {len(labels)} card(s)" + (f", {len(extra)} with no word beginning with it" if extra else ""))
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note(f"for each of {len(CHARACTERS)} letters and digits: the panel offered no message and only conversations and "
           f"people a word of whose name begins with it, and Return listed the message holding it as a word first and "
           f"only cards with a word beginning with it")


# MARK: H16


@row("H16", "A message is findable as soon as it shows, an edit by its new text only, a deleted message not at all",
     unlocked=True)
def h16(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    try:
        h16_body(t, app, server, alice, bob)
    except Fail as failure:
        # What the window showed at the failure, kept with the row's folder: on 2026-11-17 H16 failed waiting for bob's
        # message with search open and no tree was kept, so nobody could tell whether it was drawn.
        raise Fail(f"{failure} (the window's tree then: {keep_tree(t, app, 'failure')})") from None


def keep_tree(t: Row, app: kit.App, name: str) -> str:
    """Writes what the window exposes, and what the open conversation's header and transcript read, into the row's
    folder (kept with --keep); returns where, or why it could not."""
    try:
        nodes = app.tree()
        seen = steps.conversation(app, nodes).describe()
    except (Fail, kit.ReadFailed) as unread:
        return f"not kept: {unread}"
    path = t.folder / f"tree-{name}.jsonl"
    path.write_text("\n".join(json.dumps(node, ensure_ascii=False) for node in nodes) + "\n")
    return f"{path}; {seen}"


def h16_body(t: Row, app: kit.App, server: Any, alice: Any, bob: Any) -> None:
    h.ready(t, app, server, alice)
    tag = "".join(secrets.choice("bcdfghjkmnpqrstvwxz") for _ in range(5))
    first, second = f"glacier{tag}", f"iceberg{tag}"
    name = f"Findable room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    anchor = "a message before the one searched for"
    bob.send_text(room, anchor)
    steps.wait_shows_anywhere(t, app, name, 30)

    def in_conversation() -> None:
        # Back from the search page to the conversation, so "shows" means its transcript, never the sidebar's preview
        # line (on 2026-11-17 the row waited for the text with the search page over the conversation).
        # The results page replaces the whole split (list pane and conversation; the tree of 2026-11-17 10:50 holds
        # only the rail, the toolbar and "Search results"), so the toolbar's Back leaves it, returning to the
        # conversation the row opened before searching. Then the room's cell is found by its name at the start of its
        # description ("<name>, <last activity>"), as B9 finds it, and selected by its path unless it is open already.
        for _ in range(4):  # each search may be a page of its own in the window's history
            if h.results(app) is None:
                break
            app.press("role=AXButton;id=fabric.toolbar.back")
            try:
                t.wait("the search results to give way after Back", lambda: h.results(app) is None, 5)
            except Fail:
                continue
        if h.results(app) is not None:
            raise Fail("four presses of the toolbar's Back left the search results open")
        if steps.conversation(app).is_of(name):
            return

        def room_cell() -> Optional[Dict[str, Any]]:
            # Never a search result's cell, which also starts with the room's name ("room, sender, time, text").
            tree = app.tree()
            cards = [page["path"] + "/" for page in [h.results_page(tree)] if page is not None]
            return next((n for n in tree if n["role"] == "AXCell" and not any(n["path"].startswith(c) for c in cards)
                         and steps.plain_name(kit.name_of(n)).startswith(name)), None)

        cell = t.wait(f"the conversation list's cell of “{name}”", room_cell, 20)
        app.select(f"path={cell['path']}")  # not a message: the conversation list's cell; wait_open checks which opened
        steps.wait_open(t, app, name, 30)

    def listed(term: str, text: str, wanted: bool, timeout: float) -> Tuple[bool, List[str]]:
        h.open_results(t, app, term)
        labels = settled_results(t, app, f"the results for `{term}`",
                                 lambda current: any(text in l for l in current) == wanted, timeout=timeout,
                                 settle=SETTLE if wanted else 2 * SETTLE)
        return any(text in l for l in labels), labels

    # The conversation is opened first, so the toolbar's Back returns to it from the results page.
    in_conversation()
    # The results for the first word are open before the message exists.
    h.open_results(t, app, first)
    before = settled_results(t, app, f"the results for `{first}` before it is sent", lambda current: True, timeout=15,
                             settle=2 * SETTLE)
    t.check(not any(first in l for l in before), f"before bob sends it, `{first}` lists nothing of it ({len(before)} cards)")
    text = f"we passed the {first} at dawn"
    sent_at = time.monotonic()
    event = bob.send_text(room, text)
    in_conversation()
    steps.wait_transcript_shows(t, app, name, text, 30)
    shown = time.monotonic()
    found, labels = listed(first, text, True, 15)
    took = time.monotonic() - shown
    t.check(found, f"bob's message shows in the window {shown - sent_at:.1f} s after it was sent; the next search for "
                   f"`{first}` lists it ({took:.1f} s from the message showing to the list holding it)")

    # Edited: found by its new text only.
    edited = f"we passed the {second} at dawn"
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}", {
        "msgtype": "m.text", "body": f"* {edited}", "m.new_content": {"msgtype": "m.text", "body": edited},
        "m.relates_to": {"rel_type": "m.replace", "event_id": event}})
    in_conversation()
    steps.wait_transcript_shows(t, app, name, edited, 30)
    by_new, new_labels = listed(second, edited, True, 30)
    by_old, old_labels = listed(first, first, False, 30)
    t.check(by_new and not by_old,
            f"after bob's edit, `{second}` {'lists' if by_new else 'does not list'} the message and `{first}` "
            f"{'still lists it: ' + str([l for l in old_labels if first in l][:2]) if by_old else 'lists nothing of it'}")

    # Deleted: found by neither.
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/redact/{matrix.quote(event)}/{uuid.uuid4().hex}",
             {"reason": "row H16"})
    in_conversation()
    t.wait("the transcript to stop showing the message", lambda: not steps.transcript_shown_of(app, name, [edited], anchor),
           30)
    gone_new, gone_new_labels = listed(second, second, False, 30)
    gone_old, _ = listed(first, first, False, 30)
    t.check(not gone_new and not gone_old,
            f"after bob deleted it, neither `{second}` nor `{first}` lists it"
            + (f"; `{second}` still lists {[l for l in gone_new_labels if second in l][:2]}" if gone_new else ""))
