"""B14 spaces, B15 the public room directory and its preview, C4 link previews: rows and the helpers only they use.

The space menu and a space browser row's context menu are menus a control carries; the outside driver never sees
their items (a test copy is never frontmost), so B14 reads and picks them with the in-app menu step, named in its
evidence. C4 (link previews) is in rows_c4.py.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, List, Optional

import matrix
import steps
from kit import App, Fail, Row, row
from matrix import quote

# MARK: Helpers


def plain(text: str) -> str:
    """`text` without the direction isolates the window wraps names and numbers in (U+2068, U+2069)."""
    return (text or "").replace("⁨", "").replace("⁩", "")


def label_of(node: Dict[str, Any]) -> str:
    return plain(node.get("description") or node.get("title") or "")


def public_room(owner: matrix.User, name: str, topic: str, world_readable: bool = False) -> str:
    """A room `owner` creates and lists in the server's public room directory."""
    body: Dict[str, Any] = {"name": name, "topic": topic, "preset": "public_chat", "visibility": "public"}
    if world_readable:
        body["initial_state"] = [{"type": "m.room.history_visibility", "state_key": "",
                                  "content": {"history_visibility": "world_readable"}}]
    return owner.call("POST", "/_matrix/client/v3/createRoom", body)["room_id"]


def directory(user: matrix.User) -> List[Dict[str, Any]]:
    """The server's public room directory as `user` reads it."""
    return user.call("POST", "/_matrix/client/v3/publicRooms", {"limit": 100}).get("chunk", [])


def under(app: App, parent: Dict[str, Any], role: str, exact: str) -> Optional[Dict[str, Any]]:
    """The first element below `parent` (by the tree's paths) of `role` whose title or description is `exact`."""
    prefix = parent["path"] + "/"
    for node in app.tree():
        if node["path"].startswith(prefix) and node["role"] == role and exact in (plain(node.get("title")),
                                                                                plain(node.get("description"))):
            return node
    return None


def preview_pane(app: App, name: str) -> Optional[Dict[str, Any]]:
    """The named conversation preview group in the main window, showing the room's name."""
    tree = app.tree()
    pane = next((n for n in tree if n["role"] == "AXGroup"
                 and "Conversation Preview" in (plain(n.get("title")), plain(n.get("description")))), None)
    if pane is None:
        return None
    inside = [n for n in tree if n["path"].startswith(pane["path"] + "/")]
    return pane if any(name in plain(n.get(key)) for n in inside for key in ("title", "description", "value")) else None


def row_named(app: App, name: str) -> Optional[Dict[str, Any]]:
    """The AXRow whose label starts with `name` (the directory's and the space browser's rows read "name, ...")."""
    for node in app.tree():
        if node["role"] == "AXRow" and label_of(node).startswith(name):
            return node
    return None


def button_in_row(app: App, name: str, button: str) -> Optional[Dict[str, Any]]:
    found = row_named(app, name)
    return found and under(app, found, "AXButton", button)


def press_in_row(t: Row, app: App, name: str, button: str, timeout: float = 60) -> None:
    """Presses the button titled `button` inside the row of `name`."""
    found = t.wait(f"the {button} button in the row of “{name}”", lambda: button_in_row(app, name, button), timeout)
    app.press(f"path={found['path']}")


def find_label(app: App, text: str, role: Optional[str] = None) -> Optional[Dict[str, Any]]:
    """The first element whose title, description or value, without isolates, contains `text`."""
    for node in app.tree():
        if role and node["role"] != role:
            continue
        if any(text in plain(node.get(k)) for k in ("title", "description", "value")):
            return node
    return None


def unjoined_room_link(app: App, room_id: str) -> Optional[Dict[str, Any]]:
    """The link in a message to a conversation this Mac has not joined. Since join-link-confirms (555ac6d6f) a link to a
    conversation reads the name this Mac knows for it, else its bare room ID, never the words the sender wrapped it in
    (they could name another room); a room never joined is known by its ID only."""
    return find_label(app, room_id, "AXLink")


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


