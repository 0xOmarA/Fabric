"""Steps several rows share: signing in through the window, and waiting for what the window shows."""

from __future__ import annotations

import time
from datetime import date
from typing import Any, Dict, List, Optional, Tuple, Union

import kit
import matrix


ATTACH = "role=AXButton;exact=Attach"
ADD_PHOTOS = "More/Photos…"
ADD_FILE = "Upload"


def choose_attachment(app: kit.App, item: str) -> None:
    """Use the menu the + button builds on press, including its More submenu."""
    app.in_app_built_menu(ATTACH, item, "the composer Add menu")


def choose_calendar_day(t: kit.Row, app: kit.App, calendar: str, day: date) -> None:
    """Press a named day through Accessibility, moving to the previous month if needed."""
    label = day.strftime("%A, %B %-d, %Y")

    def controls():
        tree = app.tree(28)
        group = next((node for node in tree if node["role"] == "AXGroup" and kit.named(node, calendar)), None)
        if not group:
            return []
        return [node for node in tree if node["role"] == "AXButton" and node["path"].startswith(group["path"] + "/")]

    buttons = t.wait(f"the day buttons in {calendar}", controls, 15)
    button = next((node for node in buttons if kit.named(node, label)), None)
    if not button:
        previous = next((node for node in buttons if kit.named(node, "Previous Month")), None)
        t.check(previous and previous.get("enabled"), f"{calendar} offers a previous month")
        app.press(f"path={previous['path']}")
        button = t.wait(f"{label} in {calendar}", lambda: next((n for n in controls() if kit.named(n, label)), None), 10)
    t.check(button.get("enabled"), f"the calendar offers {label}")
    app.press(f"path={button['path']}")


# What a message the Mac cannot read says (Localization/en.strings, timelineAwaitingDecryption and timelineUnableToDecrypt*):
# since the owner's report of 2026-11-17, the waiting row's words while a key may still come, else "Unable to decrypt"
# and a short reason; the full sentences are only in Why?'s popover.
UNREADABLE_WORDS = (
    'Waiting for this message',
    'Unable to decrypt',
)


# The verification surface is an AXSheet inside the main window. The current named sheet uses "Verify <subject>"
# (VerificationSubject.title); older copies use "Verify" for an attached sheet or a separate window.
VERIFICATION_TITLE = "Verify"


def verification_surface(tree):
    """The named verification surface in one tree read, preferring the innermost sheet."""
    for node in reversed(tree):
        name = kit.name_of(node)
        if node.get("role") == "AXSheet" and (name == VERIFICATION_TITLE or name.startswith(VERIFICATION_TITLE + " ")):
            return node
        if node.get("role") == "AXWindow" and name == VERIFICATION_TITLE:
            return node
    return None


# The titles of the first-run pages the window shows after every sign-in (Sources/FabricUI/Onboarding/SetupCopy.swift),
# and the one control on each that a person who skips it presses (Back first on the recovery key page, to Verify this
# Mac's Skip for Now; Done on the last page). Each page has its own: every page also carries a Back that is disabled,
# so a skip looked up from a shared list could find that one when the page's own was not drawn yet, and a press on a
# disabled button changes nothing.
FIRST_RUN_SKIP = {
    "Verify this Mac": "Skip for Now",
    "Enter your recovery key": "Back",
    "Keep your messages safe": "Later",
    "Get notified": "Not Now",
    "Run in the background": "Not Now",
    "You're signed in": "Done",
}
# How long a first-run page may take, from the moment its title can be read, to offer its skip enabled.
FIRST_RUN_PAGE_BOUND = 20
# How many reads in a row, a quarter of a second apart, must find the window with no sheet before the first-run pages
# count as closed. The pages are one sheet whose page changes in place (`FirstRunCoordinator`), and between two pages it
# shows no title for a moment, or the app lists no window at all; one read without a title is not the end (row L3's
# runs of 2026-11-13: first run counted as skipped after one page, and the Quit that followed met the sheet).
FIRST_RUN_CLOSED_READS = 4


