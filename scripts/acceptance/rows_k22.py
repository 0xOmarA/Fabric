"""K22. People are named by their names alone (the owner's report of 2026-11-23: in the list of direct messages one person
showed as "Firstname" and another as "Firstname (@firstname:their.server)").

All of them on alice's own server, so nobody is told apart by an ID or a server:

- Robin, in a room "Team" with alice, and a second Robin (the same display name), who writes to alice in a direct
  message mentioning her: build 60's look-alike guard listed that chat as "Robin (@robin2…)";
- Sam, who writes to alice in a direct message that also holds a second Sam (the room's own same-name rule);
- Casey, whose direct message is listed before Casey sets a display name: the row follows the name without being
  selected.

In light and then dark (each a relaunch on the same data, the second with `-AppleInterfaceStyle Dark`): the sidebar, the
DMs tab, the Mentions tab's card and the conversation header name each person alone, and no text of the window holds
"(@". A copy's Mentions tab lists no card for this mention (develop ab9eaa5fa8 too, a fault of its own reported with
section N): the row then says NOT SEEN for the card and still reads the tab for IDs.

What the row cannot show: a person from another server (one tuwunel, one server); `LookAlikeNamesWindowTests` covers
that presentation (the server dimmed after the name).
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List

import kit
import matrix
import rows_owner_1116 as owner
import steps
from kit import Fail, Row, row


def set_name(user: matrix.User, name: str) -> None:
    user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname", {"displayname": name})


def direct_chat(creator: matrix.User, invite: List[str]) -> str:
    """A direct chat `creator` makes with `invite`, with no room name, as a client's New Message makes one."""
    return creator.call("POST", "/_matrix/client/v3/createRoom",
                        {"preset": "trusted_private_chat", "invite": invite, "is_direct": True})["room_id"]


def mention(sender: matrix.User, room: str, target: matrix.User, name: str, words: str) -> None:
    sender.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                {"msgtype": "m.text", "body": f"{name}: {words}",
                 "format": "org.matrix.custom.html",
                 "formatted_body": f'<a href="https://matrix.to/#/{target.user_id}">{name}</a>: {words}',
                 "m.mentions": {"user_ids": [target.user_id]}})


def words_with_ids(app: kit.App) -> List[str]:
    """Every label or text of the window that holds "(@", the composed "name (user id)" form."""
    found = []
    for node in app.tree():
        for key in ("title", "description", "value"):
            text = steps.plain_name(str(node.get(key) or ""))
            if "(@" in text:
                found.append(f"{node['role']} “{text[:80]}”")
    return found


def cell_labels(app: kit.App) -> List[str]:
    return [owner.label(n) for n in app.tree() if n["role"] == "AXCell"]


def mention_card(app: kit.App, name: str) -> bool:
    """Whether the Mentions list (the table "Mentions") holds a card naming `name`."""
    tree = app.tree()
    table = next((n for n in tree if n["role"] in ("AXTable", "AXList", "AXOutline") and owner.label(n) == "Mentions"), None)
    if table is None:
        return False
    inside = [n for n in tree if n["path"].startswith(table["path"] + "/")]
    return any(name in steps.plain_name(" ".join(str(n.get(k) or "") for k in ("title", "description", "value"))) for n in inside)


def choose_tab(t: Row, app: kit.App, tab: str) -> None:
    tile = t.wait(f"the rail's {tab} tile", lambda: owner.rail_tiles(app, []).get(tab), 20)
    app.press(f"path={tile['path']}")
    t.wait(f"the {tab} tab shown", lambda: owner.shown_view(app, []) == tab, 20)


