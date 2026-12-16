"""D14. A Mac that skipped verification at sign-in tells its user, in every encrypted conversation, that some people may
not see what is sent from it, until it is verified (the owner's report 9 of 2026-11-22; the specification has clients
hide messages from devices their owner's identity has not signed, end_to_end_encryption.md lines 68 to 71).

The account is built outside the app, as the owner's is: alice's phone (matrix-nio, the EI driver) publishes the
identity, secret storage and a key backup (as D9). Bob makes an encrypted conversation with alice. Fabric signs in and
the first-run Verify page says what skipping costs; the row skips it. Then, in the real window:

1. Light: the line above the box says this Mac isn't verified and that people whose apps hide messages from unverified
   devices won't see what is sent, with Verify This Mac…; the foot says both costs; a message sent from the Mac says in
   its menu that some people may not see it. Close hides the line; after a relaunch it is back.
2. Dark: the same line; a picture of each appearance is kept in `.build/acceptance/d14/`.
3. Verify This Mac… on the line opens the sheet of ways on and sends nothing to the phone; Use Another Device there sends
   one request; the phone verifies the Mac with emoji (vodozemac), as in D9. Then the line, the foot's words and the
   menu's row are gone.
"""

from __future__ import annotations

import secrets
import shutil
from pathlib import Path
from typing import Any, Dict, Optional

import kit
import nio_peers
import notify
import rows_b8 as b8
import rows_d1_d2 as d
import rows_d3 as d3
import rows_d7 as d7
import rows_d9 as d9
import steps
from kit import Fail, Row, row

PICTURES = kit.WORK / "d14"
LIGHT = ["-NSRequiresAquaSystemAppearance", "YES"]
DARK = ["-AppleInterfaceStyle", "Dark"]
LINE = "This Mac isn't verified, so some people may not see what you send from it."
FOOT = "and some people won't see what you send from it"
MENU = "Some people may not see this message"
WIDTHS = ((760, 480), (1180, 760), (1680, 1000))
FOOT_SENTENCE = "This Mac isn't verified, so it can't read your earlier encrypted messages, and some people won't see what you send from it."
SKIP_COST = "If you skip this for now, people whose apps hide messages from unverified devices won't see what you send"


def composer_path(app: kit.App) -> Optional[str]:
    """The path of the band that holds the line about this Mac: the parent of the element that reads the line, within
    which its Verify This Mac… and Close are found."""
    for node in app.tree():
        text = " ".join(str(node.get(k) or "") for k in ("title", "label", "description", "value"))
        if LINE in text and "/" in node.get("path", ""):
            return node["path"].rsplit("/", 1)[0]
    return None


def line_shown(app: kit.App) -> bool:
    """Whether the line about this Mac shows."""
    return any(LINE in text for text in app.texts())


def node_with(app: kit.App, text: str, role: Optional[str] = None) -> Optional[Dict[str, Any]]:
    """The first element that reads `text` (as its title, label, description or value) and has a frame."""
    for node in app.tree():
        words = " ".join(str(node.get(k) or "") for k in ("title", "label", "description", "value"))
        if text in words and node.get("frame") and (role is None or node.get("role") == role):
            return node
    return None


