"""A6. Two accounts side by side in one app, and switching between them."""

from __future__ import annotations

import secrets
import subprocess
from typing import Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row


def act(t: Row, app: kit.App, command: str, query: str, *extra: str) -> None:
    """`app.<command>(query, ...)`, tried again while the driver answers "no windows" (exit 2): on a Mac at full load the
    app can be too busy to answer Accessibility for a moment. Any other failure of the action fails at once."""
    def attempt() -> bool:
        result = app.ax(command, query, *extra, check=False)
        if result.returncode not in (0, 2):
            raise Fail(f"axdrive {command} {query}: {result.stderr.strip()}")
        return result.returncode == 0

    t.wait(f"the app to answer {command} {query}", attempt, 30, interval=1.0)


def account_tile(app: kit.App, user: matrix.User) -> Optional[Dict]:
    """The rail's account tile: the button whose label is exactly the Matrix ID of the account the window shows."""
    return app.find(role="AXButton", exact=user.user_id)


def menu_items(app: kit.App) -> List[Dict]:
    """The items of the menu the app has open now, if any."""
    return [n for n in app.tree() if n["role"] == "AXMenuItem"]


def label(item: Dict) -> str:
    """What an assistive client reads as a menu item's name: its title, else its description (a row of Slack's menu
    card, which the account menu is since A67, names itself by its description)."""
    return (item.get("title") or item.get("description") or "").strip()


def names(item: Dict) -> List[str]:
    """What an account menu item reads as: Accessibility joins its title, its unread count and its subtitle ("alice,
    @alice:localhost")."""
    return [label(item)] + label(item).split(", ")


