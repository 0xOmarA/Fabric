"""A4 Register an account (registration token, staged authentication) and A5 Sign out; a soft logout keeps the data;
sign out of all devices; deactivate.

Both rows drive the window through Accessibility, which macOS withholds while the session's screen is locked: an app's
windows then read back as the application itself (Fabric) or as none (any other app), so these rows need a lit screen.
"""

from __future__ import annotations

import json
import secrets
import re
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: Finding and pressing by the words a control shows


def named(app: kit.App, text: str, tree: Optional[List[Dict[str, Any]]] = None) -> List[Dict[str, Any]]:
    """Elements whose title or description is exactly `text`, in tree order."""
    return [n for n in (tree if tree is not None else app.tree()) if text in (n.get("title"), n.get("description"))]


def pressable(app: kit.App, text: str) -> Optional[Dict[str, Any]]:
    """The first enabled element named exactly `text` that answers AXPress."""
    return next((n for n in named(app, text) if "AXPress" in n.get("actions", []) and n.get("enabled", True)), None)


def press_text(t: Row, app: kit.App, text: str, timeout: float = 30) -> None:
    """Waits for an enabled control named exactly `text` and presses it by the path the tree printed."""
    node = t.wait(f"a control named “{text}”", lambda: pressable(app, text), timeout)
    app.press(f"path={node['path']}")


def press_any(t: Row, app: kit.App, texts: List[str], timeout: float = 30) -> str:
    """Presses the first of `texts` that shows as an enabled control; returns which."""
    def first() -> Optional[tuple]:
        for text in texts:
            node = pressable(app, text)
            if node:
                return text, node
        return None

    text, node = t.wait(f"one of {', '.join('“' + x + '”' for x in texts)}", first, timeout)
    app.press(f"path={node['path']}")
    return text


def text_field(app: kit.App, label: str, secure: bool = False) -> Optional[Dict[str, Any]]:
    """The first text field (secure or not) whose title, description or placeholder holds `label`."""
    for node in app.tree():
        if node["role"] != "AXTextField" or secure != (node["subrole"] == "AXSecureTextField"):
            continue
        if any(label.lower() in (node.get(k) or "").lower() for k in ("title", "description", "placeholder")):
            return node
    return None


def set_text(t: Row, app: kit.App, label: str, value: str, secure: bool = False, timeout: float = 30) -> None:
    node = t.wait(f"the field “{label}”", lambda: text_field(app, label, secure), timeout)
    app.set(f"path={node['path']}", value)


def shows(app: kit.App, text: str) -> bool:
    return steps.shows_anywhere(app, text)


# MARK: Settings > Account information


def open_account_information(t: Row, app: kit.App, user: matrix.User, wait_for: str) -> None:
    """Fabric > Settings…, then `user`'s Account information (its sidebar row and tab when the window opened elsewhere);
    waits until the control `wait_for` can be pressed."""
    name = kit.plist_value(t.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")

    tried: List[str] = []

    def showing() -> bool:
        """Whether Settings shows `user`'s pane (its heading's user ID line) with `wait_for` pressable."""
        return bool(pressable(app, wait_for)) and any(n["role"] == "AXStaticText" and n.get("value") == user.user_id
                                                      for n in app.tree())

    def ready() -> bool:
        if showing():
            return True
        tree = app.tree()
        tab = next((n for n in tree if n.get("description") == "Account information" and "AXPress" in n["actions"]), None)
        if tab and any(n["role"] == "AXStaticText" and n.get("value") == user.user_id for n in tree):
            app.ax("press", f"path={tab['path']}", check=False)
            return False
        # The sidebar's rows carry no accessible name (accounts-rooms.md, defect 1), so they are selected in order (the
        # accounts come first) until one shows the account. Only rows are selected: the main window's account tile also
        # carries the user ID, and pressing it opens a menu that holds the app until it closes.
        rows = [n["path"] for n in tree if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] in
                {m["path"] for m in tree if m.get("description") == "Settings sections"}]
        untried = [p for p in rows if p not in tried]
        if untried:
            tried.append(untried[0])
            app.ax("select", f"path={untried[0]}", check=False)
        return False

    t.wait(f"Settings to show {user.user_id}'s Account information with “{wait_for}”", ready, 60, interval=1.0)
    if tried:
        t.note(f"Settings' sidebar rows have no accessible name; selected row {tried[-1]} by position to reach "
               f"{user.user_id}'s Account information")