def first_run_page(app: kit.App) -> Optional[str]:
    """The title of the first-run page the window shows, or None while it shows none."""
    shown = set(app.texts())
    return next((title for title in FIRST_RUN_SKIP if title in shown), None)


def window_shows_a_sheet(app: kit.App) -> Optional[bool]:
    """Whether a window of the app shows a sheet, as the first-run pages are one; None while the app lists no window,
    as it does for a moment while its window changes what it hosts."""
    try:
        nodes = app.tree(depth=2)
    except kit.ReadFailed as failed:
        if failed.no_windows:
            return None
        raise
    return any(node["role"] == "AXSheet" for node in nodes)


def next_first_run_page(t: kit.Row, app: kit.App, timeout: float = 20) -> Optional[str]:
    """The title of the first-run page the window shows next, or None once the pages are closed: no page title and no
    sheet on `FIRST_RUN_CLOSED_READS` reads in a row."""
    closed_reads = [0]

    def settled() -> Optional[Tuple[Optional[str]]]:
        page = first_run_page(app)
        if page is not None:
            return (page,)
        closed_reads[0] = closed_reads[0] + 1 if window_shows_a_sheet(app) is False else 0
        return (None,) if closed_reads[0] >= FIRST_RUN_CLOSED_READS else None

    return t.wait("the next first-run page, or the first-run sheet closed", settled, timeout)[0]


def skip_first_run(t: kit.Row, app: kit.App, timeout: float = 60, required: bool = True) -> List[str]:
    """Waits for the first-run pages that follow a sign-in and goes through them as a person who skips them: Skip for
    Now, Later or Not Now on each page (Back first on the recovery key page), then Done; returns the titles it passed.
    The window is usable once the sheet is gone. Skipping leaves a reminder along the window's foot while the Mac is
    unverified or the account has no recovery ("This Mac isn't verified, …" / "Recovery isn't set up, …", with Verify… or
    Set Up Recovery… and Close); it sits in its own band under the list pane, covers no control, and rows reach controls
    through Accessibility, so it is left alone. `required=False` for a sign-in that may show no pages (a guest's): it
    waits at most 20 s for them."""
    try:
        page: Optional[str] = t.wait("the first-run pages after signing in", lambda: first_run_page(app),
                                     timeout if required else min(timeout, 20))
    except kit.Fail as missing:
        if required:
            # What the window showed instead, so a failure says whether the app sat on another screen or showed nothing.
            try:
                shown = [text for text in app.texts() if text.strip()][:25]
            except Exception as error:  # noqa: BLE001 - the evidence must not hide the failure
                shown = [f"(the window could not be read: {error})"]
            raise kit.Fail(f"{missing}; the window showed: {shown}") from None
        t.note("no first-run pages after this sign-in")
        return []
    passed: List[str] = []
    while page is not None:
        if len(passed) == 12:
            raise kit.Fail(f"first run did not end after 12 pages: {' → '.join(passed)}")
        passed.append(page)
        skip = FIRST_RUN_SKIP[page]
        # The title can be read before the page's buttons are drawn, and a button can be drawn before it is enabled:
        # the page's own skip is waited for, present and enabled, within one bound from the title.
        def offered() -> bool:
            node = app.find(role="AXButton", exact=skip, quick=True)
            return node is not None and node.get("enabled") is True
        try:
            t.wait(f"the first-run page “{page}” to offer {skip}, enabled", offered, FIRST_RUN_PAGE_BOUND)
        except kit.Fail:
            raise kit.Fail(f"the first-run page “{page}” did not offer {skip}, enabled, within {FIRST_RUN_PAGE_BOUND} s "
                           f"of its title; its buttons: {buttons(app)}") from None
        # Two pages can have the same skip button. Read the words after it becomes available so the page's
        # own drawing does not count as leaving it.
        before = app.texts()
        t.note(f"the first-run page “{page}” offers {skip}; pressed")
        app.press(f"role=AXButton;exact={skip}")
        t.wait(f"first run past “{page}”", lambda: app.texts() != before, 20)
        page = next_first_run_page(t, app)
    t.note(f"first run after signing in: {' → '.join(passed) or 'no pages'}, skipped")
    return passed