def check_widths(t: Row, app: kit.App, mode: str) -> None:
    """At each of the critic's widths (A124, A129): the line above the box wraps rather than being cut (two lines tall at
    760), its Verify This Mac… and close lie inside the window, and the foot's reminder is tall enough for its whole
    sentence; a picture of each width is kept for a person's eye."""
    for width, height in WIDTHS:
        t.note(f"{mode}: window resized to {width} x {height}: {app.resize(width, height)}")
        line = t.wait(f"{mode} {width}: the line above the box", lambda: node_with(app, LINE, "AXStaticText"), 30)
        window = next((n for n in app.tree() if n.get("role") == "AXWindow" and n.get("frame")), None)
        link = node_with(app, "Verify This Mac…")
        x, y, w, h = line["frame"]
        wx, wy, ww, wh = window["frame"] if window else (0, 0, 1e9, 1e9)
        t.check(width > 800 or h >= 30, f"{mode} {width}: the line is whole: {'wrapped' if h >= 30 else 'on one line'} ({w:.0f} x {h:.0f} pt)")
        t.check(link is not None and link["frame"][0] + link["frame"][2] <= wx + ww,
                f"{mode} {width}: Verify This Mac… lies inside the window ({link and link['frame']}, window {window and window['frame']})")
        # The sidebar's foot (narrow); the window's wide bottom banner says the same sentence on one line.
        foot = next((n for n in app.tree() if FOOT_SENTENCE in " ".join(str(n.get(k) or "") for k in ("title", "label", "description", "value"))
                     and n.get("frame") and n["frame"][2] < 400), None)
        if foot is not None:
            t.check(foot["frame"][3] >= 42, f"{mode} {width}: the foot reminder takes {foot['frame'][3]:.0f} pt, room for its whole sentence")
        else:
            t.note(f"{mode} {width}: no foot reminder shown at this width (another notice holds the foot, or it is closed)")
        # The window's bottom band draws a shorter copy of its sentence when the full one does not fit; Accessibility
        # still reads the full sentence, so the drawn text is read in the app (the critic's A133: at 760 the band was cut
        # after "…encrypted messages, and…").
        band = next((n for n in app.tree() if n.get("identifier") == "notificationsBanner"), None)
        if band is not None:
            drawn = [field.get("text", "") for field in app.marks(f"path={band['path']}", f"{mode} {width}: the window's foot band")]
            sentence = next((text for text in drawn if "Mac isn't verified" in text), "")
            t.check(sentence and not sentence.endswith("…") and "won't see what you send" in sentence,
                    f"{mode} {width}: the window's foot band draws a whole sentence that keeps what others won't see: “{sentence}”")
        else:
            t.note(f"{mode} {width}: no window foot band shown at this width")
        picture(t, app, f"{mode}-{width}")
        if width == 760 and kit.MAY_COME_FORWARD:
            look_in_front(t, app, f"{mode}-{width}")


def look_in_front(t: Row, app: kit.App, name: str) -> None:
    """Only with --may-come-forward: brings this row's own copy to the front, takes a picture of the screen where its
    window is (what a person sees: the real compositing, not the window's own drawing), and gives the front back. Only
    where this Mac already lets the driver capture (`axdrive capturable`, which never prompts); else nothing comes forward."""
    if kit.drive(["capturable"]).stdout.strip() != "yes":
        t.note(f"{name}: not looked at in front: this Mac does not let the driver capture the screen")
        return
    before = notify.raise_app(app.pid)
    try:
        window = t.wait("the copy's window in front", lambda: next(
            (n for n in app.tree() if n.get("role") == "AXWindow" and n.get("frame")), None), 10)
        x, y, w, h = window["frame"]
        PICTURES.mkdir(parents=True, exist_ok=True)
        kept = PICTURES / f"screen-{name}.png"
        kit.run(["/usr/sbin/screencapture", "-x", "-R", f"{int(x)},{int(y)},{int(w)},{int(h)}", str(kept)], check=False)
        t.note(f"{name}: the copy in front, the screen's picture of its window kept as {kept}")
    finally:
        notify.give_back(before)


def picture(t: Row, app: kit.App, mode: str) -> Path:
    """The main window as the copy draws it, kept as a PNG."""
    answer = app.in_app_picture(f"d14-{mode}", f"the {mode} window")
    PICTURES.mkdir(parents=True, exist_ok=True)
    kept = PICTURES / f"{mode}.png"
    kit.run(["/usr/bin/sips", "-s", "format", "png", str(answer["path"]), "--out", str(kept)], check=False)
    t.note(f"{mode}: the window drew itself (appearance {answer.get('appearance')}), kept as {kept}")
    return kept