def check_window(t: Row, app: kit.App, names: Dict[str, str], look: str) -> List[str]:
    """Walks the sidebar, the DMs tab, the header of Robin's chat and the Mentions tab; returns what is wrong."""
    problems: List[str] = []
    robin, sam, casey = names["robin"], names["sam"], names["casey"]
    choose_tab(t, app, "Home")
    for name in (robin, casey):
        try:
            steps.wait_listed(t, app, name, 60)
        except Fail:
            problems.append(f"{look}: the sidebar lists no conversation named “{name}”; its cells: {cell_labels(app)[:12]}")
    sams = [c for c in cell_labels(app) if c.startswith(f"{sam} and {sam}") or c.startswith(f"{sam}, {sam}")]
    if not sams:
        problems.append(f"{look}: the sidebar has no row “{sam} and {sam}”; its cells: {cell_labels(app)[:12]}")
    if words_with_ids(app):
        problems.append(f"{look}: the sidebar shows a name with its ID: {words_with_ids(app)[:6]}")
    choose_tab(t, app, "DMs")
    time.sleep(1)
    dms = cell_labels(app)
    t.note(f"{look}: the DMs tab lists {dms[:8]}")
    for name in (robin, casey):
        if not any(c.startswith(name) for c in dms):
            problems.append(f"{look}: the DMs tab lists no “{name}”: {dms[:8]}")
    if words_with_ids(app):
        problems.append(f"{look}: the DMs tab shows a name with its ID: {words_with_ids(app)[:6]}")
    choose_tab(t, app, "Home")
    steps.wait_listed(t, app, robin, 30)
    app.select(f"role=AXCell;label={robin}")
    try:
        steps.wait_open(t, app, robin, 20)
    except Fail:
        problems.append(f"{look}: the header of Robin's chat does not name “{robin}”: {steps.conversation(app).describe()}")
    if words_with_ids(app):
        problems.append(f"{look}: Robin's chat shows a name with its ID: {words_with_ids(app)[:6]}")
    choose_tab(t, app, "Mentions")
    try:
        t.wait(f"the Mentions tab's card from {robin}", lambda: mention_card(app, robin), 60)
    except Fail:
        # Not this row's fault to judge: a copy's Mentions tab lists no card here, on develop ab9eaa5fa8 too (reported
        # with section N); what it does list is still read for IDs below.
        t.note(f"{look}: NOT SEEN: the Mentions tab lists no card from “{robin}” (the Mentions fault reported with section N); "
               f"it shows {owner.window_summary(app)[:12]}")
    if words_with_ids(app):
        problems.append(f"{look}: the Mentions tab shows a name with its ID: {words_with_ids(app)[:6]}")
    return problems


@row("K22", "People are named by their names alone in the sidebar, the DMs tab, the Mentions tab and the header", unlocked=True)
def k22(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    robin, robin2, sam, sam2, casey = (server.register(n) for n in ("robin", "robin2", "sam", "sam2", "casey"))
    tag = secrets.token_hex(2)
    names = {"robin": f"Robin {tag}", "sam": f"Sam {tag}", "casey": f"Casey {tag}"}
    for user, name in ((robin, names["robin"]), (robin2, names["robin"]), (sam, names["sam"]), (sam2, names["sam"])):
        set_name(user, name)
    team = robin.create_room(f"Team {tag}", invite=[alice.user_id])
    alice.join(team)
    robin.send_text(team, "hello team")
    chat = direct_chat(robin2, [alice.user_id])
    alice.join(chat)
    mention(robin2, chat, alice, "alice", f"can you look at this {tag}")
    twins = direct_chat(sam, [alice.user_id, sam2.user_id])
    alice.join(twins)
    sam2.join(twins)
    sam.send_text(twins, "hello from both of us")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    late = direct_chat(casey, [alice.user_id])
    alice.join(late)
    casey.send_text(late, "hi, Casey here")
    # alice's own client marks the three chats direct (`m.direct`), as accepting them in an app would.
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct",
               {robin2.user_id: [chat], sam.user_id: [twins], casey.user_id: [late]})
    t.wait("Casey's chat listed under Casey's ID or localpart",
           lambda: any(c.startswith("casey") or c.startswith("@casey") for c in cell_labels(app)), 60)
    set_name(casey, names["casey"])
    t.wait(f"Casey's row renamed “{names['casey']}” without being selected",
           lambda: any(c.startswith(names["casey"]) for c in cell_labels(app)), 30)
    t.wait("the mention listed in the sidebar", lambda: any(c.startswith(names["robin"]) and "mention" in c for c in cell_labels(app)), 60)
    # A copy without its agent lists in the Mentions tab only what it read at launch, on develop ab9eaa5fa8 too (seen
    # 2026-11-23, reported with section N): the mention comes before sign-in and each look is read in a relaunched copy.
    app.quit()
    light = t.launch(agent=False)
    problems = check_window(t, light, names, "light")
    light.quit()
    dark = t.launch(agent=False, arguments=["-AppleInterfaceStyle", "Dark"])
    problems += check_window(t, dark, names, "dark")
    if problems:
        raise Fail(" | ".join(problems))