def buttons(app: kit.App) -> List[Any]:
    """The window's buttons as (title or description, enabled), for a failure's evidence."""
    return [(n.get("title") or n.get("description"), n.get("enabled")) for n in app.tree() if n["role"] == "AXButton"]


def sign_in(t: kit.Row, app: kit.App, server: Union[kit.Server, str], user: matrix.User, identifier: str = "",
            keep_first_run: bool = False, *, discover_by_id: bool = False) -> str:
    """Sign in using a test server or its local proxy address. Enter the identifier (the localpart by default) and the
    password, each set through Accessibility. With `discover_by_id`, enter the full ID on the first page and
    continue with only a password. Returns the device the server issued, checked on the server. Every
    sign-in is followed by the first-run pages; they are skipped as a person would (`skip_first_run`) unless
    `keep_first_run`, for a row about them, which then skips them itself when it is done with them."""
    before = {d["device_id"] for d in user.devices()}
    app.wait_for("the sign-in page", label="Sign in to Matrix")
    # The page's field, never the toolbar's Search: a page over an account's window (Add Account…) is listed after the
    # window's toolbar unless the app is active, which a pick in the account menu's card does not make it (A67).
    field = t.wait("the sign-in page's address field",
                   lambda: next((n for n in app.tree() if n["role"] == "AXTextField" and n.get("subrole") != "AXSearchField"), None), 20)
    if discover_by_id:
        address = user.user_id
    else:
        address = server if isinstance(server, str) else server.url
    app.set(f"path={field['path']}", address)
    app.press("role=AXButton;exact=Continue")
    password_page = "the password page after entering a Matrix ID for discovery" if discover_by_id else "the password page"
    app.wait_for(password_page, subrole="AXSecureTextField")
    if not discover_by_id:
        app.set("role=AXTextField;label=Matrix ID", identifier or user.localpart)
    app.set("subrole=AXSecureTextField", user.password)
    app.press("role=AXButton;exact=Continue")
    started = time.monotonic()
    new = t.wait(f"a new device of {user.user_id} on the server",
                 lambda: [d["device_id"] for d in user.devices() if d["device_id"] not in before], 30)
    t.note(f"server lists a new device {new[0]} for {user.user_id} {time.monotonic() - started:.1f} s after Continue")
    if not keep_first_run:
        skip_first_run(t, app)
    return new[0]


def shows_anywhere(app: kit.App, text: str) -> bool:
    """Whether any window shows `text` anywhere: a sidebar row's name or last-message preview, a sheet, Settings. Never
    the proof that a message shows in the conversation (`transcript_shows`): the room list previews the last message."""
    return any(text in found for found in app.texts())


def wait_shows_anywhere(t: kit.Row, app: kit.App, text: str, timeout: float = 20) -> float:
    """Waits until some window shows `text` anywhere (`shows_anywhere`); returns the seconds it took."""
    started = time.monotonic()
    t.wait(f"the window to show “{text}” anywhere", lambda: shows_anywhere(app, text), timeout)
    return time.monotonic() - started


# MARK: The open conversation


# The transcript's table (TimelineViewController, L10n timelineLabel) and the conversation header (ConversationHeaderView,
# L10n headerLabel, whose value is the open conversation's name).
TRANSCRIPT = "Messages"
HEADER = "Conversation header"


# The direction marks and isolates the app wraps a person's or room's name in (FabricStrings' BidiIsolation).
BIDI_MARKS = dict.fromkeys(map(ord, "\u200e\u200f\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069"))


def plain_name(text: str) -> str:
    """`text` without direction marks or isolates, for comparing names."""
    return text.translate(BIDI_MARKS).strip()


def is_title_of(node: Dict[str, Any], name: str) -> bool:
    """Whether `node` is the conversation header's title button of `name`. It reads the name first, then the kind and
    whether the conversation is encrypted ("Plans, Private channel, Encrypted", ConversationHeaderView since C-383,
    2026-11-21); before that it read the name alone. Direction marks around the name are ignored."""
    if node.get("role") != "AXButton":
        return False
    for text in (node.get("title"), node.get("description")):
        spoken = plain_name(text or "")
        if spoken == plain_name(name) or spoken.startswith(plain_name(name) + ", "):
            return True
    return False


