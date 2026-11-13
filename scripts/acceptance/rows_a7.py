"""A7. A guest account and its upgrade to a full account."""

from __future__ import annotations

import json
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
        # The methods page draws again while the server's facts arrive, so the link is pressed as soon as it is found.
        if not pressable(app, "Continue as Guest…") and pressable(app, "Other Sign-In Options"):
            app.ax("press", "exact=Other Sign-In Options", check=False)
        return pressable(app, "Continue as Guest…") is not None and \
            app.ax("press", "exact=Continue as Guest…", check=False).returncode == 0

    t.wait("Continue as Guest… on the server's sign-in methods, pressed", guest_link, 30, interval=1.0)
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


def open_account_information(t: Row, app: kit.App, anchor: str) -> None:
    """Fabric > Settings…, then the account's Account information, until the control `anchor` can be pressed. The
    sidebar's rows carry no name (recorded in accounts-rooms.md), so they are chosen in order until it shows."""
    name = kit.plist_value(t.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    tried: List[str] = []

    def ready() -> bool:
        if pressable(app, anchor):
            return True
        tree = app.tree()
        tab = next((n for n in tree if (n.get("title") or n.get("description") or "").lower() == "account information"
                    and "AXPress" in n.get("actions", [])), None)
        if tab:
            app.ax("press", f"path={tab['path']}", check=False)
            if pressable(app, anchor):
                return True
        sections = next((n for n in tree if n["role"] == "AXList" and n.get("description") == "Settings sections"), None)
        rows = [n for n in tree if sections and n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] == sections["path"]
                and n["path"] not in tried]
        if rows:
            tried.append(rows[0]["path"])
            app.ax("select", f"path={rows[0]['path']}", check=False)
        return bool(pressable(app, anchor))

    t.wait(f"Settings to show the guest's Account information with “{anchor}”", ready, 60, interval=1.5)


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
    try:
        guest_row(t)
    except Fail:
        # The windows' elements as the failing step saw them, for a run kept with --keep.
        for index, app in enumerate(t.apps):
            if app.alive():
                (t.folder / f"tree-{index}.jsonl").write_text("\n".join(json.dumps(n) for n in app.tree()))
        raise


