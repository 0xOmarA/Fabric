"""Check what the actual account's Preferences shows and accepts through its native controls."""
import json
from collections import Counter

import backends
import kit
import matrix
import steps
from rows_activity_inbox import capture
from rows_k7 import Picture
from rows_k19_shortcut_settings import RECORDING, SEARCH


def settings(t, section, blocked=(), env=None, arguments=None):
    server = t.server()
    alice = server.register("alice")
    alice.create_room("Garden")
    if blocked:
        alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.ignored_user_list",
                   {"ignored_users": {user: {} for user in blocked}})
    return sign_in_to_settings(t, server, alice, section, "Garden", env, arguments)


def sign_in_to_settings(t, server, alice, section, room, env=None, arguments=None):
    app = t.launch(agent=False, attention="attended", extra_env=env, arguments=arguments)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, room)
    app.menu("Fabric/Settings…")
    steps.select_settings_row(t, app, section)
    return app


def visible_control(t, app, role, label):
    """Reveal a control through the native pane before capturing or operating it."""
    return visible_group(t, app, [(role, label)])[0]


def visible_group(t, app, fields):
    """Keep a set of labels and controls entirely inside the same visible viewport."""
    def reveal():
        nodes = app.tree(32)
        targets = [next((n for n in nodes if n["role"] == role and
                         value in (kit.name_of(n), n.get("value"))), None) for role, value in fields]
        if not all(targets):
            return None
        area = next((n for n in reversed(nodes) if n["role"] == "AXScrollArea"
                     and all(target["path"].startswith(n["path"] + "/") for target in targets)), None)
        if not area:
            return None
        _, top, _, height = area["frame"]
        start = min(n["frame"][1] for n in targets)
        end = max(n["frame"][1] + n["frame"][3] for n in targets)
        if top <= start and end <= top + height:
            return targets
        app.scroll(f"path={area['path']}", by=round((start + end - height) / 2 - top))
        return None
    return t.wait("the complete controls are visible in their pane", reveal, 20, interval=0.3)


@kit.row("UIR2", "Removing a notification exception restores only its conversation on the server", unlocked=True)
def notification_exception_rows(t):
    names = ["Garden planning and social events for the eastern district",
             "Garden planning and social events for the western district"]
    rooms = {}

    server = t.server()
    alice = server.register("alice")
    for name in names:
        room = alice.create_room(name)
        alice.call("PUT", f"/_matrix/client/v3/pushrules/global/override/{matrix.quote(room)}",
                   {"conditions": [{"kind": "event_match", "key": "room_id", "pattern": room}], "actions": []})
        rooms[name] = room
    app = sign_in_to_settings(t, server, alice, "Notifications", names[0], arguments=["-AppleInterfaceStyle", "Dark"])
    actions = ["Use Account Default for " + name for name in names]
    fields = [(role, name) for name in names for role in ("AXStaticText", "AXPopUpButton")]
    for theme in ("dark", "light"):
        if theme == "light":
            app.quit()
            app = t.launch(agent=False, attention="attended", arguments=["-NSRequiresAquaSystemAppearance", "YES"])
            steps.wait_listed(t, app, names[0])
            app.menu("Fabric/Settings…")
            steps.select_settings_row(t, app, "Notifications")
        for width in (472, 1050):
            app.resize(width, 650)
            field = visible_control(t, app, "AXTextField", "Keywords")
            viewport = next(n for n in reversed(app.tree(32)) if n["role"] == "AXScrollArea" and field["path"].startswith(n["path"] + "/"))
            left, _, field_width, _ = field["frame"]
            pane_left, _, pane_width, _ = viewport["frame"]
            t.check(pane_left < left and left + field_width < pane_left + pane_width,
                    f"{theme}, {width} pt: both edges of the Keywords field fit inside the scroll pane")
            capture(app, f"notification-keywords-{theme}-{width}")
            targets = visible_group(t, app, fields)
            for label, menu in zip(targets[::2], targets[1::2]):
                _, y, label_width, h = label["frame"]
                t.check(label_width > 200 and menu["frame"][1] >= y + h,
                        f"{theme}, {width} pt: {label['value']} has its full label above its setting")
            capture(app, f"notification-exceptions-{theme}-{width}")
    app.press(f"role=AXButton;exact={actions[0]}")

    def default_restored():
        overrides = alice.call("GET", "/_matrix/client/v3/pushrules/")["global"]["override"]
        ids = {rule["rule_id"] for rule in overrides}
        return rooms[names[0]] not in ids and rooms[names[1]] in ids

    t.wait("the other room stays muted when this room returns to the account default", default_restored, 20)
    visible_control(t, app, "AXButton", actions[1])
    t.wait("the removed exception leaves the list", lambda: not app.find(role="AXButton", exact=actions[0]), 12)
    capture(app, "notification-exception-remaining")


