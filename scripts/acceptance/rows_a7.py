"""A7. A guest account and its upgrade to a full account.

Runs on tuwunel (the default) and on Synapse (`--server synapse`). Both let guests register and join rooms whose
`m.room.guest_access` is `can_join`. Only Synapse upgrades a guest in place; tuwunel refuses the guest's own user ID
(M_USER_IN_USE, EI T7), so there the upgrade must end in the sheet's refusal with Create New Account….
"""

from __future__ import annotations

import json
import re
import secrets
import time
from typing import Callable, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

# What Account information must never offer a guest (each needs a full account) and what it must offer instead.
GUEST_ABSENT = ["Change Password…", "Choose Photo…", "Add Email Address…", "Add Phone Number…", "Sign Out of All Devices…",
                "Deactivate Account…", "Sign Out…", "Share my time zone"]
GUEST_PRESENT = ["Create Account…", "Remove Guest Account…"]
OUTCOMES = ("can't turn guest accounts into full accounts", "Your account is ready.", "Fabric couldn't create your account.",
            "separate account", "couldn't keep its session")


def plain(text: str) -> str:
    """`text` without the direction marks the app wraps names and numbers in."""
    return text.replace("⁨", "").replace("⁩", "")


def labelled(app: kit.App, text: str, tree: Optional[List[dict]] = None) -> List[dict]:
    """Elements whose title or description is exactly `text`."""
    return [n for n in (tree if tree is not None else app.tree()) if text in (n.get("title"), n.get("description"))]


def pressable(app: kit.App, text: str, tree: Optional[List[dict]] = None) -> Optional[dict]:
    return next((n for n in labelled(app, text, tree) if "AXPress" in n.get("actions", [])), None)


def shows(app: kit.App, text: str) -> bool:
    return any(text in plain(found) for found in app.texts())


class Findings:
    """Checks that later steps do not depend on: a failure is kept as evidence and the row goes on, then fails at the
    end, so one run shows every result of the row."""

    def __init__(self, t: Row):
        self.t = t
        self.failed: List[str] = []

    def check(self, condition: bool, evidence: str) -> None:
        if condition:
            self.t.note(evidence)
        else:
            self.failed.append(evidence)
            self.t.note("FAILED (the row goes on): " + evidence)

    def within(self, what: str, predicate: Callable[[], object], timeout: float) -> bool:
        try:
            self.t.wait(what, predicate, timeout)
            return True
        except Fail:
            return False

    def end(self) -> None:
        if self.failed:
            raise Fail(f"{len(self.failed)} check(s) failed: " + " | ".join(self.failed))


# MARK: The server's view


def is_synapse(server: kit.Server) -> bool:
    return isinstance(server, kit.SynapseServer)


def password_login(server: kit.Server, localpart: str, password: str) -> str:
    """The server's answer to a password sign-in: "ok <user id>", or the error code."""
    try:
        user = matrix.login(server.url, localpart, password, "A7PROBE" + secrets.token_hex(2).upper())
        return f"ok {user.user_id}"
    except matrix.MatrixError as error:
        found = re.search(r'"errcode"\s*:\s*"([A-Z_]+)"', error.body)
        return found.group(1) if found else str(error.status)


def guest_on_server(server: kit.Server, admin: Optional[matrix.User], user_id: str) -> str:
    """What the server says about `user_id`: "guest", "full", or what it answered. On Synapse its admin API
    (`is_guest`); on tuwunel the answer to a password sign-in, M_USER_DEACTIVATED for a guest whatever the password
    and M_FORBIDDEN for a full user's wrong password (EI T5)."""
    if admin is not None:
        found = admin.call("GET", f"/_synapse/admin/v2/users/{matrix.quote(user_id)}")
        return "guest" if found.get("is_guest") else "full"
    answer = password_login(server, user_id[1:].split(":")[0], "not-the-password-" + secrets.token_hex(3))
    return {"M_USER_DEACTIVATED": "guest", "M_FORBIDDEN": "full"}.get(answer, answer)


def register_answers(server: kit.Server) -> List[str]:
    """The server's own record of `POST /register`: "<status>" per request. tuwunel logs every request it does not
    answer 2xx (`method=POST uri=/_matrix/client/v3/register status=400`); Synapse logs every request it processed
    (`... 401 ... "POST /_matrix/client/v3/register HTTP/1.1"`)."""
    found = []
    for name in ("tuwunel.log", "synapse.log"):
        log = server.folder / name
        if not log.exists():
            continue
        for line in log.read_text(errors="replace").splitlines():
            if "uri=/_matrix/client/v3/register " in line:
                status = re.search(r"status=(\d{3})", line)
            elif '"POST /_matrix/client/v3/register' in line and "Processed request" in line:
                status = re.search(r"Processed request: \S+ \S+ \S+ (\d{3})", line) or re.search(r" (\d{3}) \d+B ", line)
            else:
                continue
            found.append(status.group(1) if status else "?")
    return found