def sheet_words(app: kit.App, button: str) -> str:
    """The static texts of the sheet or dialog that holds the control `button`, for the evidence."""
    tree = app.tree()
    node = next(iter(named(app, button, tree)), None)
    if not node:
        return ""
    holders = [n["path"] for n in tree if (n["role"] in ("AXSheet", "AXDialog") or n["subrole"] in ("AXDialog", "AXSystemDialog"))
               and node["path"].startswith(n["path"] + "/")]
    if not holders:
        return ""
    sheet = max(holders, key=len)
    return " ".join(n.get("value") or n.get("title") or "" for n in tree
                    if n["path"].startswith(sheet + "/") and n["role"] == "AXStaticText").strip()


def confirm(t: Row, app: kit.App, button: str, timeout: float = 30) -> None:
    """Presses `button` of the question or sheet that shows it, quoting the sheet's words in the evidence."""
    t.wait(f"the sheet with “{button}”", lambda: pressable(app, button), timeout)
    words = sheet_words(app, button)
    press_text(t, app, button, 5)
    t.note(f"answered “{button}”" + (f" to: “{words[:300]}”" if words else ""))


def answer_password_stage(t: Row, app: kit.App, password: str, timeout: float = 45) -> bool:
    """When a password stage shows (the server's user-interactive authentication), types `password` and continues.
    Returns whether one showed within `timeout`."""
    try:
        t.wait("a password stage", lambda: text_field(app, "Password", secure=True), timeout)
    except Fail:
        return False
    set_text(t, app, "Password", password, secure=True)
    press_any(t, app, ["Continue", "Sign In", "Confirm"])
    return True


# MARK: The account on this Mac, read from its data root


def account_keys(t: Row) -> List[str]:
    """The account folders of the row's data root that hold a store."""
    return [store.parent.name for store in t.stores()]


def keychain_services(t: Row, account: str) -> List[str]:
    path = t.root / "host-keychain.json"
    if not path.exists():
        return []
    items = json.loads(path.read_text()).get("items", [])
    return sorted(item["service"] for item in items if item.get("account") == account)


def gone_from_this_mac(t: Row, account: str) -> bool:
    return not (t.root / "accounts" / account / "store.sqlite").exists() and not keychain_services(t, account)


# MARK: The server


def token_works(base: str, token: str) -> Optional[bool]:
    """True when `token` still answers whoami, False on a 401, None on any other failure."""
    try:
        matrix.request(base, "GET", "/_matrix/client/v3/account/whoami", token)
        return True
    except matrix.MatrixError as error:
        return False if error.status == 401 else None


def login_refusal(base: str, user: str, password: str) -> Optional[str]:
    """None when `user` can sign in with `password` (the probe device is signed out again), else the server's errcode."""
    try:
        probe = matrix.login(base, user, password, f"PROBE{secrets.token_hex(3).upper()}")
    except matrix.MatrixError as error:
        try:
            return json.loads(error.body).get("errcode") or str(error.status)
        except json.JSONDecodeError:
            return str(error.status)
    matrix.request(base, "POST", "/_matrix/client/v3/logout", probe.token, {})
    return None


def last_seen(user: matrix.User, device: str) -> int:
    return next((d.get("last_seen_ts") or 0 for d in user.devices() if d["device_id"] == device), 0)


# The window's status card after the server refused this Mac's refresh token (BannerCopy, `bannerSessionRenewalStopped`).
SESSION_RENEWAL_STOPPED = "The server stopped renewing this session."


def token_lifetimes(server: kit.Server, access: str, refresh: str) -> None:
    """Restarts the row's server on its own state with access tokens living `access` and refresh tokens `refresh`
    (`"40s"`, `"1d"`), each backend in its own words; tuwunel is told an expired refresh token is a soft logout, which
    Synapse never says (below). The app keeps running and reconnects."""
    seconds = {"s": 1, "m": 60, "h": 3600, "d": 86400}
    if isinstance(server, kit.SynapseServer):
        server.restart([f"refreshable_access_token_lifetime: {access}", f"refresh_token_lifetime: {refresh}"])
    else:
        ttl = {name: int(value[:-1]) * seconds[value[-1]] for name, value in (("access", access), ("refresh", refresh))}
        server.restart([f"access_token_ttl = {ttl['access']}", f"refresh_token_ttl = {ttl['refresh']}",
                        "refresh_token_hard_logout = false"])


# The server's log line of a refused refresh: tuwunel answers an expired refresh token 401 M_UNKNOWN_TOKEN with
# soft_logout true; Synapse 1.165 answers 403 M_FORBIDDEN ("The supplied refresh token has expired") without it.
REFRESH_REFUSED = {
    "tuwunel": re.compile(r"uri=/_matrix/client/v3/refresh status=401"),
    "synapse": re.compile(r'Processed request: .* (401|403) "POST /_matrix/client/[^ "]*/refresh HTTP'),
}


