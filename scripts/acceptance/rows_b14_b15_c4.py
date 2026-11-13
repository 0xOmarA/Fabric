"""B14 spaces, B15 the public room directory, C4 link previews: rows and the helpers only they use.

Two limits of driving a background app through Accessibility stop these rows today (2026-11-13, develop c621acf85):

- The menu bar's window commands (File › Browse Public Rooms…, Create Space…, View › <space>) are disabled while the
  suite app is not active, because they go to the main window's router through the key window's responder chain and
  the runner never activates the app. `app.menu` reaches only app-wide items such as Quit.
- A pop-up menu (the list header's space menu, a rail tile's AXShowMenu, the rail's Create menu) opens on screen but
  its items are never exposed to the driver, so no item can be pressed, and an open one sits on the owner's display.

The rows keep the checks they will run once a suite bundle can reach those commands; until then they fail at the
blocked step and say so. C4 is not automated: the app has no link previews.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, List, Optional

import matrix
import steps
from kit import App, Fail, Row, row
from matrix import quote

# MARK: Helpers


def public_room(owner: matrix.User, name: str, topic: str) -> str:
    """A room `owner` creates and lists in the server's public room directory."""
    body = {"name": name, "topic": topic, "preset": "public_chat", "visibility": "public"}
    return owner.call("POST", "/_matrix/client/v3/createRoom", body)["room_id"]


def directory(user: matrix.User, term: str = "") -> List[Dict[str, Any]]:
    """The server's public room directory as `user` reads it, filtered by `term` like the app's search."""
    body: Dict[str, Any] = {"limit": 100}
    if term:
        body["filter"] = {"generic_search_term": term}
    return user.call("POST", "/_matrix/client/v3/publicRooms", body).get("chunk", [])


def node_under(app: App, parent: Dict[str, Any], **query: Any) -> Optional[Dict[str, Any]]:
    """The first element below `parent` (by the tree's paths) matching role and exact title or description."""
    prefix = parent["path"] + "/"
    for node in app.tree():
        if not node["path"].startswith(prefix):
            continue
        if query.get("role") and node["role"] != query["role"]:
            continue
        if query.get("exact") and query["exact"] not in (node.get("title"), node.get("description")):
            continue
        return node
    return None


def row_named(app: App, name: str) -> Optional[Dict[str, Any]]:
    """The AXRow whose label starts with `name` (the directory's and the space browser's rows read "name, ...")."""
    for node in app.tree():
        if node["role"] == "AXRow" and any((node.get(k) or "").startswith(name) for k in ("title", "description")):
            return node
    return None


def press_in_row(t: Row, app: App, name: str, button: str, timeout: float = 30) -> None:
    """Presses the button titled `button` inside the row of `name`."""
    found = t.wait(f"the {button} button in the row of “{name}”",
                   lambda: (lambda r: r and node_under(app, r, role="AXButton", exact=button))(row_named(app, name)),
                   timeout)
    app.press(f"path={found['path']}")


def space(owner: matrix.User, name: str, invite: Optional[List[str]] = None) -> str:
    """A public space `owner` creates."""
    body = {"name": name, "preset": "public_chat", "creation_content": {"type": "m.space"}, "invite": invite or []}
    return owner.call("POST", "/_matrix/client/v3/createRoom", body)["room_id"]


def place(owner: matrix.User, parent: str, child: str) -> None:
    """Writes `child` into `parent` as the spec's `m.space.child` (and the child's `m.space.parent`)."""
    owner.call("PUT", f"/_matrix/client/v3/rooms/{quote(parent)}/state/m.space.child/{quote(child)}",
               {"via": ["localhost"]})
    owner.call("PUT", f"/_matrix/client/v3/rooms/{quote(child)}/state/m.space.parent/{quote(parent)}",
               {"via": ["localhost"], "canonical": True})


def state_of(user: matrix.User, room: str, event_type: str, key: str) -> Optional[Dict[str, Any]]:
    try:
        return user.call("GET", f"/_matrix/client/v3/rooms/{quote(room)}/state/{event_type}/{quote(key)}")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def hierarchy(user: matrix.User, root: str) -> List[Dict[str, Any]]:
    return user.call("GET", f"/_matrix/client/v1/rooms/{quote(root)}/hierarchy?limit=50").get("rooms", [])


