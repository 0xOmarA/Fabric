"""A7. A guest account and its upgrade to a full account."""

from __future__ import annotations

import re
import secrets
import time
from typing import List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

# What Account Information must never offer a guest (each needs a full account) and what it must offer instead.
GUEST_ABSENT = ["Change Password…", "Choose Photo…", "Add Email Address…", "Add Phone Number…", "Sign Out of All Devices…",
                "Deactivate Account…", "Sign Out…", "Share my time zone"]
GUEST_PRESENT = ["Create Account…", "Remove Guest Account…"]
CHOSEN_PASSWORD = "Chosen-pw-" + secrets.token_hex(4) + "-1!"


def labelled(app: kit.App, text: str, tree: Optional[List[dict]] = None) -> List[dict]:
    """Elements whose title or description is exactly `text`."""
    return [n for n in (tree if tree is not None else app.tree()) if text in (n.get("title"), n.get("description"))]


def pressable(app: kit.App, text: str) -> Optional[dict]:
    return next((n for n in labelled(app, text) if "AXPress" in n.get("actions", [])), None)


def continue_as_guest(t: Row, app: kit.App, server: kit.Server, name: str) -> None:
    """The sign-in window: the server's address, Continue, then Continue as Guest… (a link of its own, or an item of
    Other Sign-In Options), the guest page's name and its Continue."""
    app.wait_for("the sign-in page", 30, label="Sign in to Matrix")
    app.set("role=AXTextField", server.url)
    app.press("role=AXButton;exact=Continue")

    def guest_link() -> bool:
        if pressable(app, "Continue as Guest…"):
            return True
        if pressable(app, "Other Sign-In Options"):
            app.ax("press", "exact=Other Sign-In Options", check=False)
            return bool(pressable(app, "Continue as Guest…"))
        return False

    t.wait("Continue as Guest… on the server's sign-in methods", guest_link, 30, interval=1.0)
    app.press("exact=Continue as Guest…")
    app.wait_for("the guest page “Join as a guest”", 20, label="Join as a guest")
    app.set("role=AXTextField;label=Name (optional)", name)
    app.press("role=AXButton;exact=Continue")


def shown_matrix_ids(app: kit.App) -> List[str]:
    found = set()
    for text in app.texts():
        found.update(re.findall(r"@[a-z0-9._=/+-]+:localhost", text))
    return sorted(found)


def password_login_refusal(server: kit.Server, localpart: str, password: str) -> str:
    """The server's answer to a password sign-in: "ok", or the error code. tuwunel answers a guest's localpart
    M_USER_DEACTIVATED whatever the password and a full user's wrong password M_FORBIDDEN (EI T5)."""
    try:
        matrix.login(server.url, localpart, password, "A7PROBE" + secrets.token_hex(2).upper())
        return "ok"
    except matrix.MatrixError as error:
        return re.search(r'"errcode"\s*:\s*"([A-Z_]+)"', error.body).group(1) if '"errcode"' in error.body else str(error.status)


def server_log_lines(server: kit.Server, needle: str) -> List[str]:
    """tuwunel's own record of refused requests (it logs every request that does not answer 2xx at ERROR)."""
    log = server.folder / "tuwunel.log"
    return [line for line in log.read_text(errors="replace").splitlines() if needle in line] if log.exists() else []