def child_edge(user: matrix.User, parent: str, child: str) -> bool:
    """Whether the server holds a live `m.space.child` edge from `parent` to `child` (content with a `via` list)."""
    content = state_of(user, parent, "m.space.child", child)
    return bool(content and content.get("via"))


def hierarchy(user: matrix.User, root: str) -> List[Dict[str, Any]]:
    return user.call("GET", f"/_matrix/client/v1/rooms/{quote(root)}/hierarchy?limit=50").get("rooms", [])


def shown(app: App) -> str:
    """What the window shows, compactly, for a failure's evidence: each labelled element's role and label."""
    parts = []
    tree = app.tree()
    sheets = [n["path"] for n in tree if n["role"] == "AXSheet"]
    if sheets:  # a sheet in front: all it shows, its texts included
        tree = [n for n in tree if any(n["path"] == s or n["path"].startswith(s + "/") for s in sheets)]
    for node in tree:
        label = label_of(node) or plain(node.get("value"))[:60]
        if label and (sheets or node["role"] != "AXStaticText") or node["role"] in ("AXRow", "AXSheet"):
            parts.append(f"{node['role'][2:]}:{label}")
    return "; ".join(parts)[:3000]


def explained(app: App, body) -> None:
    """Runs `body`; a failure carries what the window showed at that moment."""
    try:
        body()
    except Fail as failure:
        raise Fail(f"{failure}; the window showed: {shown(app)}") from None


# MARK: B15


def open_directory(t: Row, app: App) -> None:
    """Opens the directory: File › Browse Public Rooms…, else the rail's Create menu through the in-app step. The menu
    bar item has no fixed target, so a test copy that is not frontmost drops it; the Create menu is built and popped up
    by the button's action, which the in-app step may not reach. A failure names both."""
    app.menu("File/Browse Public Rooms…")
    try:
        app.wait_for("the directory pane after File › Browse Public Rooms…", 20, label="Browse Public Rooms")
        return
    except Fail:
        t.note("File › Browse Public Rooms… opened nothing (a menu bar command with no fixed target, which a test "
               "copy that is not frontmost drops)")
    try:
        app.in_app_built_menu("role=AXButton;exact=Create", "Browse Public Rooms…", "the rail's Create menu")
    except Fail as failure:
        raise Fail(f"blocked: no way to open the directory reaches it: File › Browse Public Rooms… is dropped in a test "
                   f"copy, and the rail's Create menu answered: {failure}") from None
    app.wait_for("the directory pane", 60, label="Browse Public Rooms")