def shown(app: App) -> str:
    """What the window shows, compactly, for a failure's evidence: each labelled element's role and label."""
    parts = []
    for node in app.tree():
        label = node.get("title") or node.get("description") or (node.get("value") or "")[:40]
        if label and node["role"] not in ("AXStaticText",) or node["role"] == "AXRow":
            parts.append(f"{node['role'][2:]}:{label}")
    return "; ".join(parts)[:3000]


def explained(t: Row, app: App, body) -> None:
    """Runs `body`; a failure carries what the window showed at that moment."""
    try:
        body()
    except Fail as failure:
        raise Fail(f"{failure}; the window showed: {shown(app)}") from None


# MARK: B15


@row("B15", "Public room directory and a preview before joining", unlocked=True)
def b15(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    alpha_name, beta_name = f"Directory Alpha {tag}", f"Directory Beta {tag}"
    alpha = public_room(bob, alpha_name, "the first listed room")
    beta = public_room(bob, beta_name, "the second listed room")
    listed = {r["room_id"] for r in directory(alice)}
    t.check({alpha, beta} <= listed, f"the server's directory lists both of bob's public rooms ({len(listed)} rooms)")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)

    def window() -> None:
        app.wait_for("the main window", 60, role="AXRadioButton", label="Home")
        app.menu("File/Browse Public Rooms…")
        try:
            app.wait_for("the directory sheet", 30, label="Browse Public Rooms")
        except Fail:
            raise Fail("blocked: File › Browse Public Rooms… opened nothing; while the suite app is in the background "
                       "its window commands in the menu bar are disabled (no key window), and the rail's Create "
                       "menu, the only other way to the directory, is a pop-up menu the driver cannot reach") from None
        for name in (alpha_name, beta_name):
            found = t.wait(f"the directory's row of “{name}”", lambda: row_named(app, name), 60)
            t.note(f"the directory shows “{found.get('description') or found.get('title')}”")
        press_in_row(t, app, alpha_name, "Join")
        t.wait(f"the server to show alice joined to “{alpha_name}”",
               lambda: bob.membership(alpha, alice.user_id) == "join", 60)
        t.note(f"Join in the row of “{alpha_name}”: the server shows alice's membership as join")
        t.check(bob.membership(beta, alice.user_id) is None,
                f"the server shows no membership of alice in “{beta_name}”, which she did not join")
        t.wait(f"the row of “{alpha_name}” to drop its Join button",
               lambda: (lambda r: r and not node_under(app, r, role="AXButton", exact="Join"))(row_named(app, alpha_name)),
               60)
        label = (row_named(app, alpha_name) or {}).get("description", "")
        t.note(f"the row of “{alpha_name}” no longer offers Join; it reads “{label}”"
               + ("" if "joined" in label.lower() else " (its accessibility label does not say Joined)"))
        t.note("not checked yet: the preview before joining (the directory's View), which is not on develop yet")

    explained(t, app, window)


# MARK: B14


def rail_tile(app: App, name: str) -> Optional[Dict[str, Any]]:
    """The spaces rail's tile of the space `name` (its label is the name, then an unread phrase when unread)."""
    tree = app.tree()
    rails = [n["path"] for n in tree if n.get("description") == "Spaces" or n.get("title") == "Spaces"]
    for node in tree:
        if any(node["path"].startswith(r + "/") for r in rails) and \
                any((node.get(k) or "").startswith(name) for k in ("title", "description")):
            return node
    return None


# Whether the driver can press an item of a pop-up menu (see the module's docstring). While it cannot, a row does not
# open one at all: it would stay on the owner's display.
POPUP_MENUS_REACHABLE = False


def isolated(text: str) -> str:
    """`text` as the window labels a name inside a phrase: between Unicode first-strong and pop isolates."""
    return f"\u2068{text}\u2069"


