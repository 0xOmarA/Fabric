"""K17. A person's profile shows their photo from its first frame, never the default avatar a frame before it: the
profile page in the details pane and the profile card (profile-card-shows-its-photo, kept-pictures-on-thumbnails; the
owner's report of 2026-11-18, "the app seems to be full of these flickers").

bob and carol have photos, and their messages in alice's room show them. The app reads its windows' pictures in-app
at every tick of a 60 Hz timer (`axdrive rows-record start pictures`, the rate of a test copy's frames, each picture's
owner and kind as its view holds it, no render) from before each opening until 2 s after it:

1. the profile card: a real click on bob's picture beside his message (a mouse-down and mouse-up posted to the copy's
   own process, as row B24 clicks it; the copy never comes forward) opens the card, a window of its own; its picture
   (the `AvatarView` in a window the app did not have before the click) must be his photo at every tick it is read,
   from the first;
2. the profile page: carol's message's Show Profile (through Accessibility) opens her page in the details pane; its
   picture (`ProfileBodyView`'s) must be her photo at every tick it is read, from the first.

Each surface opens for a person of its own: the card opened after bob's page had loaded his photo drew it at once on
develop, which judged nothing.

A tick on which the picture is the person's generated picture or the neutral tile fails. What it cannot see: anything between two
ticks; and a tick reads what the view holds for its next frame, not the screen.

On develop 4ddd5c3ea2 with the recorder (2026-11-18 23:06 and 23:14, one person for both): the profile page was first
read drawing the generated picture for two ticks, then the photo. With profile-card-shows-its-photo and
kept-pictures-on-thumbnails merged (23:14), the page still drew the generated picture for one tick before the photo.
"""

from __future__ import annotations

import json
import secrets
import time
from typing import Any, Callable, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import rows_a16 as a16
import rows_b24 as b24
import rows_c2 as c2
import steps
from kit import Fail, Row, row

CARD = "ProfileBodyView"