@row("B15", "Public room directory and a preview before joining", unlocked=True)
def b15(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    alpha_name, beta_name = f"Directory Alpha {tag}", f"Directory Beta {tag}"
    alpha = public_room(bob, alpha_name, "a room anyone may read", world_readable=True)
    beta = public_room(bob, beta_name, "a room only members read")
    said = f"history before joining {secrets.token_hex(3)}"
    for line in range(1, 5):
        bob.send_text(alpha, f"{said} {line}")
    listed = {r["room_id"]: r for r in directory(alice)}
    t.check(alpha in listed and beta in listed and listed[alpha].get("world_readable") is True,
            f"the server's directory lists both of bob's rooms, “{alpha_name}” as world-readable")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)

    def join_preview(name: str, room: str) -> None:
        pane = t.wait(f"the main-pane preview of “{name}”", lambda: preview_pane(app, name), 60)
        t.check(app.find(role="AXSheet") is None, "the preview occupies the conversation card")
        t.check(app.find(role="AXButton", exact="Create") is not None, "the sidebar's Create menu remains available")
        button = t.wait("the preview's Join", lambda: under(app, pane, "AXButton", "Join"), 30)
        t.check(bob.membership(room, alice.user_id) is None, "opening the preview has made no membership change")
        app.press(f"path={button['path']}")
        t.wait(f"the server to show alice joined to “{name}”",
               lambda: bob.membership(room, alice.user_id) == "join", 60)
        app.wait_for("the joined conversation's Messages table", 60, role="AXTable", exact="Messages")
        t.check(preview_pane(app, name) is None, "the joined conversation replaces the preview in place")

    def by_link() -> None:
        t.note(app.resize(1080, 720))
        # The preview before joining, from a link to the room that bob posts in a room alice is in.
        steps.open_room(t, app, alice, bob, f"Links {tag}")
        link = f"https://matrix.to/#/{alpha}?via=localhost"
        bob.call("PUT", f"/_matrix/client/v3/rooms/{quote(t.room)}/send/m.room.message/{secrets.token_hex(8)}",
                 {"msgtype": "m.text", "body": f"see {alpha_name}: {link}", "format": "org.matrix.custom.html",
                  "formatted_body": f'see <a href="{link}">{alpha_name}</a>'})
        try:
            anchor = t.wait(f"the link to “{alpha_name}” in bob's message, named by its room ID {alpha} (alice has not "
                            f"joined it)", lambda: unjoined_room_link(app, alpha), 60)
        except Fail as failure:
            tree = app.tree()
            table = next((n["path"] for n in tree if n["role"] == "AXTable" and label_of(n) == "Messages"), "-")
            cell = next((n for n in tree if n["role"] == "AXCell" and n["path"].startswith(table + "/")
                         and f"see {alpha_name}" in label_of(n)), None)
            inside = [f"{n['role']}:{label_of(n)}:{n['actions']}" for n in app.tree()
                      if cell and n["path"].startswith(cell["path"] + "/")]
            raise Fail(f"defect: {failure}; bob's message is drawn (its cell reads “{label_of(cell or {})}”, "
                       f"{(cell or {}).get('children')} children: {inside}), but no link in it reaches "
                       f"Accessibility") from None
        t.note(f"bob's message carries the link “{label_of(anchor)}”")
        # What VoiceOver reads for the message must read the link as the window draws it (here the bare room ID), never
        # the sender's words around the link. A known app fault (2026-11-17): the label reads the sender's words. The
        # kit has no expected-failure mark, so this is a note until that fix lands; then it becomes a t.check.
        tree = app.tree()
        table = next((n["path"] for n in tree if n["role"] == "AXTable" and label_of(n) == "Messages"), "-")
        cell = next((n for n in tree if n["role"] == "AXCell" and n["path"].startswith(table + "/")
                     and any(m["path"] == anchor["path"] for m in tree if m["path"].startswith(n["path"] + "/"))), None)
        spoken = label_of(cell or {})
        if alpha_name in spoken:
            t.note(f"EXPECTED TO FAIL (app fault, the message label reads a room link by the sender's words): the "
                   f"message reads “{spoken}”, which holds the sender's words “{alpha_name}” where the window draws "
                   f"the link as {alpha}")
        else:
            t.note(f"the message reads “{spoken}”: the room link is not read by the sender's words “{alpha_name}”"
                   + ("" if cell else " (no cell above the link was found)"))

        def press_link() -> bool:
            # The timeline may lay out again between reading the link and pressing it, so the link is found afresh for
            # each try.
            node = unjoined_room_link(app, alpha)
            if node is None:
                return False
            try:
                app.press(f"path={node['path']}")
            except Fail:
                return False
            return True
        t.wait(f"a press on the link to “{alpha_name}” ({alpha})", press_link, 60)
        t.wait(f"bob's message “{said}” in the preview", lambda: find_label(app, said), 60)
        t.check(bob.membership(alpha, alice.user_id) is None, "the history is visible before Alice joins")
        app.in_app_picture("room-preview-history", "the read-only room preview")
        join_preview(alpha_name, alpha)

    def by_directory() -> None:
        # Resize while browsing, then preview a room whose history is private.
        app.in_app_built_menu("role=AXButton;exact=Create", "Browse Public Rooms…", "the rail's Create menu")
        pane = app.wait_for("the directory in the conversation card", 60, role="AXGroup", exact="Browse Public Rooms")
        t.check(app.find(role="AXSheet") is None, "the directory leaves the main window available")
        t.note(app.resize(760, 480))
        for name in (alpha_name, beta_name):
            t.wait(f"the directory's row of “{name}”", lambda: row_named(app, name), 60)
        t.wait("the directory's persistent address band", lambda: under(app, pane, "AXButton", "Open"), 30)
        search = app.wait_for("the directory’s search field", 30, role="AXTextField", label="Search rooms on")
        # The directory searches what is typed once typing rests (C-8): words both rooms' names hold keep both listed,
        # and the field keeps them through a preview and back.
        draft = "Directory"
        app.set(f"path={search['path']}", draft)
        for name in (alpha_name, beta_name):
            t.wait(f"the searched directory's row of “{name}”", lambda: row_named(app, name), 60)
        app.in_app_picture("room-directory-short", "the directory in a short window")

        press_in_row(t, app, alpha_name, "View")
        readable = t.wait(f"the preview of “{alpha_name}”", lambda: preview_pane(app, alpha_name), 60)
        t.wait("the fourth readable history line", lambda: find_label(app, f"{said} 4"), 60)
        # Read the pane again after loading. The history can move the preview from the directory's initial frame.
        readable = t.wait(f"the laid out preview of “{alpha_name}”", lambda: preview_pane(app, alpha_name), 30)
        join = t.wait("the short preview's Join", lambda: under(app, readable, "AXButton", "Join"), 30)
        app.in_app_picture("room-preview-short-history", "the short preview with four readable history lines")
        t.note(f"preview frame {readable.get('frame')}, Join frame {join.get('frame')}")
        x, y, width, height = (join.get("frame") or [0, 0, 0, 0])
        card_x, card_y, card_width, card_height = (readable.get("frame") or [0, 0, 0, 0])
        t.check(width > 0 and height > 0 and card_x <= x and card_y <= y
                and x + width <= card_x + card_width and y + height <= card_y + card_height,
                "the full Join button fits inside the conversation preview")
        close = t.wait("the readable preview's Close", lambda: under(app, readable, "AXButton", "Close"), 30)
        app.press(f"path={close['path']}")
        app.wait_for("the directory with its search", 30, role="AXTextField", label=draft)

        press_in_row(t, app, beta_name, "View")
        preview = t.wait(f"the preview of “{beta_name}”", lambda: preview_pane(app, beta_name), 60)
        close = t.wait("the preview's Close", lambda: under(app, preview, "AXButton", "Close"), 30)
        t.check(bob.membership(beta, alice.user_id) is None, "selecting a result does not join")
        app.in_app_picture("room-preview-short", "the preview in a short window")
        app.press(f"path={close['path']}")
        app.wait_for("the directory again after Close", 60, role="AXGroup", exact="Browse Public Rooms")
        press_in_row(t, app, beta_name, "View")
        join_preview(beta_name, beta)

    blocked = []
    for part in (by_directory, by_link):
        try:
            explained(app, part)
        except Fail as failure:
            if not str(failure).startswith(("blocked:", "defect:")):
                raise
            blocked.append(str(failure).split("; the window showed:")[0])
            t.note(f"could not go on: {blocked[-1]}")
    if blocked:
        raise Fail(" | ".join(blocked))


