"""K17. A profile card shows its person's photo from its first frame, never the default avatar a frame before it
(profile-card-shows-its-photo; the owner's report of 2026-11-18, "the app seems to be full of these flickers").

bob has a photo. alice opens his profile card from his message (its Show Profile action, through Accessibility; the copy
never comes forward). The app reads its windows' pictures in-app at every tick of a 60 Hz timer (`axdrive rows-record
start pictures`, the rate of a test copy's frames, each picture's owner and kind as its view holds it, no render) from
before the press until 2 s after it. The judgement: the card's picture (its body's, `ProfileBodyView`) is bob's photo at
every tick it is read, from the first; a tick on which the card draws a generated picture or the neutral tile fails.

What it cannot see: anything between two ticks; and a tick reads what the view holds for its next frame, not the screen.

On develop 4ddd5c3ea2 with the recorder (2026-11-18 23:06): the card was first read at tick 23 drawing bob's generated
picture, and his photo from tick 25, so its first two frames showed the default avatar. The row fails there, as the
owner reported.
"""

from __future__ import annotations

import json
import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import rows_a16 as a16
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


def judge_card(ticks: List[Dict[str, Any]]) -> Tuple[List[str], str]:
    """The ticks of a card's opening: every tick that reads the card's picture must read a photo, from the first; returns
    the problems and a summary."""
    problems: List[str] = []
    first: Optional[Dict[str, Any]] = None
    kinds: List[str] = []
    for tick in ticks:
        if "pictures" not in tick:
            raise Fail(f"tick {tick.get('tick')} carries no pictures: the copy's driver does not read them per tick")
        card = [p for p in tick["pictures"] if p.get("source") == CARD]
        if not card:
            continue
        if first is None:
            first = tick
        kind = "+".join(sorted(str(p.get("kind")) for p in card))
        if not kinds or kinds[-1].split(" ")[0] != kind:
            kinds.append(f"{kind} from tick {tick['tick']} ({tick['at']:.3f} s)")
        wrong = [p for p in card if p.get("kind") != "photo"]
        if wrong and len(problems) < 4:
            problems.append(f"tick {tick['tick']} ({tick['at']:.3f} s): the card draws "
                            + ", ".join(f"{p.get('kind')} of {p.get('owner') or 'nobody'}" for p in wrong)
                            + (", its first frame" if tick is first else "") + ", not the photo")
    if first is None:
        problems.append(f"no tick of {len(ticks)} reads the profile card's picture")
    summary = f"{len(ticks)} ticks; the card's picture: " + ("; ".join(kinds) if kinds else "never read")
    return problems, summary


@row("K17", "A profile card shows its person's photo from its first frame, never the default avatar a frame before it",
     unlocked=True)
def k17(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    photo = c2.upload(bob, c2.png(96, 96), "image/png", "bob-photo.png")
    bob.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(bob.user_id)}/avatar_url", {"avatar_url": photo})
    tag = secrets.token_hex(2)
    name = f"Plans {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    words = f"hello from bob {tag}"
    bob.send_text(room, words)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{name}”", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_transcript_shows(t, app, name, words, 30)
    t.wait(f"bob's message “{words}”", lambda: a16.message_cell(app, words), 20)

    def show_profile(query: str, element: Dict[str, Any]) -> Any:
        show = next((a for a in element.get("actions", []) if a.startswith("Name:Show Profile")), None)
        if show is None:
            raise Fail(f"bob's message offers no Show Profile action ({element.get('actions')})")
        return app.ax("action", query, show)

    record(app, "start")
    time.sleep(0.3)
    try:
        # Found again at the act by its words in the transcript (rowcheck's seventh rule).
        kit.act_on_message(app, "bob's message's Show Profile", lambda: a16.message_cell(app, words), show_profile,
                           read_back=True)
        time.sleep(2.0)
    finally:
        ticks = record(app, "stop")
    (t.folder / "ticks.jsonl").write_text("\n".join(json.dumps(tick) for tick in ticks))
    problems, summary = judge_card(ticks)
    t.note(f"opening bob's profile card: {summary}; ticks kept in {t.folder / 'ticks.jsonl'}")
    if not any(p.get("kind") == "photo" for tick in ticks for p in tick.get("pictures", []) if p.get("source") == CARD):
        problems.append("the card never drew bob's photo during the read")
    if problems:
        raise Fail(" | ".join(problems))