# MARK: The window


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
    steps.skip_first_run(t, app, required=False)


def shown_matrix_ids(app: kit.App) -> List[str]:
    found = set()
    for text in app.texts():
        found.update(re.findall(r"@[a-z0-9._=/+-]+:localhost", plain(text)))
    return sorted(found)


MENU_UNREACHABLE = ("File menu commands that act on the window do nothing in a test copy, which is never frontmost "
                    "(b10.md)")


def open_by_address(t: Row, app: kit.App, address: str) -> None:
    """Browse Public Rooms…, the address, Open. File › Browse Public Rooms… first; a test copy that is not frontmost
    drops that menu bar command (MENU_UNREACHABLE), so then the rail's Create menu through the in-app step, as B15
    opens the directory. Fails when neither opens it: a guest check that could not be reached is never passed."""
    field = "#room:example.org"
    app.menu("File/Browse Public Rooms…")
    try:
        t.wait("Browse Public Rooms' address box", lambda: app.find(role="AXTextField", label=field), 20)
    except Fail:
        t.note(f"File › Browse Public Rooms… opened nothing ({MENU_UNREACHABLE}); the rail's Create menu instead")
        try:
            app.in_app_menu("role=AXButton;exact=Create", "Browse Public Rooms…", "the rail's Create menu")
        except Fail as failure:
            raise Fail(f"blocked: Browse Public Rooms… could not be opened: the menu bar command is dropped in a test "
                       f"copy, and the rail's Create menu answered: {failure}") from None
        t.wait("Browse Public Rooms' address box", lambda: app.find(role="AXTextField", label=field), 30)
    app.set(f"role=AXTextField;label={field}", address)
    app.press("role=AXButton;exact=Open")