def record(app: kit.App, action: str) -> List[Dict[str, Any]]:
    """Starts the app's per-frame read of its rows and pictures, or stops it and returns its ticks (`axdrive rows-record
    start pictures`, an in-app read)."""
    if app.socket is None:
        raise kit.SetupError("the per-frame read of the pictures is in-app: it needs a process the row launched")
    arguments = ("rows-record", "start", "pictures") if action == "start" else ("rows-record", "stop")
    result = app.ax(*arguments, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's per-frame read of its pictures ({action}): {result.stderr.strip()}")
    step = "the windows' pictures read in-app at every frame"
    if step not in app.row.in_app_steps:
        app.row.in_app_steps.append(step)
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def on_the_page(picture: Dict[str, Any]) -> bool:
    """Whether `picture` is the profile page's (the details pane's `ProfileBodyView`)."""
    return picture.get("source") == CARD


def pictures_now(app: kit.App) -> List[Dict[str, Any]]:
    """Every picture the copy draws now (`axdrive pictures`, an in-app read)."""
    result = app.ax("pictures", check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's read of its drawn pictures: {result.stderr.strip()}")
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def judge_card(ticks: List[Dict[str, Any]], mine: Callable[[Dict[str, Any]], bool] = on_the_page,
               what: str = "the profile page") -> Tuple[List[str], str]:
    """The ticks of an opening: every tick that reads `what`'s picture (the pictures `mine` takes) must read a photo,
    from the first; returns the problems and a summary."""
    problems: List[str] = []
    first: Optional[Dict[str, Any]] = None
    kinds: List[str] = []
    for tick in ticks:
        if "pictures" not in tick:
            raise Fail(f"tick {tick.get('tick')} carries no pictures: the copy's driver does not read them per tick")
        card = [p for p in tick["pictures"] if mine(p)]
        if not card:
            continue
        if first is None:
            first = tick
        kind = "+".join(sorted(str(p.get("kind")) for p in card))
        if not kinds or kinds[-1].split(" ")[0] != kind:
            kinds.append(f"{kind} from tick {tick['tick']} ({tick['at']:.3f} s)")
        wrong = [p for p in card if p.get("kind") != "photo"]
        if wrong and len(problems) < 4:
            problems.append(f"tick {tick['tick']} ({tick['at']:.3f} s): {what} draws "
                            + ", ".join(f"{p.get('kind')} of {p.get('owner') or 'nobody'}" for p in wrong)
                            + (", its first frame" if tick is first else "") + ", not the photo")
    if first is None:
        problems.append(f"no tick of {len(ticks)} reads {what}'s picture")
    summary = f"{len(ticks)} ticks; {what}'s picture: " + ("; ".join(kinds) if kinds else "never read")
    return problems, summary


@row("K17", "A person's profile page and profile card show their photo from the first frame, never the default avatar first",
     unlocked=True)
def k17(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    # Each surface opens for a person of its own, so neither opening finds a photo the other one loaded.
    for person in (bob, carol):
        photo = c2.upload(person, c2.png(96, 96), "image/png", f"{person.user_id[1:4]}-photo.png")
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/avatar_url", {"avatar_url": photo})
    tag = secrets.token_hex(2)
    name = f"Plans {tag}"
    room = bob.create_room(name, invite=[alice.user_id, carol.user_id])
    alice.join(room)
    carol.join(room)
    said = {bob.user_id: f"hello from bob {tag}", carol.user_id: f"hello from carol {tag}"}
    bob.send_text(room, said[bob.user_id])
    carol.send_text(room, said[carol.user_id])
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{name}”", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_transcript_shows(t, app, name, said[carol.user_id], 30)
    for person, words in said.items():
        t.wait(f"{person}'s message “{words}”", lambda: a16.message_cell(app, words), 20)
    problems: List[str] = []

    # 1. The profile card, from a real click on bob's picture beside his message.
    words = said[bob.user_id]
    record(app, "start")
    time.sleep(0.3)
    try:
        windows = {p.get("window") for p in pictures_now(app)}
        kit.act_on_message(app, "the real click on bob's picture", lambda: b24.message_cell(app, words, name),
                           lambda query, _: app.click(query, at=b24.PICTURE), read_back=True)
        time.sleep(2.0)
    finally:
        ticks = record(app, "stop")
    (t.folder / "ticks-card.jsonl").write_text("\n".join(json.dumps(tick) for tick in ticks))

    def on_the_card(picture: Dict[str, Any]) -> bool:
        return picture.get("source") == "AvatarView" and picture.get("window") not in windows

    found, summary = judge_card(ticks, on_the_card, "the profile card")
    t.note(f"opening bob's profile card with a click on his picture: {summary}; ticks kept in {t.folder / 'ticks-card.jsonl'}")
    if not any(on_the_card(p) for tick in ticks for p in tick.get("pictures", [])):
        shown = b24.card(app, bob)
        found = [f"a real click on bob's picture opened no profile card in 2 s "
                 f"({'though a card naming him shows now' if shown else 'and none shows now'})"]
    elif not any(on_the_card(p) and p.get("kind") == "photo" for tick in ticks for p in tick.get("pictures", [])):
        found.append("the profile card never drew bob's photo during the read")
    problems += [f"the profile card: {p}" for p in found]

    # 2. The profile page, from carol's message's Show Profile.
    words = said[carol.user_id]

    def show_profile(query: str, element: Dict[str, Any]) -> Any:
        show = next((a for a in element.get("actions", []) if a.startswith("Name:Show Profile")), None)
        if show is None:
            raise Fail(f"carol's message offers no Show Profile action ({element.get('actions')})")
        return app.ax("action", query, show)

    record(app, "start")
    time.sleep(0.3)
    try:
        # Found again at the act by its words in the transcript (rowcheck's seventh rule). No read back after it: the
        # act opens the details pane, which narrows the transcript and moves the message itself (develop a37558b8ca).
        kit.act_on_message(app, "carol's message's Show Profile", lambda: a16.message_cell(app, words), show_profile)
        time.sleep(2.0)
    finally:
        ticks = record(app, "stop")
    (t.folder / "ticks-page.jsonl").write_text("\n".join(json.dumps(tick) for tick in ticks))
    found, summary = judge_card(ticks)
    t.note(f"opening carol's profile page: {summary}; ticks kept in {t.folder / 'ticks-page.jsonl'}")
    if not any(on_the_page(p) and p.get("kind") == "photo" for tick in ticks for p in tick.get("pictures", [])):
        found.append("the profile page never drew carol's photo during the read")
    problems += [f"the profile page: {p}" for p in found]
    if problems:
        raise Fail(" | ".join(problems))