@kit.row("UX43", "Current and factory mouse gestures both find their command; unbound commands have one label", unlocked=True)
def shortcuts(t):
    app = settings(t, "Keyboard Shortcuts")
    command = "Expand or Collapse All Sidebar Sections"
    app.set(SEARCH, command)
    recorder = "role=AXButton;id=fabric.shortcut.navigation.allSections"
    app.press(recorder)
    app.wait_for("the modifier recorder", 12, role="AXButton", label=RECORDING)
    app.click(recorder, modifiers=("command", "shift"))
    app.wait_for("the live modified click", 12, role="AXButton", exact=command + " ⇧⌘Click")
    for name, query in [("active", "shift cmd click"), ("factory", "opt click")]:
        app.set(SEARCH, query)
        app.wait_for("the modified action is found", 12, role="AXButton", exact=command + " ⇧⌘Click")
        capture(app, f"shortcut-{name}-click")
    app.set(SEARCH, "About Fabric")
    app.wait_for("an unassigned default", 12, role="AXButton", exact="About Fabric Unassigned")
    t.check(not app.find(role="AXStaticText", label="Default: Unassigned"), "the unassigned default is shown once")
    capture(app, "unassigned-about")
    app.set(SEARCH, command)
    app.press(f"role=AXButton;exact=Clear {command}")
    app.wait_for("the explicitly cleared shortcut", 12, role="AXButton", exact=command + " Unassigned")
    capture(app, "cleared-pointer-shortcut")
    app.press(f"role=AXButton;exact=Reset {command}")
    app.wait_for("the default click", 12, role="AXButton", exact=command + " ⌥Click")


@kit.row("UX68", "Notification privacy describes the same message at each level", unlocked=True)
def previews(t):
    app = settings(t, "Notifications")
    for title in ("Sender and message", "Sender only", "No details"):
        app.wait_for(title, 12, role="AXRadioButton", label=title)
    capture(app, "notification-privacy-examples")


@kit.row("UX66", "The narrow privacy pane preserves both full blocked addresses", unlocked=True)
def blocked(t):
    users = [f"@a.very.long.similar.address.with.a.shared.local.part:{side}.example" for side in ("east", "west")]
    app = settings(t, "Privacy & security", users, arguments=["-AppleInterfaceStyle", "Dark"])
    for theme in ("dark", "light"):
        if theme == "light":
            app.quit()
            app = t.launch(agent=False, attention="attended", arguments=["-NSRequiresAquaSystemAppearance", "YES"])
            steps.wait_listed(t, app, "Garden")
            app.menu("Fabric/Settings…")
            steps.select_settings_row(t, app, "Privacy & security")
        for layout, width in (("narrow", 500), ("minimum", 472), ("wide", 1050)):
            app.resize(width, 650)
            for user in users:
                control = app.wait_for(f"unblock targets {user}", 12, role="AXButton", label=user)
                app.ax("focus", f"path={control['path']}")
            nodes = app.tree(32)
            identities = [n["frame"] for n in nodes if kit.name_of(n) in users]
            t.check(len(identities) == 2, f"{theme} {layout}: each address is fully exposed")
            top, bottom = sorted(identities, key=lambda frame: frame[1])
            gap = bottom[1] - top[1] - top[3]
            t.check(gap >= 9, f"{theme} {layout}: {gap:g} pt between identities fits both insets and the divider")
            sentence = next(n for n in nodes if "Recovery is not set up." in n.get("value", ""))
            pane = next(n for n in nodes if n["role"] == "AXScrollArea" and sentence["path"].startswith(n["path"] + "/"))
            x, _, text_width, _ = sentence["frame"]
            px, _, pw, _ = pane["frame"]
            t.check(px <= x and x + text_width <= px + pw, f"{theme} {layout}: the entire recovery explanation fits its pane")
            name = "blocked-addresses-narrow" if (theme, layout) == ("dark", "narrow") else f"blocked-{theme}-{layout}"
            window = next(n["frame"] for n in nodes if n["role"] == "AXWindow")
            picture = Picture(capture(app, name, measure=True), window)
            check_blocked_edges(t, picture, window, top, bottom)
    first, second = users
    control = app.wait_for("first identity's action", 12, role="AXButton", label=first)
    app.press(f"path={control['path']}")
    t.wait("only the first blocked person disappears",
           lambda: not app.find(role="AXButton", label=first, quick=True) and app.find(role="AXButton", label=second, quick=True), 12)
    capture(app, "blocked-one-remaining")
    control = app.wait_for("remaining identity's action", 12, role="AXButton", label=second)
    app.press(f"path={control['path']}")
    app.wait_for("the blocked list switches to its empty content", 12, label="You haven't blocked anyone yet.")
    capture(app, "blocked-list-empty")