def open_account_information(t: Row, app: kit.App, anchor: str) -> None:
    """Fabric › Settings…, then the account's Account information, until the control `anchor` can be pressed. The
    sidebar's rows carry no name (recorded in accounts-rooms.md), so they are chosen in order until it shows."""
    name = kit.plist_value(t.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    tried: List[str] = []

    def ready() -> bool:
        tree = app.tree()
        if pressable(app, anchor, tree):
            return True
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

    t.wait(f"Settings to show the account's Account information with “{anchor}”", ready, 60, interval=1.5)


def sheet_text(app: kit.App, button: str) -> str:
    """The static texts of the sheet holding the control `button`."""
    tree = app.tree()
    node = next(iter(labelled(app, button, tree)), None)
    if not node:
        return ""
    holders = [n["path"] for n in tree if n["role"] == "AXSheet" and node["path"].startswith(n["path"] + "/")]
    prefix = (max(holders, key=len) + "/") if holders else node["path"].rsplit("/", 2)[0] + "/"
    return plain(" ".join(n.get("value") or n.get("title") or "" for n in tree
                          if n["path"].startswith(prefix) and n["role"] == "AXStaticText").strip())


def names(node: dict, name: str) -> bool:
    """Whether `node` is named `name` by its title or by its description: a SwiftUI button with an accessibility label
    (Create an Account's Continue) has an empty AXTitle and the name as its AXDescription, an AppKit button the name as
    its AXTitle, and VoiceOver reads either."""
    return name in (node.get("title"), node.get("description"))


def sheet_continue(app: kit.App) -> dict:
    """Create an Account's Continue: the Continue next to its password fields."""
    tree = app.tree()
    field = next((n for n in tree if n["subrole"] == "AXSecureTextField" and "New password" in (n.get("description") or "")), None)
    if not field:
        return {}
    window = field["path"].split("/")[0] + "/"
    return next((n for n in tree if n["role"] == "AXButton" and names(n, "Continue") and n["path"].startswith(window)), {})


def answer_token_stage(t: Row, app: kit.App) -> None:
    """The authentication sheet's registration token stage: the runner's token, then that sheet's own Continue."""
    field = app.find(role="AXTextField", label="Registration token")
    app.set(f"path={field['path']}", kit.REGISTRATION_TOKEN)
    window = field["path"].split("/")[0] + "/"
    button = t.wait("the token stage's Continue", lambda: next(
        (n for n in app.tree() if n["role"] == "AXButton" and names(n, "Continue") and n["path"].startswith(window)
         and n.get("enabled", True) and n["path"] != sheet_continue(app).get("path")), None), 15)
    app.press(f"path={button['path']}")


# MARK: The row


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
    findings = Findings(t)
    server = t.server()
    kind = "Synapse" if is_synapse(server) else "tuwunel"
    admin = (matrix.register_shared_secret(server.url, "checker", "pw-" + secrets.token_hex(8), server.secret, admin=True)
             if is_synapse(server) else None)
    alice = server.register("alice")
    tag = secrets.token_hex(2)
    open_name, open_alias = f"Guests welcome {tag}", f"guests-{tag}"
    closed_name, closed_alias = f"Members only {tag}", f"members-{tag}"
    guest_access = [{"type": "m.room.guest_access", "state_key": "", "content": {"guest_access": "can_join"}}]
    room = alice.call("POST", "/_matrix/client/v3/createRoom", {"name": open_name, "preset": "public_chat",
                                                               "room_alias_name": open_alias, "initial_state": guest_access})["room_id"]
    closed = alice.call("POST", "/_matrix/client/v3/createRoom", {"name": closed_name, "preset": "public_chat",
                                                                 "room_alias_name": closed_alias})["room_id"]
    alice.send_text(room, f"hello guests {tag}")
    chosen = "Chosen-pw-" + secrets.token_hex(4) + "-1!"
    app = t.launch(agent=False)

    # 1. The guest account: offered on a server that allows guests, made by Continue as Guest…, held as a guest by the
    #    server, with the typed name.
    name = f"Visitor {tag}"
    continue_as_guest(t, app, server, name)
    t.note(f"{kind}, which allows guests, offers Continue as Guest… on its sign-in methods")
    app.wait_for("the main window after Continue as Guest", 40, role="AXRadioButton", label="Home")
    ids = t.wait("the guest's Matrix ID in the window",
                 lambda: [i for i in shown_matrix_ids(app) if i not in (alice.user_id, admin and admin.user_id)], 20)
    guest = ids[0]
    localpart = guest[1:].split(":")[0]
    t.check(len(ids) == 1, f"the window names one account of its own, {guest}")
    t.check(guest_on_server(server, admin, guest) == "guest",
            f"{kind} holds {guest} as a guest (" + ("its admin API: is_guest" if admin else
                                                    "a password sign-in is answered M_USER_DEACTIVATED, its guest answer") + ")")
    t.wait("the server to hold the typed guest name",
           lambda: matrix.request(server.url, "GET", f"/_matrix/client/v3/profile/{matrix.quote(guest)}",
                                  alice.token).get("displayname") == name, 30)
    t.note(f"the name typed on the guest page, “{name}”, is {guest}'s display name on the server")

    # 2. A room that allows guests, joined by its address, and a message each way.
    open_by_address(t, app, f"#{open_alias}:localhost")
    app.wait_for(f"the preview's Join of “{open_name}”", 30, role="AXButton", exact="Join")
    app.press("role=AXButton;exact=Join")
    how = f"by its address #{open_alias}:localhost from Browse Public Rooms and the preview's Join, with no invitation"
    t.wait(f"the server to show {guest} joined to “{open_name}”", lambda: alice.membership(room, guest) == "join", 30)
    t.note(f"{how}: alice sees {guest} joined to “{open_name}”, whose guest access is can_join")
    steps.wait_transcript_shows(t, app, open_name, f"hello guests {tag}", timeout=30)
    app.wait_for(f"the composer of “{open_name}”", 20, role="AXTextArea", label="Message")
    text = f"a guest writes {secrets.token_hex(3)}"
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")
    sent = t.wait("the guest's message on the server", lambda: [m for m in alice.texts(room) if m["body"] == text], 20)
    t.check(sent[0]["sender"] == guest, f"alice reads “{text}” from {guest}; the guest read alice's message in the window")

    # 3. What a guest may not do. A public room that does not allow guests: the preview says so in place of Join (the
    #    conversation pane's preview), or a Join it offers is refused and said so.
    refusal = "This room doesn't allow guests."
    caption = "This conversation doesn't allow guests"
    open_by_address(t, app, f"#{closed_alias}:localhost")
    seen = findings.within(f"the preview of “{closed_name}”: its Join, “{caption}” or “{refusal}”",
                           lambda: app.find(role="AXButton", exact="Join") or shows(app, caption) or shows(app, refusal), 30)
    offered_join = bool(app.find(role="AXButton", exact="Join"))
    if seen and offered_join:
        app.press("role=AXButton;exact=Join")
    said = findings.within(f"the window to say “{caption}” or “{refusal}”", lambda: shows(app, caption) or shows(app, refusal), 30)
    membership = alice.membership(closed, guest)
    findings.check(said and membership in (None, "leave"),
                   f"a guest's join of “{closed_name}”, a public room without guest access: "
                   f"{'the preview offered Join, and after it ' if offered_join else 'the preview offered no Join; '}"
                   f"the window {'says' if said else 'never says'} it doesn't allow guests; the server shows the guest's membership "
                   f"as {membership or 'none'}")
    #    New Group or Room… explains instead of creating. The refusal above is an alert on the window, which stays
    #    until it is answered; a second explanation would wait behind it, unseen, so it is answered first.
    if said and app.find(role="AXButton", exact="OK"):
        app.press("role=AXButton;exact=OK")
        findings.within(f"the alert saying “{refusal}” to close", lambda: not shows(app, refusal), 10)
    explanation = "Guest accounts can't create rooms."
    app.menu("File/New Group or Room…")
    explained = findings.within("the window's explanation that a guest can't create rooms",
                                lambda: shows(app, explanation), 20)
    if not explained:
        # The menu bar command is dropped in a test copy that is not frontmost (MENU_UNREACHABLE): the rail's Create
        # menu through the in-app step, or a finding that names why the check was not reached.
        try:
            app.in_app_menu("role=AXButton;exact=Create", "New Group or Room…", "the rail's Create menu")
            explained = findings.within("the window's explanation that a guest can't create rooms, from the rail's "
                                        "Create menu", lambda: shows(app, explanation), 20)
        except Fail as failure:
            findings.check(False, f"New Group or Room… could not be reached: the menu bar command is dropped in a "
                                  f"test copy and the rail's Create menu answered: {failure}")
    findings.check(explained and not app.find(label="New Group or Room"),
                   "New Group or Room… says “Guest accounts can't create rooms.” and opens no creation sheet (seen in "
                   "the window only)" if explained else "New Group or Room… did not say “Guest accounts can't create rooms.”")
    for button in ("OK", "Not Now"):
        if app.find(role="AXButton", exact=button):
            app.press(f"role=AXButton;exact={button}")
            break
    #    Account information offers nothing a guest cannot use.
    open_account_information(t, app, "Create Account…")
    tree = app.tree()
    present = [label for label in GUEST_PRESENT if labelled(app, label, tree)]
    absent = [label for label in GUEST_ABSENT if not labelled(app, label, tree)]
    findings.check(present == GUEST_PRESENT and absent == GUEST_ABSENT,
                   f"the guest's Account information offers {', '.join(present)}; it offers none of {', '.join(absent)}"
                   + ("" if absent == GUEST_ABSENT else f" (but shows {', '.join(sorted(set(GUEST_ABSENT) - set(absent)))})")
                   + ("" if present == GUEST_PRESENT else f" (missing {', '.join(sorted(set(GUEST_PRESENT) - set(present)))})"))

    # 4. The upgrade. Create Account… opens Create an Account. Its password fields are typed the way an assistive tool
    #    types: focus, then the text inserted at the field editor's selection (`axdrive insert`). Setting the fields'
    #    AXValue is tried first, for the record (it changes the field's text without the field's editing path).
    app.press("exact=Create Account…")
    app.wait_for("Create an Account", 20, subrole="AXSecureTextField", label="New password")
    words = sheet_text(app, "Continue")
    t.check(guest in words, f"Create an Account opened; it says “{words}”")
    if not sheet_continue(app):
        raise Fail("Create an Account shows no Continue beside its password fields (no AXButton titled or described "
                   "“Continue” in the sheet's window)")
    empty = "enabled" if sheet_continue(app).get("enabled") else "disabled"
    for label in ("New password", "Verify password"):
        app.set(f"subrole=AXSecureTextField;label={label}", chosen)
    by_value = findings.within("Continue to be enabled after AXValue was set", lambda: sheet_continue(app).get("enabled"), 8)
    t.note(f"Continue is {empty} with the fields empty and {'enabled' if by_value else 'still disabled'} after both "
           f"fields' AXValue was set to the same password")
    typed = []
    for label in ("New password", "Verify password"):
        app.set(f"subrole=AXSecureTextField;label={label}", "")
        result = app.ax("insert", f"subrole=AXSecureTextField;label={label}", chosen, check=False)
        typed.append((result.stdout.strip() or result.stderr.strip()).splitlines()[-1:] or ["?"])
    by_insert = findings.within("Continue to be enabled after the password was inserted into both fields",
                                lambda: sheet_continue(app).get("enabled"), 15)
    dots = [len(n.get("value") or "") for n in app.tree() if n["subrole"] == "AXSecureTextField"]
    # How each set reached the fields, as the app logs it (the route only, never the text): which route a SwiftUI-hosted
    # field's element takes is known only in the real app.
    routes = [e.get("eventMessage", "")[:120] for e in t.log(f'processID == {app.pid} AND eventMessage BEGINSWITH "secure field:"')]
    t.note(f"the app's record of the clients' sets on the password fields: {routes or 'none'}")
    if not by_insert:
        raise Fail(f"Create an Account's Continue stayed disabled after the password was typed into both fields as an "
                   f"assistive tool types it (focus, then insertion at the field editor's selection: {typed}; the "
                   f"fields show {dots} characters), and after their AXValue was set; the upgrade cannot be sent; the "
                   f"app's record of the sets: {routes or 'none'}")
    t.note(f"after focus and insertion ({typed[0][0]}), the fields show {dots} characters and Continue is enabled")
    registers_before = len(register_answers(server))
    app.press(f"path={sheet_continue(app)['path']}")
    continued = time.monotonic()

    def shown_outcome() -> Optional[str]:
        texts = [plain(x) for x in app.texts()]
        return next((o for o in OUTCOMES if any(o in x for x in texts)), None)

    def outcome_or_token() -> Optional[str]:
        return shown_outcome() or ("token" if app.find(role="AXTextField", label="Registration token") else None)

    try:
        first = t.wait("Create an Account's outcome or the registration token stage", outcome_or_token, 60)
    except Fail:
        own = [f"[{e.get('category')}] {e.get('eventMessage', '')[:140]}" for e in t.log(f"processID == {app.pid}")
               if e.get("subsystem", "").startswith("app.fabric") and e.get("category") not in ("crypto", "notifications")]
        raise Fail(f"after Create an Account's Continue: no outcome and no authentication sheet in any window for 60 s; "
                   f"{kind} answered the app's /register: {register_answers(server)[registers_before:] or 'nothing logged'}; "
                   f"the app's last log lines: {' | '.join(own[-6:])}") from None
    if first == "token":
        t.note(f"{kind} asked for its registration token {time.monotonic() - continued:.1f} s after Continue; the app "
               f"showed its stage on the authentication sheet; the row entered the token")
        answer_token_stage(t, app)
        t.wait("Create an Account's outcome after the token", shown_outcome, 60)
    outcome = shown_outcome()
    answers = register_answers(server)[registers_before:]
    t.note(f"{kind} answered the app's upgrade requests (POST /register, from its own log): {', '.join(answers) or 'none logged'}")

    if not is_synapse(server):
        # tuwunel refuses the guest's own user ID: the sheet must say so and offer a new account, and nothing changed.
        findings.check(outcome == OUTCOMES[0] and pressable(app, "Create New Account…") is not None and "400" in answers,
                       f"the sheet ends “{sheet_text(app, 'Create New Account…') or outcome}” and offers Create New "
                       f"Account…, after tuwunel's 400")
        findings.check(guest_on_server(server, None, guest) == "guest" and password_login(server, localpart, chosen) == "M_USER_DEACTIVATED",
                       f"{guest} is still a guest on tuwunel; the password chosen in the sheet signs nobody in")
    else:
        # Synapse upgrades in place: same user, now full, signing in with the chosen password; the window follows.
        login = password_login(server, localpart, chosen)
        findings.check(outcome == "Your account is ready.", f"the sheet ends “{outcome}”")
        findings.check(login == f"ok {guest}" and guest_on_server(server, admin, guest) == "full",
                       f"Synapse holds {guest} as a full account now (admin API) and the chosen password signs it in "
                       f"({login})")
        if pressable(app, "Done"):
            app.press("role=AXButton;exact=Done")
        full = findings.within("Account information to offer a full account's Sign Out…",
                               lambda: labelled(app, "Sign Out…") and not labelled(app, "Create Account…"), 30)
        findings.check(full, "after the upgrade Account information offers Sign Out… and no longer Create Account…")
    findings.check(alice.membership(room, guest) == "join", f"{guest} is still joined to “{open_name}” after the upgrade")
    entries = t.log(f"processID == {app.pid}")
    leaked = [label for label, secret in (("the chosen password", chosen), ("the guest's message", text))
              if any(secret in e.get("eventMessage", "") for e in entries)]
    findings.check(bool(entries) and not leaked,
                   f"{len(entries)} unified-log entries of the app: none holds the chosen password or the guest's "
                   f"message" if not leaked else f"the unified log of the app holds {', '.join(leaked)}")
    findings.end()