def header_title(nodes: List[Dict[str, Any]], name: str) -> Optional[Dict[str, Any]]:
    """The title button of `name` inside the conversation header among `nodes`, or None."""
    header = next((n for n in nodes if n["role"] == "AXGroup" and HEADER in (n.get("title"), n.get("description"))), None)
    if header is None:
        return None
    return next((n for n in nodes if n["path"].startswith(header["path"] + "/") and is_title_of(n, name)), None)


class Conversation:
    """One read of the open conversation: the name its header gives, the path of its transcript (the table "Messages"
    outside a thread card), and every text inside that table."""

    def __init__(self, name: Optional[str], table: Optional[str], texts: List[str], heading: Tuple[str, ...] = ()):
        self.name = name
        self.table = table
        self.texts = texts
        # The titles and descriptions inside the header (its name heading carries the name as its label).
        self.heading = heading

    def is_of(self, room: str) -> bool:
        """Whether the header names `room`: its value, or the label of its name heading, compared without the
        direction marks the app puts around a name it isolates."""
        wanted = plain_name(room)
        return self.name is not None and (plain_name(self.name) == wanted
                                          or any(plain_name(label) == wanted for label in self.heading))

    def describe(self) -> str:
        if self.name is None:
            return "no conversation header"
        if self.table is None:
            return f"the header names “{self.name}”, and no transcript is drawn"
        return f"the header names “{self.name}”; its transcript's last texts are {[x[:60] for x in self.texts[-6:]]}"


def conversation(app: kit.App, tree: Optional[List[Dict[str, Any]]] = None) -> Conversation:
    """The open conversation in one read of the window's tree (`tree` when given)."""
    return conversation_in(app.tree() if tree is None else tree)


def conversation_in(nodes: List[Dict[str, Any]]) -> Conversation:
    """The open conversation in a supplied Accessibility tree."""
    label = lambda n: (n.get("title"), n.get("description"))  # noqa: E731
    header = next((n for n in nodes if n["role"] == "AXGroup" and HEADER in label(n)), None)
    cards = [n["path"] for n in nodes if n["role"] == "AXGroup"
             and ((n.get("description") or "") == "Thread" or (n.get("description") or "").startswith("Thread, "))]
    table = next((n["path"] for n in nodes if n["role"] == "AXTable" and TRANSCRIPT in label(n)
                  and not any(n["path"].startswith(card + "/") for card in cards)), None)
    inside = [n for n in nodes if table is not None and n["path"].startswith(table + "/")]
    heading = tuple(x for n in nodes if header is not None and n["path"].startswith(header["path"] + "/")
                    for x in (n.get("title"), n.get("description")) if x)
    return Conversation(header.get("value", "") if header else None, table, kit.tree_texts(inside), heading)


def transcript_shows(app: kit.App, room: str, text: str) -> bool:
    """Whether the open conversation is `room` (its header names it) and its transcript shows `text`; never the room
    list's preview of the last message, which the window also shows."""
    seen = conversation(app)
    return seen.is_of(room) and any(text in found for found in seen.texts)


def wait_transcript_shows(t: kit.Row, app: kit.App, room: str, text: str, timeout: float = 20) -> float:
    """Waits until the transcript of the open conversation `room` shows `text` (`transcript_shows`); returns the
    seconds it took. A failure says what the header and the transcript showed."""
    started = time.monotonic()
    try:
        t.wait(f"the transcript of “{room}” to show “{text}”", lambda: transcript_shows(app, room, text), timeout)
    except kit.Fail as failure:
        try:
            seen = conversation(app).describe()
        except kit.Fail as unread:
            seen = str(unread)
        raise kit.Fail(f"{failure}; {seen}") from None
    return time.monotonic() - started


def transcript_shown_of(app: kit.App, room: str, texts: List[str], anchor: str) -> List[str]:
    """Which of `texts` the transcript of the open conversation `room` shows, in one read that proves the header names
    `room` and the transcript shows `anchor`, a message known to be there. Raises Fail otherwise: a transcript not
    drawn, still loading or of another conversation proves nothing absent."""
    seen = conversation(app)
    if not seen.is_of(room) or not any(anchor in found for found in seen.texts):
        raise kit.Fail(f"a read of the open conversation did not show “{anchor}” in the transcript of “{room}”, so it "
                       f"proves nothing absent: {seen.describe()}")
    return [x for x in texts if any(x in found for found in seen.texts)]