def account_menu(t: Row, app: kit.App, shown: matrix.User, pick: str) -> List[str]:
    """Pops up the account menu from `shown`'s rail tile and presses the item `pick` (an item's title, or an account's
    Matrix ID); returns the titles of every item the menu offered.

    The tile's press runs the menu's nested event loop, so it does not return while the menu is open, and a menu of an
    app the driver never activates often closes by itself about a second after it opened (and sometimes stays open).
    So the tile is pressed from a process of its own and the item is pressed while that press is still open, which
    always closes the menu; a menu that closed first is popped up again, up to three times."""
    tile = app.wait_for(f"the rail account tile labelled {shown.user_id}", 20, role="AXButton", exact=shown.user_id)
    last = "the menu never listed an item"
    for _ in range(3):
        press = subprocess.Popen([str(kit.AXDRIVE), "press", str(app.pid), f"path={tile['path']}"],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
        try:
            items = t.wait("the account menu to open", lambda: [n for n in menu_items(app) if label(n)], 15,
                           interval=0.05)
            titles = [label(n) for n in items]
            target = next((n for n in items if pick in names(n)), None)
            if target is None:
                raise Fail(f"the account menu has no item “{pick}”; it offered {titles}")
            if app.ax("press", f"path={target['path']}", check=False).returncode == 0:
                return titles
            last = f"the menu closed before its item “{pick}” could be pressed"
        finally:
            try:
                press.wait(15)
            except subprocess.TimeoutExpired:
                press.kill()
            t.wait("the account menu to close", lambda: not menu_items(app), 15)
    raise Fail(f"choosing “{pick}” in the account menu: {last}, three times")


def lists(titles: List[str], user: matrix.User) -> bool:
    """Whether the account menu's item titles name `user`'s Matrix ID."""
    return any(user.user_id in title for title in titles)


def fabric_devices(user: matrix.User) -> List[str]:
    """The device ids the server lists for `user` other than the runner's own."""
    return sorted(d["device_id"] for d in user.devices() if d["device_id"] != user.device_id)


def shows_account(t: Row, app: kit.App, user: matrix.User, own_room: str, other_room: str, own_text: str,
                  other_text: str) -> None:
    """The window shows `user`: the rail tile names it, the sidebar lists its room and not the other account's, and the
    opened conversation shows the message sent to it and not the one sent to the other account."""
    t.wait(f"the rail account tile to name {user.user_id}", lambda: account_tile(app, user), 20)
    steps.wait_shows_anywhere(t, app, own_room, timeout=30)
    t.check(not steps.shown_of(app, [other_room], own_room),
            f"with {user.user_id} in view the sidebar lists “{own_room}” and not the other account's “{other_room}”")
    act(t, app, "select", f"role=AXCell;label={own_room}")
    steps.wait_open(t, app, own_room)
    steps.wait_transcript_shows(t, app, own_room, own_text, timeout=30)
    t.check(not steps.transcript_shown_of(app, own_room, [other_text], own_text),
            f"the open conversation “{own_room}” shows “{own_text}” sent to {user.user_id} and not “{other_text}” sent "
            f"to the other account")


def send_from(t: Row, app: kit.App, sender: matrix.User, reader: matrix.User, room: str, other_room: str,
              other_reader: matrix.User) -> None:
    """Sends a text from the open conversation and checks on the server that `sender` sent it, once, into `room` only."""
    text = f"from {sender.localpart} {secrets.token_hex(4)}"
    act(t, app, "set", "role=AXTextArea;label=Message", text)
    act(t, app, "press", "role=AXButton;exact=Send")
    found = t.wait(f"“{text}” on the server", lambda: [m for m in reader.texts(room) if m["body"] == text], 20)
    t.check([m["sender"] for m in found] == [sender.user_id],
            f"the server holds “{text}” once, sent by {sender.user_id} ({[m['sender'] for m in found]})")
    absent, why = other_reader.text_absent(other_room, text)
    t.check(absent, f"and not in the other account's room: {why}")


@row("A6", "Two accounts side by side and switching between them", unlocked=True)
def a6(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    app = t.launch(agent=False)

    # Two accounts in the one app.
    alice_device = steps.sign_in(t, app, server, alice)
    app.wait_for("alice's main window", 30, role="AXRadioButton", label="Home")
    titles = account_menu(t, app, alice, "Add Account…")
    t.note(f"alice's account menu offered {titles}; chose Add Account…")
    bob_device = steps.sign_in(t, app, server, bob)
    t.wait("the app to hold two account stores", lambda: len(t.stores()) == 2, 30)
    t.check(fabric_devices(alice) == [alice_device] and fabric_devices(bob) == [bob_device],
            f"the server lists one app device for each account: alice {fabric_devices(alice)}, bob {fabric_devices(bob)}")

    # Another user writes to each account.
    tag = secrets.token_hex(2)
    alice_name, bob_name = f"Alice only {tag}", f"Bob only {tag}"
    alice_room = carol.create_room(alice_name, invite=[alice.user_id])
    bob_room = carol.create_room(bob_name, invite=[bob.user_id])
    alice.join(alice_room)
    bob.join(bob_room)
    to_alice, to_bob = f"for alice {secrets.token_hex(3)}", f"for bob {secrets.token_hex(3)}"
    carol.send_text(alice_room, to_alice)
    carol.send_text(bob_room, to_bob)

    # bob is in view after his sign-in; then alice; each sends.
    shows_account(t, app, bob, bob_name, alice_name, to_bob, to_alice)
    send_from(t, app, bob, carol, bob_room, alice_room, carol)
    titles = account_menu(t, app, bob, alice.user_id)
    t.check(lists(titles, alice) and lists(titles, bob),
            f"the account menu lists both accounts: {titles}")
    shows_account(t, app, alice, alice_name, bob_name, to_alice, to_bob)
    send_from(t, app, alice, carol, alice_room, bob_room, carol)

    # Both still there after a relaunch, on the same devices.
    app.quit()
    second = t.launch(agent=False)
    second.wait_for("the main window after the relaunch", 30, role="AXRadioButton", label="Home")
    steps.find_absent(second, dict(role="AXRadioButton", label="Home"), label="Sign in to Matrix")
    t.note("the relaunch shows the main window (its Home tab read), not the sign-in")
    later = f"after relaunch {secrets.token_hex(3)}"
    carol.send_text(bob_room, later)
    shown = t.wait("the relaunched window's rail to name an account",
                   lambda: next((u for u in (alice, bob) if account_tile(second, u)), None), 30)
    other = bob if shown is alice else alice
    titles = account_menu(t, second, shown, other.user_id)
    t.check(lists(titles, alice) and lists(titles, bob),
            f"after the relaunch (it opened on {shown.user_id}) the account menu still lists both: {titles}")
    if other is bob:
        shows_account(t, second, bob, bob_name, alice_name, later, to_alice)
    else:
        shows_account(t, second, alice, alice_name, bob_name, to_alice, later)
        account_menu(t, second, alice, bob.user_id)
        shows_account(t, second, bob, bob_name, alice_name, later, to_alice)
    t.check(fabric_devices(alice) == [alice_device] and fabric_devices(bob) == [bob_device],
            f"after the relaunch the server still lists only the same device for each account (alice "
            f"{fabric_devices(alice)}, bob {fabric_devices(bob)}): no new sign-in happened")

    # Remove bob; alice is untouched.
    remove_account(t, second, bob)
    t.wait("bob's device to leave the server", lambda: fabric_devices(bob) == [], 30)
    t.check(fabric_devices(alice) == [alice_device],
            f"after removing bob the server lists no app device for bob and still {alice_device} for alice")
    t.wait("the app to hold one account store", lambda: len(t.stores()) == 1, 30)
    last = f"after removal {secrets.token_hex(3)}"
    carol.send_text(alice_room, last)
    t.wait("the window to show alice", lambda: account_tile(second, alice), 30)
    steps.wait_shows_anywhere(t, second, alice_name, timeout=30)
    act(t, second, "select", f"role=AXCell;label={alice_name}")
    steps.wait_transcript_shows(t, second, alice_name, last, timeout=30)
    t.note(f"alice's conversation still receives: “{last}” arrived after bob was removed")
    # Choosing the account the window already shows closes the menu and changes nothing.
    titles = account_menu(t, second, alice, alice.user_id)
    t.check(lists(titles, alice) and not lists(titles, bob),
            f"the account menu now lists alice and not bob: {titles}")


def pressable(app: kit.App, text: str) -> Optional[Dict]:
    """The first enabled control named exactly `text` that answers AXPress."""
    return next((n for n in app.tree() if text in (n.get("title"), n.get("description")) and "AXPress" in n["actions"]
                 and n.get("enabled", True)), None)


def remove_account(t: Row, app: kit.App, user: matrix.User) -> None:
    """Signs `user` out through Settings: Fabric > Settings…, `user`'s pane, Sign Out…, then the question's Sign Out.

    The Settings sidebar's rows carry no accessible name (accounts-rooms.md, defect 1), so they are selected in order
    until the pane's heading shows `user`'s Matrix ID; on another account's pane its Account information tab is pressed."""
    app.menu(f"{kit.plist_value(t.bundle, 'CFBundleName')}/Settings…")
    tried: List[str] = []

    def ready() -> bool:
        tree = app.tree()
        heading = any(n["role"] == "AXStaticText" and n.get("value") == user.user_id for n in tree)
        if heading and pressable(app, "Sign Out…"):
            return True
        tab = next((n for n in tree if n.get("description") == "Account information" and "AXPress" in n["actions"]), None)
        if heading and tab:
            app.ax("press", f"path={tab['path']}", check=False)
            return False
        lists = {n["path"] for n in tree if n.get("description") == "Settings sections"}
        rows = [n["path"] for n in tree if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] in lists]
        untried = [p for p in rows if p not in tried]
        if untried:
            tried.append(untried[0])
            app.ax("select", f"path={untried[0]}", check=False)
        return False

    t.wait(f"Settings to show {user.user_id}'s pane with Sign Out…", ready, 60, interval=1.0)
    act(t, app, "press", f"path={pressable(app, 'Sign Out…')['path']}")
    confirm = t.wait("the sign-out question's Sign Out", lambda: pressable(app, "Sign Out"), 20)
    act(t, app, "press", f"path={confirm['path']}")
    t.note(f"signed {user.user_id} out from Settings (sidebar row {tried[-1] if tried else 'shown'}) > Sign Out… > "
           f"Sign Out")