def open_account_information(t: Row, app: kit.App, user_id: str, anchor: str) -> None:
    """Fabric > Settings…, then the account's Account Information, until the control `anchor` can be pressed."""
    name = kit.plist_value(t.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")

    def ready() -> bool:
        if pressable(app, anchor):
            return True
        tree = app.tree()
        for node in tree:
            words = " ".join(node.get(k) or "" for k in ("title", "description", "value"))
            if user_id in words and node["role"] in ("AXRow", "AXCell", "AXOutlineRow"):
                app.ax("select", f"path={node['path']}", check=False)
        tab = next((n for n in tree if (n.get("title") or n.get("description") or "").lower() == "account information"
                    and "AXPress" in n.get("actions", [])), None)
        if tab:
            app.ax("press", f"path={tab['path']}", check=False)
        return bool(pressable(app, anchor))

    t.wait(f"Settings to show the guest's Account Information with “{anchor}”", ready, 45, interval=1.0)


def sheet_text(app: kit.App, button: str) -> str:
    """The static texts of the sheet holding the control `button`."""
    tree = app.tree()
    node = next(iter(labelled(app, button, tree)), None)
    if not node:
        return ""
    holders = [n["path"] for n in tree if n["role"] == "AXSheet" and node["path"].startswith(n["path"] + "/")]
    prefix = (max(holders, key=len) + "/") if holders else node["path"].rsplit("/", 2)[0] + "/"
    return " ".join(n.get("value") or n.get("title") or "" for n in tree
                    if n["path"].startswith(prefix) and n["role"] == "AXStaticText").strip()


@row("A7", "Guest account and its upgrade", unlocked=True)
def a7(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    tag = secrets.token_hex(2)
    room_name, alias = f"Guests welcome {tag}", f"guests-{tag}"
    room = alice.call("POST", "/_matrix/client/v3/createRoom", {
        "name": room_name, "preset": "public_chat", "room_alias_name": alias,
        "initial_state": [{"type": "m.room.guest_access", "state_key": "", "content": {"guest_access": "can_join"}}]})["room_id"]
    alice.send_text(room, f"hello guests {tag}")
    app = t.launch(agent=False)

    # 1. The guest account.
    name = f"Visitor {tag}"
    continue_as_guest(t, app, server, name)
    app.wait_for("the main window after Continue as Guest", 40, role="AXRadioButton", label="Home")
    ids = t.wait("the guest's Matrix ID in the window", lambda: [i for i in shown_matrix_ids(app) if i != alice.user_id], 20)
    guest = ids[0]
    localpart = guest[1:].split(":")[0]
    t.check(len(ids) == 1, f"the window names one account of its own, {guest}")
    answer = password_login_refusal(server, localpart, "any-password")
    t.check(answer == "M_USER_DEACTIVATED",
            f"tuwunel holds {guest} as a guest: a password sign-in as {localpart} is answered {answer}, its answer for a "
            f"guest; a full account's wrong password is answered {password_login_refusal(server, 'alice', 'wrong')}")
    shown = t.wait("the server to hold the typed guest name",
                   lambda: matrix.request(server.url, "GET", f"/_matrix/client/v3/profile/{matrix.quote(guest)}",
                                          alice.token).get("displayname") == name, 30)
    t.check(bool(shown), f"the name typed on the guest page, “{name}”, is {guest}'s display name on the server")

    # 2. A room that allows guests, joined by its address, and a message both ways.
    app.menu("File/Browse Public Rooms…")
    app.wait_for("Browse Public Rooms' address box", 20, role="AXTextField", label="#room:example.org")
    app.set("role=AXTextField;label=#room:example.org", f"#{alias}:localhost")
    app.press("role=AXButton;exact=Open")
    app.wait_for(f"the preview's Join of “{room_name}”", 30, role="AXButton", exact="Join")
    app.press("role=AXButton;exact=Join")
    t.wait(f"the server to show {guest} joined to “{room_name}”", lambda: alice.membership(room, guest) == "join", 30)
    t.note(f"by its address #{alias}:localhost from Browse Public Rooms, the preview's Join: alice sees {guest} joined "
           f"to “{room_name}”, whose m.room.guest_access is can_join")
    steps.wait_shows(t, app, f"hello guests {tag}", timeout=30)
    app.wait_for(f"the composer of “{room_name}”", 20, role="AXTextArea", label="Message")
    text = f"a guest writes {secrets.token_hex(3)}"
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")
    sent = t.wait("the guest's message on the server", lambda: [m for m in alice.texts(room) if m["body"] == text], 20)
    t.check(sent[0]["sender"] == guest, f"alice reads “{text}” from {guest}; the guest read alice's message in the window")

    # 3. What a guest may not do: New Group or Room explains instead of creating, and Account Information offers
    #    nothing a guest cannot use.
    app.menu("File/New Group or Room…")
    app.wait_for("the window's explanation that a guest can't create rooms", 20, label="Guest accounts can't create rooms.")
    t.check(not app.find(label="New group or room"),
            "New Group or Room… says “Guest accounts can't create rooms.” and opens no creation sheet (seen in the "
            "window only: tuwunel would accept a guest's createRoom, EI T6, and logs no request it answers 200)")
    if app.find(role="AXButton", exact="OK"):
        app.press("role=AXButton;exact=OK")
    open_account_information(t, app, guest, "Create Account…")
    tree = app.tree()
    present = [label for label in GUEST_PRESENT if labelled(app, label, tree)]
    absent = [label for label in GUEST_ABSENT if not labelled(app, label, tree)]
    t.check(present == GUEST_PRESENT and absent == GUEST_ABSENT,
            f"the guest's Account Information offers {', '.join(present)}; it offers none of {', '.join(absent)}"
            + ("" if absent == GUEST_ABSENT else f" (but shows {', '.join(sorted(set(GUEST_ABSENT) - set(absent)))})")
            + ("" if present == GUEST_PRESENT else f" (missing {', '.join(sorted(set(GUEST_PRESENT) - set(present)))})"))

    # 4. The upgrade: Create Account… opens Create an Account; Continue sends the upgrade, which tuwunel refuses
    #    (M_USER_IN_USE at stage 0, EI T7), and the sheet must say so and offer a new account instead.
    app.press("exact=Create Account…")
    app.wait_for("Create an Account", 20, subrole="AXSecureTextField", label="New password")
    words = sheet_text(app, "Continue")
    t.check(guest in words, f"Create an Account opened; it says “{words}”")
    refused_before = server_log_lines(server, "uri=/_matrix/client/v3/register status=400")
    app.set("subrole=AXSecureTextField;label=New password", CHOSEN_PASSWORD)
    app.set("subrole=AXSecureTextField;label=Verify password", CHOSEN_PASSWORD)
    app.press("role=AXButton;exact=Continue")
    outcome = t.wait("Create an Account's outcome",
                     lambda: next((s for s in ("can't turn guest accounts into full accounts", "Your account is ready.",
                                               "Fabric couldn't create your account.", "separate account")
                                   if any(s in x for x in app.texts())), None), 60)
    refused = server_log_lines(server, "uri=/_matrix/client/v3/register status=400")[len(refused_before):]
    t.check(len(refused) >= 1, f"tuwunel's log records the app's upgrade request and its refusal: {refused[-1].split('  ')[-1][-90:] if refused else 'nothing'}")
    t.check(outcome == "can't turn guest accounts into full accounts" and pressable(app, "Create New Account…") is not None,
            f"the sheet ends “{sheet_text(app, 'Create New Account…') or outcome}” and offers Create New Account…")
    still = password_login_refusal(server, localpart, CHOSEN_PASSWORD)
    t.check(still == "M_USER_DEACTIVATED",
            f"{guest} is still a guest on tuwunel: signing in with the password chosen in the sheet is answered {still}")
    t.check(alice.membership(room, guest) == "join", f"{guest} is still joined to “{room_name}” after the refused upgrade")
    entries = t.log(f"processID == {app.pid}")
    leaked = [label for label, secret in (("the chosen password", CHOSEN_PASSWORD), ("the guest's message", text))
              if any(secret in e.get("eventMessage", "") for e in entries)]
    t.check(bool(entries) and not leaked, f"{len(entries)} unified-log entries of the app: none holds the chosen password or the "
                        f"guest's message" if not leaked else f"the unified log of the app holds {', '.join(leaked)}")
    t.note("not covered on tuwunel: an upgrade that succeeds; it needs a server that upgrades guests in place (Synapse)")