def refusals(server: kit.Server) -> List[str]:
    """The server's log lines refusing the app's refresh token, oldest first."""
    pattern = REFRESH_REFUSED["synapse" if isinstance(server, kit.SynapseServer) else "tuwunel"]
    return [line for line in server.log_text().splitlines() if pattern.search(line)]


def refresh_refused(server: kit.Server) -> Optional[str]:
    """The server's first log line refusing the app's refresh token, once there is one."""
    return next(iter(refusals(server)), None)


# MARK: A4


STRONG = "Fabric-acc3pt!"


@row("A4", "Register an account (registration token, staged authentication)", unlocked=True)
def a4(t: Row) -> None:
    server = t.server()
    app = t.launch(agent=False)
    app.wait_for("the sign-in page", 30, label="Sign in to Matrix")
    app.set("role=AXTextField", server.url)
    app.press("role=AXButton;exact=Continue")
    press_text(t, app, "Create Account…", 45)
    t.note("the server's sign-in page offered “Create Account…” (tuwunel offers registration behind a token)")
    localpart = f"newcomer{secrets.token_hex(3)}"
    password = STRONG + secrets.token_hex(3)
    user_id = f"@{localpart}:localhost"
    set_text(t, app, "User Name", localpart)
    t.wait("the Create account page's password fields", lambda: text_field(app, "Verify", secure=True), 15)
    set_text(t, app, "Password", password, secure=True)
    set_text(t, app, "Verify Password", password, secure=True)
    press_text(t, app, "Continue")
    app.wait_for("the registration token stage", 45, label="Enter your registration token")
    t.note("Continue on Create account brought the server's registration-token stage (“Enter your registration token”)")

    set_text(t, app, "Registration token", "not-the-token")
    press_text(t, app, "Continue")
    t.wait("the stage to refuse the wrong token", lambda: shows(app, "This token is incorrect or has expired."), 45)
    refusal = login_refusal(server.url, user_id, password)
    t.check(refusal is not None,
            f"a wrong token: the stage said “This token is incorrect or has expired.” and the server holds no "
            f"{user_id} (a password login answers {refusal})")

    set_text(t, app, "Registration token", kit.REGISTRATION_TOKEN)
    press_text(t, app, "Continue")
    t.wait(f"the server to let {user_id} sign in with the password typed in the window",
           lambda: login_refusal(server.url, user_id, password) is None, 60)
    probe = matrix.login(server.url, user_id, password, "RUNNER")
    devices = t.wait("the app's device of the new account on the server",
                     lambda: [d for d in probe.devices() if d["device_id"] != "RUNNER"], 60)
    t.note(f"the server signs {user_id} in with the typed password; it lists the app's device "
           f"{devices[0]['device_id']} ({devices[0].get('display_name')})")
    steps.skip_first_run(t, app)
    app.wait_for("the main window of the new account", 60, role="AXRadioButton", label="Home")
    keys = t.wait("the new account's store in the data root", lambda: account_keys(t), 30)
    t.check(any(s.endswith(".account") for s in keychain_services(t, keys[0])),
            f"the window left the sign-in pages for the main window; the new account's store and its sealing key in "
            f"the run's keychain file exist ({keys[0]})")


# MARK: A5


def signed_in_account(t: Row, app: kit.App, server: kit.Server, user: matrix.User) -> tuple:
    """Signs `user` in through the window; returns (the app's device on the server, the account's folder)."""
    device = steps.sign_in(t, app, server, user)
    app.wait_for("the main window", 60, role="AXRadioButton", label="Home")
    account = t.wait("the account's store", lambda: [k for k in account_keys(t)], 30)[0]
    return device, account


