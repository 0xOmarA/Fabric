"""K15: one person's generated picture has one colour in every place, and Settings' account row shows the account's own
picture (the owner's reports R17 and R6, 2026-11-17).

R17: bob has no photo, so Fabric draws his generated picture (DESIGN C28: Slack's default avatar, its colour pair from
his user ID). The row reads every picture the copy draws as it draws it, from the in-app driver's `pictures` read (each
picture's owner, kind and colour, sampled from a render of its own layers in the app: no picture of the screen), at
four places: the sidebar's row of bob's direct conversation, his message in the conversation, the direct
conversation's details (which show bob's profile, with no Members tab) and his profile card (his message's Show
Profile). The details and the card draw one view (ProfileBodyView), so a picture's place there is the step's. Every picture of bob's must be his
generated picture, with one colour: a place that draws him with another colour, or draws the direct conversation's
monogram instead of him, fails; so does a place that draws no picture of him.

R6: alice has a photo. In Settings, the account row in the left bar (above "Add Account…") must show it: a picture of
kind "photo" in the Settings window, and no generated picture of alice's there.

Read only: no hover, no click, nothing comes to the front (Settings opens from the app's menu, as row K6S opens it).
"""

from __future__ import annotations

import json
import secrets
from typing import Any, Dict, List, Optional, Set

import backends
import kit
import matrix
import rows_a10_b20 as b20
import rows_a16 as a16
import rows_b12 as b12
import rows_c2 as c2
import steps
from kit import Fail, Row, row

# How far two reads of one colour may differ in each component (0 to 1): rounding of a scaled render.
ALIKE = 0.02
# How long Settings may take to show the account's photo once it draws its pictures.
PHOTO_WAIT = 15.0
PLACES = ("the sidebar", "the conversation", "the details", "the profile card")