def check_blocked_edges(t, picture, window, top, bottom):
    """Read the four clearances independently from the painted card and its two accessible identities."""
    x = round((top[0] + top[2] / 2 - window[0]) * picture.scale)
    for frame, label in ((top, "first"), (bottom, "second")):
        for coordinate, direction, side in ((frame[1], -1, "above"), (frame[1] + frame[3], 1, "below")):
            edge = round((coordinate - window[1]) * picture.scale)
            first = edge - 1 if direction == -1 else edge
            strip = [picture.pixel(x, first + direction * distance) for distance in range(round(9 * picture.scale))]
            fill = Counter(strip).most_common(1)[0][0]
            pixels = next((i for i, colour in enumerate(strip) if colour != fill), None)
            t.check(pixels is not None, f"the card paints an edge {side} the {label} identity")
            clearance = pixels / picture.scale
            t.check(abs(clearance - 4) <= 1 / picture.scale, f"{clearance:g} pt of clear surface {side} the {label} identity")


@kit.row("UIR1", "Kept interface files reserve space around their independent recovery and removal controls", unlocked=True)
def damaged_file_rows(t):
    t.root.mkdir(parents=True, exist_ok=True)
    files = [f"ui.sqlite.corrupt-{index}" for index in (1, 2)]
    for name in files:
        (t.root / name).write_bytes(b"unreadable test database")
    server = t.server()
    person = server.register("an.account.with.a.very.long.name.for.testing.storage.at.minimum.width")
    person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname", {"displayname": "Garden coordinator"})
    person.create_room("Garden")
    app = sign_in_to_settings(t, server, person, "Storage", "Garden", arguments=["-AppleInterfaceStyle", "Dark"])
    for name in files:
        app.wait_for(name, 12, label=name)
    for theme in ("dark", "light"):
        if theme == "light":
            app.quit()
            app = t.launch(agent=False, attention="attended", arguments=["-NSRequiresAquaSystemAppearance", "YES"])
            steps.wait_listed(t, app, "Garden")
            app.menu("Fabric/Settings…")
            steps.select_settings_row(t, app, "Storage")
        for width in (472, 1050):
            app.resize(width, 650)
            identity = visible_control(t, app, "AXUnknown", "Garden coordinator, " + person.user_id)
            t.check(identity["frame"][3] > 40, f"{theme}, {width} pt: the account name and wrapped address fit together")
            capture(app, f"storage-identity-{theme}-{width}")
            buttons = [node for node in app.tree(32) if node["role"] == "AXButton" and kit.named(node, "Recover Drafts")]
            t.check(len(buttons) == 2, "each file has an independent recovery action")
            app.ax("focus", f"path={buttons[-1]['path']}")
            capture(app, f"damaged-files-{theme}-{width}")