def transcript_lacks_for(t: kit.Row, app: kit.App, room: str, texts: List[str], anchor: str, what: str,
                         seconds: float = 10) -> None:
    """Checks the transcript of `room` shows none of `texts` on every read for `seconds`, each read also showing
    `anchor` (`transcript_shown_of`)."""
    deadline = time.monotonic() + seconds
    reads = 0
    while True:
        shown = transcript_shown_of(app, room, texts, anchor)
        reads += 1
        if shown:
            raise kit.Fail(f"{what}: the transcript of “{room}” shows {shown}")
        if time.monotonic() >= deadline:
            break
        time.sleep(0.5)
    t.note(f"{what}: none of {len(texts)} text(s) in the transcript of “{room}” over {seconds:g} s ({reads} reads, each "
           f"showing “{anchor}”)")


def wait_transcript_lacks(t: kit.Row, app: kit.App, room: str, texts: List[str], anchor: str, what: str,
                          timeout: float = 30) -> None:
    """Waits until a read of the transcript of `room` that shows `anchor` shows none of `texts`."""
    t.wait(what, lambda: not transcript_shown_of_or_none(app, room, texts, anchor), timeout)


def transcript_shown_of_or_none(app: kit.App, room: str, texts: List[str], anchor: str) -> List[str]:
    """`transcript_shown_of` inside a wait: a read that does not show the anchor yet counts as showing `texts`, so the
    wait reads again."""
    try:
        return transcript_shown_of(app, room, texts, anchor)
    except kit.ReadFailed:
        raise
    except kit.Fail:
        return list(texts)


# MARK: Settings


def settings_row(app: kit.App, name: str) -> Optional[str]:
    """The path, in one fresh read, of the Settings sections' row whose element reads `name` at its start (an account
    row reads its user ID, a pane row its pane's name); None while the list or the row is not drawn. Rows are found by
    what they read, never by their place, which changes whenever the list or the window gains a view."""
    tree = app.tree()
    listing = next((n for n in tree if n["role"] == "AXList" and n.get("description") == "Settings sections"), None)
    if listing is None:
        return None
    for row in (n for n in tree if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] == listing["path"]):
        inside = [n for n in tree if n["path"].startswith(row["path"] + "/")]
        if any(any((n.get(k) or "").startswith(name) or (name.startswith("@") and name in (n.get(k) or ""))
                   for k in ("title", "description", "value")) for n in [row] + inside):
            return row["path"]
    return None


def select_settings_row(t: kit.Row, app: kit.App, name: str, timeout: float = 20) -> None:
    """Selects the Settings sections' row that reads `name` (`settings_row`)."""
    path = t.wait(f"the Settings row that reads “{name}”", lambda: settings_row(app, name), timeout)
    app.select(f"path={path}")


def open_account_information(t: kit.Row, app: kit.App, user_id: str, control: str, *, guest: bool = False) -> None:
    """Select the account by name. Check its Matrix ID and the action together before the caller proceeds."""
    app.menu(f"{kit.plist_value(t.bundle, 'CFBundleName')}/Settings…")
    select_settings_row(t, app, "Guest account" if guest else user_id)

    def ready() -> bool:
        tree = app.tree()
        button = kit.find_named(tree, "AXButton", control)
        if button and button.get("enabled") and "AXPress" in button.get("actions", []):
            return any(n["role"] == "AXStaticText" and n.get("value") == user_id for n in tree)
        tab = kit.find_named(tree, "AXButton", "Account information")
        if tab and "AXPress" in tab.get("actions", []):
            app.ax("press", "role=AXButton;exact=Account information", check=False)
        return False

    t.wait(f"{user_id}'s Account information with “{control}”", ready, 60)


# MARK: Absence


