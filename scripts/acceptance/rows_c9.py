"""C9: a message whose picture an edit replaced shows the new picture (the owner's report of 2026-11-17).

Bob sends a picture (FIRST, 4:3), and once the transcript draws it, an edit of that message whose new content is
another picture (SECOND, 3:4, another file in the server's media). The app signs in through a recording proxy, so the
row reads which media it asks for. Checked after the edit, from outside the app:
(a) the app asks for the second picture's media (a thumbnail or the file) after the edit, with its token;
(b) the transcript's drawn picture of that message is the second: an image element named by the second file's name,
    drawn at the second picture's proportions (3:4, within PROPORTION_SLACK), and no image of that message is the first.
Words are never the proof: an edit's new body changes the row's words on develop too, while its picture stayed the old
one. On develop (1dd22865e) the row's picture interest stayed with the replaced media, so (a) and (b) fail; the fix is
`edited-picture-shown-2` (7d5534067, the picture interest follows the row's media).
What the row cannot see: pixels (an image element at the right size can still draw something wrong).
"""

from __future__ import annotations

import secrets
import time
import uuid
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_a10_b20 as b20
import rows_c2 as c2
import steps
from kit import Fail, Row, row

FIRST = (64, 48)
SECOND = (48, 64)
PROPORTION_SLACK = 0.05


def images(app: kit.App) -> List[Dict[str, Any]]:
    """The image elements of the transcript (the table "Messages") with a size, from one outside read."""
    tree = app.tree()
    table = next((n for n in tree if n["role"] == "AXTable" and kit.named(n, steps.TRANSCRIPT)), None)
    if table is None:
        return []
    return [n for n in tree if n["role"] == "AXImage" and n["path"].startswith(table["path"] + "/")
            and (n.get("frame") or [0, 0, 0, 0])[2] > 0 and (n.get("frame") or [0, 0, 0, 0])[3] > 0]


def named(found: List[Dict[str, Any]], name: str) -> Optional[Dict[str, Any]]:
    return next((n for n in found if steps.plain_name(kit.name_of(n)).startswith(name)), None)


def judge(fetched: List[str], found: List[Dict[str, Any]], first: str, second: str) -> List[str]:
    """The problems after the edit: (a) no request for the second picture's media; (b) the drawn picture is not the
    second, at its proportions, or the first is still drawn."""
    problems: List[str] = []
    if not fetched:
        problems.append(f"the app asked for no media of the second picture “{second}” after the edit")
    image = named(found, second)
    if image is None:
        problems.append(f"no drawn image of the edited message is named “{second}” (images: "
                        f"{[kit.name_of(n) for n in found][:6]})")
    else:
        width, height = image["frame"][2], image["frame"][3]
        wanted = SECOND[0] / SECOND[1]
        if abs(width / height - wanted) / wanted > PROPORTION_SLACK:
            problems.append(f"the image named “{second}” is drawn at {width:g} x {height:g}, not the second picture's 3:4")
    if named(found, first) is not None:
        problems.append(f"the replaced picture “{first}” is still drawn")
    return problems


@row("C9", "A message whose picture an edit replaced shows the new picture", unlocked=True)
def c9(t: Row) -> None:
    server = t.server()
    proxy = b20.TokenProxy(server, t.instance.port_base + 9)
    t.cleanups.append(proxy.close)
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, b20.Via(proxy.url), alice)
    tag = secrets.token_hex(2)
    room = steps.open_room(t, app, alice, bob, f"Edited picture {tag}")
    first, second = f"first-picture-{tag}.png", f"second-picture-{tag}.png"
    first_data, second_data = c2.png(*FIRST), c2.png(*SECOND)
    first_mxc = c2.upload(bob, first_data, "image/png", first)
    original = c2.send_media(bob, room, "m.image", first, first_mxc,
                             {"mimetype": "image/png", "size": len(first_data), "w": FIRST[0], "h": FIRST[1]})
    t.wait(f"the first picture “{first}” drawn in the transcript", lambda: named(images(app), first), 30)
    second_mxc = c2.upload(bob, second_data, "image/png", second)
    second_id = second_mxc.rsplit("/", 1)[-1]
    info = {"mimetype": "image/png", "size": len(second_data), "w": SECOND[0], "h": SECOND[1]}
    edited_at = time.monotonic()
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}", {
        "msgtype": "m.image", "body": f"* {second}", "url": second_mxc, "info": info,
        "m.new_content": {"msgtype": "m.image", "body": second, "filename": second, "url": second_mxc, "info": info},
        "m.relates_to": {"rel_type": "m.replace", "event_id": original}})

    def shown() -> Optional[bool]:
        fetched = [r for r in proxy.seen(edited_at) if second_id in r["path"] and "/media/" in r["path"]]
        return True if fetched and named(images(app), second) is not None else None

    try:
        t.wait(f"the second picture “{second}” fetched and drawn after the edit", shown, 30)
    except Fail:
        pass
    fetched = [f"{r['method']} {r['path']} -> {r.get('status')}" for r in proxy.seen(edited_at)
               if second_id in r["path"] and "/media/" in r["path"]]
    problems = judge(fetched, images(app), first, second)
    if problems:
        raise Fail(" | ".join(problems))
    t.check(True, f"after bob's edit the app fetched the second picture ({fetched[0]}) and the message draws it, named "
                  f"“{second}” at 3:4, and no longer the first")
