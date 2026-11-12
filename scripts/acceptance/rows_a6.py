"""A6. Two accounts side by side in one app, and switching between them."""

from __future__ import annotations

import secrets
from typing import Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row


def account_tile(app: kit.App, user: matrix.User) -> Optional[Dict]:
    """The rail's account tile: the button whose label is exactly the Matrix ID of the account the window shows."""
    return app.find(role="AXButton", exact=user.user_id)


def menu_items(app: kit.App) -> List[Dict]:
    """The items of the menu the app has open now, if any."""
    return [n for n in app.tree() if n["role"] == "AXMenuItem"]


def open_account_menu(t: Row, app: kit.App, shown: matrix.User) -> List[Dict]:
    """Presses the account tile of `shown` and returns the items of the menu it pops up. The pop-up runs a nested event
    loop, so the press itself does not return before Accessibility's timeout; its answer is not the evidence, the
    menu's items are."""
    tile = app.wait_for(f"the rail account tile labelled {shown.user_id}", 20, role="AXButton", exact=shown.user_id)
    app.ax("press", f"path={tile['path']}", check=False)
    return t.wait("the account menu to open", lambda: [n for n in menu_items(app) if n.get("title")], 15)


def choose_in_account_menu(t: Row, app: kit.App, shown: matrix.User, title: str) -> List[str]:
    """Opens the account menu from `shown`'s tile and presses the item titled `title`; returns every item title the
    menu offered."""
    items = open_account_menu(t, app, shown)
    titles = [n["title"] for n in items]
    target = next((n for n in items if n["title"] == title), None)
    if target is None:
        raise Fail(f"the account menu has no item “{title}”; it offered {titles}")
    app.ax("press", f"path={target['path']}", check=False)
    t.wait("the account menu to close", lambda: not menu_items(app), 10)
    return titles


def menu_title(user: matrix.User) -> str:
    """The account menu's title of `user`: its display name on the server, else its Matrix ID."""
    try:
        name = user.call("GET", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname").get("displayname")
    except matrix.MatrixError:
        name = None
    return name or user.user_id


def fabric_devices(user: matrix.User) -> List[str]:
    """The device ids the server lists for `user` other than the runner's own."""
    return sorted(d["device_id"] for d in user.devices() if d["device_id"] != user.device_id)


def shows_account(t: Row, app: kit.App, user: matrix.User, own_room: str, other_room: str, own_text: str,
                  other_text: str) -> None:
    """The window shows `user`: the rail tile names it, the sidebar lists its room and not the other account's, and the
    opened conversation shows the message sent to it and not the one sent to the other account."""
    t.wait(f"the rail account tile to name {user.user_id}", lambda: account_tile(app, user), 20)
    steps.wait_shows(t, app, own_room, timeout=30)
    t.check(not steps.shows(app, other_room),
            f"with {user.user_id} in view the sidebar lists “{own_room}” and not the other account's “{other_room}”")
    app.select(f"role=AXCell;label={own_room}")
    app.wait_for(f"the composer of “{own_room}”", 15, role="AXTextArea", label="Message")
    steps.wait_shows(t, app, own_text, timeout=30)
    t.check(not steps.shows(app, other_text),
            f"the open conversation “{own_room}” shows “{own_text}” sent to {user.user_id} and not “{other_text}” sent "
            f"to the other account")


def send_from(t: Row, app: kit.App, sender: matrix.User, reader: matrix.User, room: str, other_room: str,
              other_reader: matrix.User) -> None:
    """Sends a text from the open conversation and checks on the server that `sender` sent it, once, into `room` only."""
    text = f"from {sender.localpart} {secrets.token_hex(4)}"
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")
    found = t.wait(f"“{text}” on the server", lambda: [m for m in reader.texts(room) if m["body"] == text], 20)
    t.check([m["sender"] for m in found] == [sender.user_id],
            f"the server holds “{text}” once, sent by {sender.user_id} ({[m['sender'] for m in found]})")
    t.check(not [m for m in other_reader.texts(other_room) if m["body"] == text],
            "and not in the other account's room")


@row("A6", "Two accounts side by side and switching between them", unlocked=True)
def a6(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    app = t.launch(agent=False)

    # Two accounts in the one app.
    alice_device = steps.sign_in(t, app, server, alice)
    app.wait_for("alice's main window", 30, role="AXRadioButton", label="Home")
    titles = choose_in_account_menu(t, app, alice, "Add Account…")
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
    titles = choose_in_account_menu(t, app, bob, menu_title(alice))
    t.check(menu_title(alice) in titles and menu_title(bob) in titles,
            f"the account menu lists both accounts: {titles}")
    shows_account(t, app, alice, alice_name, bob_name, to_alice, to_bob)
    send_from(t, app, alice, carol, alice_room, bob_room, carol)

    # Both still there after a relaunch, on the same devices.
    app.quit()
    second = t.launch(agent=False)
    second.wait_for("the main window after the relaunch", 30, role="AXRadioButton", label="Home")
    t.check(not second.find(label="Sign in to Matrix"), "the relaunch shows the main window, not the sign-in")
    later = f"after relaunch {secrets.token_hex(3)}"
    carol.send_text(bob_room, later)
    shown = alice if account_tile(second, alice) else bob
    other = bob if shown is alice else alice
    titles = choose_in_account_menu(t, second, shown, menu_title(other))
    t.check(menu_title(alice) in titles and menu_title(bob) in titles,
            f"after the relaunch (it opened on {shown.user_id}) the account menu still lists both: {titles}")
    if other is bob:
        shows_account(t, second, bob, bob_name, alice_name, later, to_alice)
    else:
        shows_account(t, second, alice, alice_name, bob_name, to_alice, later)
        choose_in_account_menu(t, second, alice, menu_title(bob))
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
    steps.wait_shows(t, second, alice_name, timeout=30)
    second.select(f"role=AXCell;label={alice_name}")
    steps.wait_shows(t, second, last, timeout=30)
    t.note(f"alice's conversation still receives: “{last}” arrived after bob was removed")
    titles = [n["title"] for n in open_account_menu(t, second, alice)]
    second.ax("press", "role=AXMenuItem;exact=" + menu_title(alice), check=False)
    t.check(menu_title(bob) not in titles and menu_title(alice) in titles,
            f"the account menu now lists alice and not bob: {titles}")


def remove_account(t: Row, app: kit.App, user: matrix.User) -> None:
    """Signs `user` out through Settings: its account row, Account Information, Sign Out…, then the question's Sign
    Out."""
    app.menu("Fabric/Settings…")
    names = {user.user_id, menu_title(user)}

    def account_row() -> Optional[Dict]:
        return next((n for n in app.tree() if n["role"] == "AXRow" and any(
            name in (n.get("title", "") + " " + n.get("description", "")) for name in names)), None)

    found = t.wait(f"Settings to list {user.user_id}", account_row, 20)
    app.select(f"path={found['path']}")
    button = app.wait_for("Sign Out… in Settings", 20, role="AXButton", exact="Sign Out…")
    app.press(f"path={button['path']}")
    confirm = app.wait_for("the sign-out question's Sign Out", 20, role="AXButton", exact="Sign Out")
    app.press(f"path={confirm['path']}")
    t.note(f"signed {user.user_id} out from Settings > its account row > Sign Out… > Sign Out")