def texts_with(app: kit.App, anchor: str) -> List[str]:
    """One read of every text the windows show, which must hold `anchor`, something known to be there: a check that a
    text is absent looks at this read, never at one that saw nothing. Raises Fail naming what the read showed when the
    anchor is missing (a read that failed raises `kit.ReadFailed` before)."""
    shown = app.texts()
    if not any(anchor in text for text in shown):
        raise kit.Fail(f"a read of the window did not show “{anchor}”, which is known to be there, so it proves nothing "
                       f"absent; it showed {[x for x in shown if x.strip()][:25]}")
    return shown


def shown_of(app: kit.App, texts: List[str], anchor: str) -> List[str]:
    """Which of `texts` the windows show, in one read that also shows `anchor` (`texts_with`)."""
    shown = texts_with(app, anchor)
    return [x for x in texts if any(x in found for found in shown)]


def find_absent(app: kit.App, anchor: Dict[str, Any], **absent: Any) -> Dict[str, Any]:
    """Checks, in one read of the window's tree, that the element `anchor` (keyword arguments of `kit.App.find`, known
    to be there) is found and no element matches `absent`; returns the anchor's node. Raises Fail when the anchor is
    missing (the read proves nothing) or the absent element is there."""
    tree = app.tree()
    found = kit.first_match(tree, **anchor)
    if found is None:
        raise kit.Fail(f"a read of the window found no {anchor}, which is known to be there, so it proves nothing "
                       f"absent ({len(tree)} elements read)")
    present = kit.first_match(tree, **absent)
    if present is not None:
        raise kit.Fail(f"the window shows {absent}: “{present.get('description') or present.get('title') or present.get('value')}” "
                       f"({present.get('path')})")
    return found


def keys_uploaded(user: matrix.User, device: str) -> bool:
    """Whether the server holds device keys for `device` of `user` (the engine's first key upload)."""
    answer = user.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {user.user_id: []}})
    return device in answer.get("device_keys", {}).get(user.user_id, {})


def wait_listed(t: kit.Row, app: kit.App, name: str, timeout: float = 60) -> Dict[str, Any]:
    """Waits until the conversation list holds a cell for the conversation `name` (an AXCell whose label holds it, as
    “Plans 22d6, bob was invited”), and returns it. `wait_shows_anywhere` is not enough before selecting it: the name
    shows first in a sheet, a notice or the header, and a select made then finds no cell (B10 and L1, 2026-11-18)."""
    return app.wait_for(f"the conversation list to hold “{name}”", timeout, role="AXCell", label=name)


def open_room(t: kit.Row, app: kit.App, me: matrix.User, other: matrix.User, name: str) -> str:
    """`other` creates a room called `name` with `me` in it (joined over the API); the window then opens it. The room's
    id is kept as `t.room`, its name as `t.room_name`."""
    room = other.create_room(name, invite=[me.user_id])
    me.join(room)
    wait_listed(t, app, name)
    app.select(f"role=AXCell;label={name}")
    wait_open(t, app, name)
    t.room = room
    t.room_name = name
    return room


def wait_open(t: kit.Row, app: kit.App, name: str, timeout: float = 15) -> None:
    """Waits until the window shows the conversation `name`: its header names it and its composer is labelled
    “Message {name}”. The composer of the conversation open before also answers to a bare “Message”."""
    t.wait(f"the conversation “{name}” open, its header and composer named for it",
           lambda: conversation(app).is_of(name) and app.find(role="AXTextArea", label=f"Message {name}"), timeout)


def raise_for_dock(t: kit.Row, pid: int) -> None:
    """B54: a copy started for a suite run stays an accessory, with no Dock tile and no menu bar of its own on screen,
    until it is first active, so it never takes the front by itself; a row that reads its Dock tile raises it once (the
    one way, `notify.raise_app`, which refuses unless the copy may come forward) and gives the front back at once."""
    import notify
    before = notify.raise_app(pid)
    try:
        t.wait("the copy to be frontmost after the row raised it", lambda: notify.int_frontmost() == pid, 10)
    finally:
        notify.give_back(before)
    t.note(f"raised the copy (pid {pid}) once so it gains its Dock tile, and gave the front back to pid {before}")