def guest_row(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    tag = secrets.token_hex(2)
    room_name = f"Guests welcome {tag}"
    room = alice.call("POST", "/_matrix/client/v3/createRoom", {
        "name": room_name, "preset": "private_chat",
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

    # 2. A room that allows guests: alice invites the guest, the guest accepts in the window, and a message goes each
    #    way. (Browse Public Rooms… and every File menu command do nothing in an app the runner never activates, so the
    #    join by address is not driven; see the report.)
    alice.invite(room, guest)
    steps.wait_shows(t, app, room_name, timeout=30)
    app.select(f"role=AXCell;label={room_name}")
    app.wait_for(f"the Accept button of “{room_name}”", 20, role="AXButton", exact="Accept")
    app.press("role=AXButton;exact=Accept")
    t.wait(f"the server to show {guest} joined to “{room_name}”", lambda: alice.membership(room, guest) == "join", 30)
    t.note(f"the invitation's Accept: alice sees {guest} joined to “{room_name}”, whose m.room.guest_access is can_join")
    steps.wait_shows(t, app, f"hello guests {tag}", timeout=30)
    app.wait_for(f"the composer of “{room_name}”", 20, role="AXTextArea", label="Message")
    text = f"a guest writes {secrets.token_hex(3)}"
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")
    sent = t.wait("the guest's message on the server", lambda: [m for m in alice.texts(room) if m["body"] == text], 20)
    t.check(sent[0]["sender"] == guest, f"alice reads “{text}” from {guest}; the guest read alice's message in the window")

    # 3. What a guest may not do: Account Information offers nothing a guest cannot use.
    open_account_information(t, app, "Create Account…")
    tree = app.tree()
    present = [label for label in GUEST_PRESENT if labelled(app, label, tree)]
    absent = [label for label in GUEST_ABSENT if not labelled(app, label, tree)]
    t.check(present == GUEST_PRESENT and absent == GUEST_ABSENT,
            f"the guest's Account Information offers {', '.join(present)}; it offers none of {', '.join(absent)}"
            + ("" if absent == GUEST_ABSENT else f" (but shows {', '.join(sorted(set(GUEST_ABSENT) - set(absent)))})")
            + ("" if present == GUEST_PRESENT else f" (missing {', '.join(sorted(set(GUEST_PRESENT) - set(present)))})"))

    # 4. The upgrade: Create Account… opens Create an Account; Continue sends the upgrade. tuwunel answers it with its
    #    registration-token stage, which the app must ask for on its authentication sheet; once answered, tuwunel
    #    refuses the guest's own user ID (M_USER_IN_USE, EI T7), and the sheet must say so and offer a new account.
    app.press("exact=Create Account…")
    app.wait_for("Create an Account", 20, subrole="AXSecureTextField", label="New password")
    words = sheet_text(app, "Continue")
    t.check(guest in words, f"Create an Account opened; it says “{words}”")
    registers_before = len(server_log_lines(server, "uri=/_matrix/client/v3/register "))
    sheet_continue = lambda: next((n for n in app.tree() if n["role"] == "AXButton" and n.get("title") == "Continue"), {})  # noqa: E731
    empty_state = "enabled" if sheet_continue().get("enabled") else "disabled"
    for label in ("New password", "Verify password"):
        app.ax("focus", f"subrole=AXSecureTextField;label={label}", check=False)
        app.set(f"subrole=AXSecureTextField;label={label}", CHOSEN_PASSWORD)
    try:
        t.wait("Create an Account's Continue to be enabled once both fields hold the same password",
               lambda: sheet_continue().get("enabled"), 15)
    except Fail:
        dots = [len(n.get("value") or "") for n in app.tree() if n["subrole"] == "AXSecureTextField"]
        raise Fail(f"Create an Account's Continue stayed disabled after both password fields were set through "
                   f"Accessibility (focused, then AXValue set; the fields show {dots} characters), so the upgrade "
                   f"cannot be sent: the sheet's SwiftUI fields never pass a value set through Accessibility to "
                   f"the sheet (with the fields empty Accessibility reported it {empty_state})") from None
    app.press("role=AXButton;exact=Continue")
    continued = time.monotonic()
    outcomes = ("can't turn guest accounts into full accounts", "Your account is ready.", "Fabric couldn't create your account.",
                "separate account")

    def shown_outcome() -> Optional[str]:
        texts = app.texts()
        return next((o for o in outcomes if any(o in x for x in texts)), None)

    def outcome_or_token() -> Optional[str]:
        return shown_outcome() or ("token" if app.find(role="AXTextField", label="Registration token") else None)

    try:
        first = t.wait("Create an Account's outcome or the registration token stage", outcome_or_token, 60)
    except Fail:
        answers = [line.split("request complete ")[-1] for line in
                   server_log_lines(server, "uri=/_matrix/client/v3/register ")[registers_before:]]
        own = [f"[{e.get('category')}] {e.get('eventMessage', '')[:140]}" for e in t.log(f"processID == {app.pid}")
               if e.get("subsystem", "").startswith("app.fabric") and e.get("category") not in ("crypto", "notifications")]
        raise Fail(f"after Create an Account's Continue the sheet stayed busy (Continue disabled) with no outcome and no "
                   f"authentication sheet in any window for 60 s; tuwunel answered the app's upgrade request: "
                   f"{'; '.join(answers) or 'nothing logged'}; the app's last log lines: {' | '.join(own[-6:])}") from None
    if first == "token":
        t.note(f"tuwunel asked for its registration token {time.monotonic() - continued:.1f} s after Continue; the app "
               f"showed its stage “Enter your registration token”")
        field = app.find(role="AXTextField", label="Registration token")
        app.set(f"path={field['path']}", kit.REGISTRATION_TOKEN)
        holder = field["path"].rsplit("/", 1)[0]
        button = next(n for n in app.tree() if n["role"] == "AXButton" and n.get("title") == "Continue"
                      and n["path"].startswith(holder.split("/")[0]) and n.get("enabled", True))
        app.press(f"path={button['path']}")
        t.wait("Create an Account's outcome after the token", shown_outcome, 60)
    outcome = shown_outcome()
    answers = [line.split("request complete ")[-1] for line in
               server_log_lines(server, "uri=/_matrix/client/v3/register ")[registers_before:]]
    t.check(any("status=400" in a for a in answers),
            f"tuwunel's log records the app's upgrade requests and the refusal: {'; '.join(answers)}")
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