def update_preferences(t, mode):
    folder = t.root
    folder.mkdir(parents=True, exist_ok=True)
    name = "Fabric-9.8.7-macos-universal.dmg"
    url = "https://github.com/0xOmarA/Fabric/releases/download/v9.8.7/" + name
    (folder / "Latest.json").write_text(json.dumps({
        "id": 1, "tag_name": "v9.8.7", "draft": False, "prerelease": False, "body": "Sample release notes",
        "assets": [{"id": 2, "name": name, "state": "uploaded", "size": 4096,
                    "digest": "sha256:" + "1" * 64, "browser_download_url": url}]}))
    app = settings(t, "Software Updates", env={"FABRIC_SUITE_UPDATE_MODE": mode})
    checks = "Automatically check for updates"
    installs = "Automatically download and install updates"
    def switch(title):
        return next(n for n in app.tree(32) if kit.name_of(n) == title)
    def switch_value(title):
        return str(switch(title).get("value")).lower() in ("1", "on", "true")
    def click_label(title):
        # The caption is excluded from the accessibility tree so the switch is one announced target.
        control = switch(title)
        parent = next(n for n in app.tree(32) if n["role"] == "AXSheet" and
                      control["path"].startswith(n["path"] + "/") and n["frame"][2] >= 350)
        x, y, _, h = control["frame"]
        px, py, _, _ = parent["frame"]
        offset = (x - px - 305, y - py + h / 2 - 8)
        t.note(app.ax("first-click", "role=AXSheet", f"{offset[0]},{offset[1]}", backend=backends.IN_APP).stdout)
        app.click(f"path={parent['path']}", at=offset)
    t.wait("the two switches load", lambda: app.find(label=installs, quick=True), 15)
    if mode == "managed":
        t.wait("the managed explanation", lambda: any("managed by your organization" in s for s in app.texts()), 10)
        t.check(switch(installs).get("enabled") is False and switch(checks).get("enabled") is False, "managed controls are disabled")
        click_label(checks)
        t.check(not switch_value(checks), "clicking a disabled caption keeps its existing value")
        capture(app, "updates-managed")
        return
    if not app.find(role="AXButton", label="Download", quick=True):
        app.press("role=AXButton;exact=Check Now")
    action = "Download from GitHub…" if mode == "discovery" else "Download and Install…"
    app.wait_for("the usable action for this build", 15, role="AXButton", exact=action)
    capture(app, f"updates-{mode}-offer")
    if mode == "discovery":
        t.check(switch(installs).get("enabled") is False, "a discovery-only build cannot promise installation")
        app.resize(600, 730)
        for appearance in ("light", "dark"):
            app.ax("test-appearance", appearance, backend=backends.IN_APP)
            app.wait_for("the offer in compact Preferences", 10, role="AXButton", exact=action)
            t.check(switch(checks).get("enabled") is True and switch(installs).get("enabled") is False,
                    f"compact {appearance} Preferences exposes only the available update switch as enabled")
        return
    click_label(checks)
    t.wait("clicking the caption disabled checks", lambda: not switch_value(checks), 5)
    t.check(not switch_value(installs) and switch(installs).get("enabled") is False, "disabling checks also disables installs")
    t.check("Turn on automatic update checks" in app.ax("audit", backend=backends.OUTSIDE).stdout, "the disabled switch explains how to enable it")
    capture(app, "updates-checks-disabled")
    app.click(f"path={switch(checks)['path']}")
    t.wait("one switch click enabled checks", lambda: switch_value(checks), 5)
    target = f"role=AXCheckBox;exact={installs}"
    app.ax("focus", target)
    t.note(app.ax("keys", target, "space", backend=backends.IN_APP).stdout)
    t.wait("one keyboard activation enabled installs", lambda: switch_value(installs), 5)
    capture(app, "updates-automation-enabled")


@kit.row("UX26", "Update switch labels, switches and Space each act once; turning off checks explains installation", unlocked=True)
def update_switches(t):
    update_preferences(t, "install")


@kit.row("UX37", "Managed installations explain the two disabled update controls", unlocked=True)
def managed_updates(t):
    update_preferences(t, "managed")


@kit.row("UX54", "Discovery-only builds provide the release download without promising installation", unlocked=True)
def discovery_updates(t):
    update_preferences(t, "discovery")


@kit.row("UX67", "Restricted guest actions expose their explanation on a focusable preferences row", unlocked=True)
def guest_settings(t):
    from rows_a7 import continue_as_guest
    server = t.server()
    app = t.launch(agent=False, attention="attended")
    continue_as_guest(t, app, server, "Visitor")
    app.wait_for("the signed-in guest", 30, role="AXRadioButton", label="Home")
    app.menu("Fabric/Settings…")
    steps.select_settings_row(t, app, "Privacy & security")
    capture(app, "guest-privacy-overview")
    reason = "With a full account you can also choose"
    def row():
        return next((n for n in app.tree(32) if reason in (kit.name_of(n) + str(n.get("value", ""))) and n.get("enabled") is not False), None)
    target = t.wait("the enabled containing row carries its reason", row, 15)
    app.ax("focus", f"path={target['path']}")
    capture(app, "guest-privacy-restriction")