def space_menu(t: Row, app: App, name: str, item: str) -> None:
    """Opens the space menu of `name` from the list header's "<name>, space menu" button and chooses `item`."""
    header = app.wait_for(f"the list header's space menu of “{name}”", 60, exact=f"{isolated(name)}, space menu")
    if not POPUP_MENUS_REACHABLE:
        raise Fail(f"blocked: “{item}” is only in the space menu, a pop-up menu whose items the driver cannot reach "
                   f"(the header's {header['role']} “{header['description']}” opens it; the menu bar has no "
                   f"equivalent that works while the app is in the background)")
    app.press(f"path={header['path']}")
    found = t.wait(f"the space menu's item “{item}”",
                   lambda: app.find(role="AXMenuItem", exact=item), 30)
    app.press(f"path={found['path']}")


def child_edge(user: matrix.User, parent: str, child: str) -> bool:
    """Whether the server holds a live `m.space.child` edge from `parent` to `child` (one with a `via` list)."""
    content = state_of(user, parent, "m.space.child", child)
    return bool(content and content.get("via"))


@row("B14", "Spaces: list, hierarchy, add and remove rooms, join through a space", unlocked=True)
def b14(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    space_name, child_name, sub_name = f"Space {tag}", f"Space child {tag}", f"Subspace {tag}"
    grand_name, mine_name = f"Grandchild {tag}", f"Mine {tag}"
    root = space(bob, space_name, invite=[alice.user_id])
    child = public_room(bob, child_name, "a room of the space")
    sub = space(bob, sub_name)
    grand = public_room(bob, grand_name, "a room of the subspace")
    for parent, kid in ((root, child), (root, sub), (sub, grand)):
        place(bob, parent, kid)
    levels = bob.call("GET", f"/_matrix/client/v3/rooms/{quote(root)}/state/m.room.power_levels/")
    levels.setdefault("users", {})[alice.user_id] = 100
    bob.call("PUT", f"/_matrix/client/v3/rooms/{quote(root)}/state/m.room.power_levels/", levels)
    mine = alice.create_room(mine_name)
    alice.join(root)
    tree = {r["room_id"] for r in hierarchy(alice, root)}
    t.check({root, child, sub, grand} <= tree,
            f"the server's hierarchy of “{space_name}” holds the room, the subspace and its grandchild ({len(tree)} rooms)")

    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tile = t.wait(f"the spaces rail's tile of “{space_name}”", lambda: rail_tile(app, space_name), 90)
    t.note(f"the spaces rail lists “{tile.get('description') or tile.get('title')}”")

    app.press(f"path={tile['path']}")
    header = app.wait_for(f"the list to scope to “{space_name}”", 60, exact=f"{isolated(space_name)}, space menu")
    t.note(f"pressing the tile scopes the list: its header reads “{header['description']}”")
    space_menu(t, app, space_name, "Browse Conversations")
    app.wait_for("the space browser", 30, label=f"Conversations in {space_name}")
    for name in (child_name, sub_name):
        t.wait(f"the space browser's row of “{name}”", lambda: row_named(app, name), 60)
    t.note(f"the space browser lists the space's room “{child_name}” and subspace “{sub_name}”, as the server's "
           f"hierarchy does")
    t.check(bob.membership(child, alice.user_id) is None, f"before Join the server shows no membership of alice in "
                                                           f"“{child_name}”")
    press_in_row(t, app, child_name, "Join")
    t.wait(f"the server to show alice joined to “{child_name}”", lambda: bob.membership(child, alice.user_id) == "join",
           60)
    t.note(f"Join in the space browser's row of “{child_name}”: the server shows alice's membership as join")
    app.press("role=AXButton;exact=Close")

    t.check(not child_edge(alice, root, mine), f"before adding, the server holds no edge from the space to “{mine_name}”")
    space_menu(t, app, space_name, "Add conversations…")
    entry = app.wait_for(f"“{mine_name}” on the Add conversations page", 60, label=mine_name, role="AXButton")
    app.press(f"path={entry['path']}")
    t.wait(f"the server to hold the space's m.space.child for “{mine_name}”", lambda: child_edge(alice, root, mine), 60)
    parent = state_of(alice, mine, "m.space.parent", root)
    t.note(f"Add conversations… › “{mine_name}”: the server holds m.space.child in the space with via "
           f"{state_of(alice, root, 'm.space.child', mine).get('via')}; the room's m.space.parent "
           f"{'is there' if parent and parent.get('via') else 'is absent'}")
    t.note("not checked yet: removing a room from a space (the space browser's Remove from Space), which is not on "
           "develop yet")