@row("A5", "Sign out; a soft logout keeps the data; sign out of all devices; deactivate", unlocked=True)
def a5(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)

    # Sign Out… ends this Mac's session only and removes its copy.
    device, account = signed_in_account(t, app, server, alice)
    open_account_information(t, app, alice, "Sign Out…")
    press_text(t, app, "Sign Out…")
    confirm(t, app, "Sign Out")
    t.wait(f"the server to drop the app's device {device}",
           lambda: device not in [d["device_id"] for d in alice.devices()], 60)
    t.wait("the account's store and keychain items to leave this Mac", lambda: gone_from_this_mac(t, account), 60)
    t.check(token_works(server.url, alice.token) is True,
            f"Sign Out: the server no longer lists device {device}, the runner's own device of {alice.user_id} still "
            f"works, and the account's store and sealing key are gone from the data root")

    # Sign Out of All Devices… ends every session of the account, the runner's own included.
    app.wait_for("the sign-in page after signing out", 60, label="Sign in to Matrix")
    device, account = signed_in_account(t, app, server, alice)
    others = [d["device_id"] for d in alice.devices()]
    open_account_information(t, app, alice, "Sign Out of All Devices…")
    press_text(t, app, "Sign Out of All Devices…")
    confirm(t, app, "Sign Out of All Devices")
    asked = answer_password_stage(t, app, alice.password, timeout=15)
    t.wait(f"the runner's own token of {alice.user_id} to stop working",
           lambda: token_works(server.url, alice.token) is False, 60)
    t.wait("the account's store and keychain items to leave this Mac", lambda: gone_from_this_mac(t, account), 60)
    alice_again = matrix.login(server.url, alice.user_id, alice.password, "RUNNER2")
    left = [d["device_id"] for d in alice_again.devices() if d["device_id"] != "RUNNER2"]
    t.check(not left, f"Sign Out of All Devices{' (after a password stage)' if asked else ''}: every earlier device "
                      f"({', '.join(others)}) is gone from the server, the runner's own token answers 401, and this "
                      f"Mac's copy of the account is gone")

    # A soft logout keeps the data: refresh tokens that outlive nothing make the server answer soft_logout.
    app.wait_for("the sign-in page after signing out of all devices", 60, label="Sign in to Matrix")
    token_lifetimes(server, "40s", "2s")
    device, account = signed_in_account(t, app, server, bob)
    store = t.root / "accounts" / account / "store.sqlite"
    inode = store.stat().st_ino
    refused = t.wait("the server to refuse the app's expired refresh token", lambda: refresh_refused(server), 120)
    t.note(f"the server refused the app's refresh token: {refused.strip()[:23]} … {refused.strip()[-100:]}")
    # The refused token is the one the app sent at half the access token's 40 s life: the app forgets it and keeps the
    # access token, which works until it expires 20 s later; the session ends at the access token's first rejection
    # (EI 1.10), the next request after the expiry, at the latest when the long poll that started before it (30 s)
    # comes back. The window then says why, in the sentence of a refused renewal (since token-refresh-3; before it
    # every soft logout said "Your session ended"), with Sign In Again: 20 + 30 s, and 40 s for a loaded Mac.
    app.wait_for("the window's “stopped renewing” card", 90, label=SESSION_RENEWAL_STOPPED)
    app.wait_for("its Sign In Again", 10, role="AXButton", label="Sign In Again")
    # Nothing loops: once the session ended, the app stops offering the refused refresh token.
    shown, settled = len(refusals(server)), time.monotonic()
    t.wait("30 s after the banner", lambda: time.monotonic() - settled > 30, 40, interval=5)
    again = len(refusals(server)) - shown
    t.check(again == 0, f"no loop: in the 30 s after the card the server refused a refresh {again} more "
                        f"time(s) ({shown} before the banner)")
    t.check(store.exists() and store.stat().st_ino == inode and keychain_services(t, account)
            and device in [d["device_id"] for d in bob.devices()],
            f"soft logout: the window shows “{SESSION_RENEWAL_STOPPED}” with Sign In Again; the account's store (same file) and its keychain "
            f"items stay, and the server still lists device {device}")
    token_lifetimes(server, "1d", "1d")
    press_text(t, app, "Sign In Again")
    app.wait_for("the Sign in again sheet", 60, label="Sign in again")
    asked_at = int(time.time() * 1000)
    set_text(t, app, "Password", bob.password, secure=True)
    press_any(t, app, ["Sign In", "Continue"])
    t.wait(f"device {device} to sync again after signing in again", lambda: last_seen(bob, device) > asked_at, 90)
    devices = [d["device_id"] for d in bob.devices()]
    t.check(devices.count(device) == 1 and len(devices) == 2 and store.exists() and store.stat().st_ino == inode,
            f"Sign In Again: the same device {device} syncs again (last seen after the password was given), no new "
            f"device was made ({', '.join(devices)}), and the store is the same file")

    # Deactivate Account… ends the account on the server.
    open_account_information(t, app, bob, "Deactivate Account…")
    press_text(t, app, "Deactivate Account…")
    confirm(t, app, "Deactivate")
    asked = answer_password_stage(t, app, bob.password)
    refusal = t.wait(f"the server to refuse {bob.user_id}'s password", lambda: login_refusal(server.url, bob.user_id,
                                                                                               bob.password), 90)
    t.wait("the account's store and keychain items to leave this Mac", lambda: gone_from_this_mac(t, account), 60)
    t.check(refusal == "M_USER_DEACTIVATED" or (refusal == "M_FORBIDDEN" and token_works(server.url, bob.token) is False),
            f"Deactivate{' (after a password stage)' if asked else ''}: the server refuses {bob.user_id}'s password "
            f"({refusal}) and the runner's token, and this Mac's copy of the account is gone")