def menu_says(t: Row, app: kit.App, text: str, words: str, room: str) -> bool:
    """Opens the More actions card of the message reading `text` and tells whether it shows `words`. The sidebar's cell
    of `room` quotes the message as its preview and is not the message (as in B8)."""
    def cell() -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXCell" and text in n.get("description", "")
                     and not n.get("description", "").startswith(room)), None)

    t.wait(f"a transcript cell reading “{text}”", cell, 30)
    shown = None
    for attempt in range(3):
        try:
            shown = b8.show_menu_on(app, cell, text)
            break
        except Fail as failure:
            # The local copy of a just-sent message is replaced by the server's: the cell can move under the act once.
            if "moved under the act" not in str(failure) or attempt == 2:
                raise
            t.note(f"the message's cell moved under Show Menu ({str(failure)[:80]}…); asking again")
            t.wait(f"a transcript cell reading “{text}”", cell, 30)
    assert shown is not None
    if shown.returncode != 0:
        raise Fail(f"Show Menu on the message “{text}” was refused: {shown.stderr.strip()}")
    try:
        t.wait("the More actions card to open", lambda: steps.shows_anywhere(app, "Not seen yet")
               or steps.shows_anywhere(app, "Seen by"), 15)
    except Fail:
        pass
    # The rows of who may not see the message are read from the store after the card opens, and land a moment later.
    try:
        t.wait(f"the card to say “{words}”", lambda: steps.shows_anywhere(app, words), 10, interval=0.5)
        return True
    except Fail:
        return False


@row("D14", "An unverified Mac says above the box that some people may not see what is sent, until it is verified",
     unlocked=True)