@kit.row("UX57", "The focused sign-in code action names its purpose without reading the secret", unlocked=True)
def named_sign_in_code(t):
    from rows_b23 import CapabilityProxy

    def advertise(answer):
        return {**answer, "capabilities": {**answer.get("capabilities", {}), "m.get_login_token": {"enabled": True}}}

    class TokenCapable(CapabilityProxy):
        REWRITES = [(f"/_matrix/client/{v}/capabilities", advertise) for v in ("v3", "r0")]

    server = t.server()
    alice = server.register("alice")
    alice.create_room("Garden")
    proxy = TokenCapable(t.instance.port_base + 7, server.url)
    try:
        app = t.launch(agent=False, attention="attended")
        steps.sign_in(t, app, proxy, alice)
        app.menu("Fabric/Settings…")
        steps.select_settings_row(t, app, "alice")
        app.press("role=AXButton;exact=Devices")
        app.press("role=AXButton;exact=Get Sign-In Code…")
        def challenge():
            return app.find(subrole="AXSecureTextField") or app.find(role="AXButton", exact="Copy sign-in code")
        current = t.wait("the issuer response", challenge, 15)
        if current["subrole"] == "AXSecureTextField":
            t.check(app.ax("set", "subrole=AXSecureTextField", alice.password, check=False).returncode == 0, "the isolated device answered its password challenge")
            buttons = [kit.name_of(n) for n in app.tree(32) if n["role"] == "AXButton" and n.get("enabled")]
            t.note("Authentication commands: " + ", ".join(buttons[-20:]))
            action = next(name for name in ("Confirm", "Continue", "Sign In", "Authenticate", "Verify") if name in buttons)
            app.press("role=AXButton;exact=" + action)
        copy = app.wait_for("the one-time code copy command", 15, role="AXButton", exact="Copy sign-in code")
        app.ax("focus", "path=" + copy["path"])
        t.check(kit.name_of(copy) == "Copy sign-in code", "the focused command names only the action")
        capture(app, "copy-sign-in-code")
    finally:
        proxy.close()


@kit.row("UX58", "First run explains recovery keys and passphrases and names the import route only for a key export", unlocked=True)
def recovery_instructions(t):
    from rows_d5 import published_device_signed
    from rows_d7 import NioHost, Oracle
    server = t.server()
    alice = server.register("alice")
    oracle = Oracle(t)
    phone = NioHost(t).open(alice, "garden phone")
    identity = phone.call("ext_ei_verify_identity", password=alice.password)
    phrase = "Peas climb the garden fence in June"
    backup = oracle.call("build", base=server.url, user_id=alice.user_id, token=alice.token, password=alice.password,
                         seeds=identity["seeds"], sessions=[], passphrase=phrase)
    for case, value in (("key", backup["recovery_key"]), ("passphrase", phrase)):
        if case == "passphrase": t.new_root()
        app = t.launch(agent=False, attention="attended")
        device = steps.sign_in(t, app, server, alice, keep_first_run=True)
        app.press("role=AXButton;exact=Use Recovery Key")
        app.wait_for("the key and passphrase instruction", 12, label="Enter your 48-character recovery key or the passphrase")
        field = "subrole=AXSecureTextField"
        if case == "key":
            capture(app, "first-run-recovery-instruction")
            exported = "-----BEGIN MEGOLM SESSION DATA-----\n" + "A" * 5000 + "\n-----END MEGOLM SESSION DATA-----"
            app.ax("set", field, exported, check=False)
            t.wait("the local import explanation", lambda: any("exported keys file" in s and "Import Keys" in s for s in app.texts()), 12)
            capture(app, "first-run-recovery-file-mismatch")
        t.check(app.ax("set", field, value, check=False).returncode == 0, "the field accepts the dummy account's " + case)
        app.press("role=AXButton;exact=Continue")
        t.wait("this account signed the new Mac using its " + case,
               lambda: published_device_signed(alice, device), 60)
        t.wait("the verify page has advanced", lambda: not app.find(role="AXTextField", subrole="AXSecureTextField"), 15)
        capture(app, "first-run-accepted-" + case)
        app.quit()


@kit.row("UX96", "An open profile edit survives a live appearance change and the compact Preferences breakpoint", unlocked=True)
def profile_appearance(t):
    from rows_polish_conversation import open_garden, editor
    from rows_a10_b20 import NAME, open_account_information
    app, alice, _, _ = open_garden(t)
    app.resize(1150, 730)
    open_account_information(t, app, alice)
    app.ax("focus", NAME)
    app.ax("keys", NAME, "cmd+a", "text:Greenhouse editor, east wing", backend=backends.IN_APP)
    editor(app, NAME, "select", "12", "6")
    def state():
        return editor(app, NAME, "state")
    before = state()
    t.check(before["focused"] and before["selection"] == [12, 6], "the user's unfinished name edit has a selected word")
    for mode, width in (("dark", 1150), ("light", 472), ("dark", 1150)):
        app.ax("test-appearance", mode, backend=backends.IN_APP)
        app.resize(width, 730)
        after = state()
        t.check(after["focused"] and after["text"] == before["text"] and after["selection"] == before["selection"],
                "resizing and restyling preserve the selection and first responder")
        capture(app, f"preferences-edit-{mode}-{width}")
    app.ax("keys", NAME, "text:staff", backend=backends.IN_APP)
    t.check(state()["text"] == before["text"][:12] + "staff" + before["text"][18:], "typing continues at the original selection")