def pictures(app: kit.App) -> List[Dict[str, Any]]:
    """Every picture the copy draws now (`axdrive pictures`, an in-app read)."""
    result = app.ax("pictures", check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's read of its drawn pictures: {result.stderr.strip()}")
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def alike(a: Optional[List[float]], b: Optional[List[float]]) -> bool:
    return bool(a) and bool(b) and all(abs(x - y) <= ALIKE for x, y in zip(a[:3], b[:3]))  # type: ignore[index]


def of_person(found: List[Dict[str, Any]], person: str, direct_room: str) -> List[Dict[str, Any]]:
    """The pictures that stand for `person`: his own, and the direct conversation's (which shows him)."""
    return [p for p in found if p.get("owner") in (person, direct_room)]


def place_of(picture: Dict[str, Any], step: str) -> str:
    """Where a picture of bob's sits, from where the read found it: the conversation by its list ("Messages"), the
    details and the profile card by the step that opened them (both draw ProfileBodyView), the sidebar otherwise."""
    if picture.get("table") == "Messages":
        return "the conversation"
    if step == "details":
        return "the details"
    if step == "profile" or picture.get("source") == "ProfileBodyView":
        return "the profile card"
    return "the sidebar" if picture.get("table") else f"elsewhere ({picture.get('place') or picture.get('source')})"


def judge_person(placed: Dict[str, List[Dict[str, Any]]], person: str) -> List[str]:
    """R17: every picture of `person` is his generated picture, in one colour, and each of `PLACES` draws one."""
    problems: List[str] = []
    for place in PLACES:
        if not placed.get(place):
            problems.append(f"{place} draws no picture of {person}")
    every = [(place, p) for place, found in placed.items() for p in found]
    for place, p in every:
        if p.get("kind") != "generated" or p.get("owner") != person:
            problems.append(f"{place} draws {p.get('kind')} of {p.get('owner')} for {person}, not his generated picture")
    colours = [(place, p.get("colour")) for place, p in every if p.get("kind") == "generated" and p.get("owner") == person]
    if colours:
        first_place, first = colours[0]
        others = [(place, colour) for place, colour in colours[1:] if not alike(colour, first)]
        if others:
            problems.append(f"{person}'s generated picture has more than one colour: {first} in {first_place}, "
                            + ", ".join(f"{colour} in {place}" for place, colour in others))
    return problems


def judge_account_row(settings: List[Dict[str, Any]], account: str) -> List[str]:
    """R6: the Settings window draws the account's photo, and no generated picture of the account."""
    problems: List[str] = []
    if not any(p.get("kind") == "photo" for p in settings):
        problems.append(f"Settings draws no photo for the account (its pictures: "
                        f"{[(p.get('kind'), p.get('owner'), p.get('place')) for p in settings]})")
    generated = [p for p in settings if p.get("kind") == "generated" and p.get("owner") == account]
    if generated:
        problems.append(f"Settings draws the account's generated picture instead of its photo at "
                        f"{[p.get('place') or p.get('source') for p in generated]}")
    return problems


@row("K15", "One person's generated picture has one colour everywhere; Settings' account row shows the account's "
            "photo (the owner's R17 and R6)", unlocked=True)
def k15(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    photo = c2.upload(alice, c2.png(96, 96), "image/png", "alice-photo.png")
    alice.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(alice.user_id)}/avatar_url", {"avatar_url": photo})
    tag = secrets.token_hex(2)
    name = f"bob and alice {tag}"  # the header and the details' button show the room's name, not bob's
    room = bob.create_room(name, invite=[alice.user_id], direct=True)
    alice.join(room)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct",
               {bob.user_id: [room]})
    words = f"hello from bob {tag}"
    bob.send_text(room, words)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    cell = t.wait("bob's direct conversation in the sidebar", lambda: next(
        (n for n in app.tree() if n["role"] == "AXCell" and "bob" in kit.name_of(n)), None), 60)
    app.select(f"path={cell['path']}")  # not a message: the conversation list's row, which does not recycle with the transcript
    steps.wait_transcript_shows(t, app, name, words, 30)

    placed: Dict[str, List[Dict[str, Any]]] = {}
    seen: Set[str] = set()

    def take(step: str, bodies: bool = False) -> None:
        """Places bob's pictures drawn now under `step`; with `bodies`, only the profile views (the details and the
        card draw one, in one place of the window, so no frame tells them apart and the step must)."""
        for p in of_person(pictures(app), bob.user_id, room):
            if bodies:
                if p.get("source") == "ProfileBodyView":
                    placed.setdefault(place_of(p, step), []).append(p)
                continue
            key = json.dumps([p.get("source"), p.get("frame"), p.get("window")])
            if key in seen and step != "conversation":
                continue
            seen.add(key)
            placed.setdefault(place_of(p, step), []).append(p)

    take("conversation")

    def body() -> bool:
        return any(p.get("source") == "ProfileBodyView" and p.get("owner") == bob.user_id for p in pictures(app))

    def details_shown() -> Optional[Dict[str, Any]]:
        return app.find(role="AXButton", exact="Leave conversation")  # the details' own; the card has none

    b12.show_details(t, app, name, details_shown, "the direct conversation's details (bob's profile)")
    t.wait("bob's picture in the details", body, 20)
    take("details", bodies=True)
    t.wait(f"bob's message “{words}”", lambda: a16.message_cell(app, words), 20)

    def show_profile(query: str, element: Dict[str, Any]) -> Any:
        show = next((a for a in element.get("actions", []) if a.startswith("Name:Show Profile")), None)
        if show is None:
            raise Fail(f"bob's message offers no Show Profile action ({element.get('actions')})")
        return app.ax("action", query, show)

    # Found again at the act by its words in the transcript (rowcheck's seventh rule).
    kit.act_on_message(app, "bob's message's Show Profile", lambda: a16.message_cell(app, words), show_profile,
                       read_back=True)
    # The card takes the details' place in the window (2026-11-18: one ProfileBodyView at one frame before and after).
    t.wait("bob's profile card in place of the details", lambda: details_shown() is None and body(), 20)
    take("profile", bodies=True)
    t.note("bob's pictures by place: " + "; ".join(
        f"{place}: {[(p.get('kind'), p.get('colour')) for p in found]}" for place, found in placed.items()))
    problems = judge_person(placed, bob.user_id)

    main_windows = {p.get("window") for p in pictures(app)}
    b20.act(app, "menu", f"{kit.plist_value(app.row.bundle, 'CFBundleName')}/Settings…")
    app.wait_for("the Settings window's list of sections", 20, role="AXList", label="Settings sections")
    def in_settings() -> List[Dict[str, Any]]:
        return [p for p in pictures(app) if p.get("window") not in main_windows]

    t.wait("the Settings window's pictures", lambda: in_settings() or None, 20)
    try:  # The photo may still be loading: judged once it shows, or on the last read after PHOTO_WAIT.
        t.wait("the account's photo in Settings", lambda: any(p.get("kind") == "photo" for p in in_settings()) or None,
               PHOTO_WAIT)
    except Fail:
        pass
    settings = in_settings()
    t.note(f"Settings draws {[(p.get('kind'), p.get('owner'), p.get('place')) for p in settings]}")
    problems += judge_account_row(settings, alice.user_id)
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("bob's generated picture has one colour in the sidebar, the conversation, the details and his profile "
           "card, and Settings' account row shows alice's photo")