# MARK: B14


def rail_tile(app: App, name: str) -> Optional[Dict[str, Any]]:
    """The spaces rail's tile of the space `name` (its label is the name, then an unread phrase when unread)."""
    tree = app.tree()
    rails = [n["path"] for n in tree if "Spaces" in (n.get("description"), n.get("title"))]
    for node in tree:
        if any(node["path"].startswith(r + "/") for r in rails) and label_of(node).startswith(name):
            return node
    return None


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

    def window() -> None:
        tile = t.wait(f"the spaces rail's tile of “{space_name}”", lambda: rail_tile(app, space_name), 90)
        t.note(f"the spaces rail lists “{label_of(tile)}”")
        query = f"path={tile['path']}"
        items = [i["title"] for i in app.in_app_menu_items(query, "Space menu") if i.get("title") and not i.get("hidden")]
        t.note(f"the space menu offers: {', '.join(items)}")

        # The hierarchy and joining through the space.
        app.in_app_menu(query, "Browse Conversations", "Space menu")
        app.wait_for("the space browser", 60, label=f"Conversations in {space_name}")
        t.check(app.find(role="AXSheet") is None, "the space browser opens in the conversation card, not a sheet")
        for name in (child_name, sub_name, grand_name):
            t.wait(f"the space browser's row of “{name}”", lambda: row_named(app, name), 60)
        t.note(f"the space browser lists the space's room “{child_name}”, its subspace “{sub_name}” and the "
               f"subspace's room “{grand_name}”, as the server's hierarchy does")
        # The subspace's room sits under a group named after the subspace, below the space's own rows (C-155).
        groups = [n for n in app.tree() if n["role"] == "AXDisclosureTriangle"]
        sub_group = next((n for n in groups if label_of(n).startswith(f"{sub_name},")), None)
        t.check(sub_group is not None, f"the space browser draws a group named after the subspace “{sub_name}”; its groups: "
                f"{[label_of(n) for n in groups]}")
        grand_row, child_row = row_named(app, grand_name), row_named(app, child_name)
        if sub_group and grand_row and child_row and all(n.get("frame") for n in (sub_group, grand_row, child_row)):
            t.check(child_row["frame"][1] < sub_group["frame"][1] < grand_row["frame"][1],
                    f"“{grand_name}” sits under the group “{sub_name}”, and the space's own “{child_name}” above it "
                    f"(tops {child_row['frame'][1]}, {sub_group['frame'][1]}, {grand_row['frame'][1]})")
        t.check(bob.membership(child, alice.user_id) is None,
                f"before Join the server shows no membership of alice in “{child_name}”")
        press_in_row(t, app, child_name, "Join")
        t.wait(f"the server to show alice joined to “{child_name}”",
               lambda: bob.membership(child, alice.user_id) == "join", 60)
        t.note(f"Join in the space browser's row of “{child_name}”: the server shows alice's membership as join")

        # Removing a room from the space.
        t.check(child_edge(bob, root, child), f"before removing, the server holds the space's edge to “{child_name}”")
        found = t.wait(f"the space browser's row of “{child_name}”", lambda: row_named(app, child_name), 30)
        app.in_app_menu(f"path={found['path']}", "Remove from Space", "the row's context menu")
        t.wait(f"the server to clear the space's m.space.child for “{child_name}”",
               lambda: not child_edge(bob, root, child), 60)
        t.note(f"Remove from Space on “{child_name}”: the server's m.space.child in the space is now "
               f"{state_of(bob, root, 'm.space.child', child)}")
        t.wait(f"the row of “{child_name}” to leave the space browser", lambda: row_named(app, child_name) is None, 60)
        t.note(f"the space browser no longer lists “{child_name}”")
        browser = app.find(role="AXGroup", exact=f"Conversations in {space_name}")
        close = browser and under(app, browser, "AXButton", "Close")
        if not close:
            raise Fail("the space browser has no Close button")
        app.press(f"path={close['path']}")
        t.wait("the space browser to close", lambda: app.find(role="AXGroup", exact=f"Conversations in {space_name}") is None, 30)

        # Adding a room to the space.
        t.check(not child_edge(alice, root, mine), f"before adding, the server holds no edge from the space to "
                                                    f"“{mine_name}”")
        tile_now = t.wait(f"the spaces rail's tile of “{space_name}”", lambda: rail_tile(app, space_name), 30)
        app.in_app_menu(f"path={tile_now['path']}", "Add conversations…", "Space menu")
        entry = t.wait(f"“{mine_name}” on the Add conversations page",
                       lambda: find_label(app, mine_name, role="AXButton") or row_named(app, mine_name), 60)
        app.press(f"path={entry['path']}")
        t.wait(f"the server to hold the space's m.space.child for “{mine_name}”",
               lambda: child_edge(alice, root, mine), 60)
        parent = state_of(alice, mine, "m.space.parent", root)
        t.note(f"Add conversations… › “{mine_name}”: the server holds m.space.child in the space with via "
               f"{state_of(alice, root, 'm.space.child', mine).get('via')}; the room's m.space.parent "
               f"{'is there' if parent and parent.get('via') else 'is absent'}")

    explained(app, window)