def d14(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    host = nio_peers.NioHost(t)
    oracle = d7.Oracle(t)
    table = d3.nio_emoji_table()
    phone = host.open(alice, "alice's phone")
    identity = phone.call("ext_ei_verify_identity", password=alice.password)
    built = oracle.call("build", base=server.url, user_id=alice.user_id, token=alice.token, password=alice.password,
                        seeds=identity["seeds"], sessions=[])
    t.check(bool(built.get("version")), f"outside the app: alice's phone {phone.device_id} holds her identity; secret "
                                        f"storage and key backup {built.get('version')} exist")
    name = f"Quay notes {secrets.token_hex(3)}"
    room = bob.create_room(name, invite=[alice.user_id], encrypted=True)
    alice.join(room)
    shutil.rmtree(PICTURES, ignore_errors=True)

    # 1. Light, first launch: the first-run page says what skipping costs; skipped; the line, the foot and the menu.
    app = t.launch(agent=False, arguments=LIGHT)
    mac = steps.sign_in(t, app, server, alice, keep_first_run=True)
    t.wait("the first-run page Verify this Mac", lambda: steps.first_run_page(app) == "Verify this Mac" or None, 90)
    t.check(steps.shows_anywhere(app, SKIP_COST), "the first-run Verify page says what skipping costs")
    steps.skip_first_run(t, app)
    d.open_room_by_name(t, app, name)
    t.wait("the line above the box about this Mac", lambda: line_shown(app), 60)
    path = t.wait("the composer surface", lambda: composer_path(app), 30)
    labels = [" ".join(str(n.get(k) or "") for k in ("title", "label", "description", "value")) for n in app.tree()
              if n.get("path", "").startswith(path + "/")]
    t.check(any("Verify This Mac…" in label for label in labels),
            f"the line offers Verify This Mac… (the composer's controls: {[l.strip() for l in labels if l.strip()][:12]})")
    t.check(any(FOOT in text for text in app.texts()), "the foot of the window says both costs of an unverified Mac")
    text = f"From this Mac {secrets.token_hex(3)}"
    d.send(app, text)
    t.wait("the message on the server, encrypted", lambda: any(
        e.get("type") == "m.room.encrypted" and e.get("sender") == alice.user_id for e in bob.messages(room)), 45)
    t.check(menu_says(t, app, text, MENU, name), "the sent message's menu says some people may not see it")
    t.check(not steps.shows_anywhere(app, "more person can't read this"),
            "the menu never counts the account itself as one more person who can't read the message")
    picture(t, app, "light")
    check_widths(t, app, "light")
    path = t.wait("the composer surface", lambda: composer_path(app), 30)
    app.press(f"role=AXButton;exact=Close;within={path}")
    t.wait("the line to close", lambda: not line_shown(app), 15)
    d7.quit_app(t, app)

    # 2. Dark, a relaunch: the line is back.
    app = t.launch(agent=False, arguments=DARK)
    d.open_room_by_name(t, app, name)
    t.wait("the line back after a relaunch", lambda: line_shown(app), 60)
    picture(t, app, "dark")
    check_widths(t, app, "dark")

    # 3. Verify This Mac… on the line: the phone verifies the Mac (as D9), and every word of it goes.
    path = t.wait("the composer surface", lambda: composer_path(app), 30)
    phone.call("ext_ei_nio_track", user=alice.user_id)
    app.press(f"label=Verify This Mac…;within={path}")
    # Since 2026-11-24 the link opens the sheet of ways on; nothing reaches the phone until Use Another Device is chosen.
    t.wait("the Verify This Mac sheet's Use Another Device", lambda: node_with(app, "Use Another Device"), 30)
    t.check(not d9.requests_from(phone, alice, mac), "opening Verify This Mac sent no request to the phone")
    app.press("role=AXButton;exact=Use Another Device")
    first = t.wait("the Mac's verification request at the phone", lambda: d9.requests_from(phone, alice, mac) or None, 90)
    request = first[-1]
    flow = d3.PeerFlow(t, phone, alice, mac, None, request["transaction_id"])
    flow.send("m.key.verification.ready", {"from_device": phone.device_id, "methods": d3.METHODS})
    t.wait("the sheet's method choice", lambda: d3.method_choice_shown(app), 60)
    d3.press_in_sheet(t, app, "Compare Emoji")
    start = flow.take("m.key.verification.start")
    phone.call("ext_ei_nio_forget", txn=flow.id)
    phone_key = phone.call("ext_ei_sas_create", txn=flow.id)["key"]
    commitment = phone.call("ext_ei_sas_commitment", txn=flow.id, start=start)["commitment"]
    flow.send("m.key.verification.accept", {
        "method": "m.sas.v1", "key_agreement_protocol": "curve25519-hkdf-sha256", "hash": "sha256",
        "message_authentication_code": "hkdf-hmac-sha256.v2", "short_authentication_string": ["decimal", "emoji"],
        "commitment": commitment})
    mac_key = flow.take("m.key.verification.key")["key"]
    flow.send("m.key.verification.key", {"key": phone_key})
    phone.call("ext_ei_sas_establish", txn=flow.id, key=mac_key)
    t.wait("seven emoji in the sheet", lambda: d3.sheet_emoji(app, table), 60)
    phone_mac = phone.call("ext_ei_sas_mac", txn=flow.id, sender=[alice.user_id, phone.device_id], receiver=[alice.user_id, mac],
                           keys=[[f"ed25519:{phone.device_id}", identity["device_key"]],
                                 [f"ed25519:{identity['master']}", identity["master"]]])["content"]
    phone_mac.pop("transaction_id", None)
    flow.send("m.key.verification.mac", phone_mac)
    d3.press_in_sheet(t, app, "They Match")
    flow.take("m.key.verification.mac")
    flow.take("m.key.verification.done")
    flow.send("m.key.verification.done", {})
    names = d9.answer_secrets(t, phone, alice, mac)
    t.note(f"the Mac asked the phone for {names}")
    # The sheet over the window ends on the other device's name and "Verified." (the end mark of 2026-11-24); Settings,
    # when it is the window in front, says "This Mac is verified.".
    def sheet_verified() -> bool:
        return bool(d3.sheet_says(app, "This Mac is verified") or d3.sheet_says(app, "Verified."))

    def verified() -> Optional[str]:
        if sheet_verified():
            return "sheet"
        if any(s.startswith("This Mac is verified") for s in d7.settings_texts(app)):
            return "settings"
        return None
    where = t.wait("the sheet or Settings to say this Mac is verified", verified, 60, interval=0.5)
    t.note(f"the {where} says this Mac is verified")
    if sheet_verified():
        d3.press_in_sheet(t, app, "Done")
    d7.close_settings(t, app)
    d.open_room_by_name(t, app, name)
    t.wait("the line to go once this Mac is verified", lambda: not line_shown(app), 60)
    t.check(not any(FOOT in text for text in app.texts()), "the foot no longer speaks of an unverified Mac")
    t.check(not menu_says(t, app, text, MENU, name), "the sent message's menu no longer says some people may not see it")
    d7.quit_app(t, app)
