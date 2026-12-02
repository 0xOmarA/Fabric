"""Check what the actual account's Preferences shows and accepts through its native controls."""
import json

import backends
import kit
import matrix
import steps
from rows_activity_inbox import capture
from rows_k19_shortcut_settings import RECORDING, SEARCH


def settings(t, section, blocked=(), env=None):
    server = t.server()
    alice = server.register("alice")
    alice.create_room("Garden")
    if blocked:
        alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.ignored_user_list",
                   {"ignored_users": {user: {} for user in blocked}})
    app = t.launch(agent=False, attention="attended", extra_env=env)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Garden")
    app.menu("Fabric/Settings…")
    steps.select_settings_row(t, app, section)
    return app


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
    app = settings(t, "Privacy & security", users)
    app.resize(500, 650)
    for user in users:
        control = app.wait_for(f"unblock targets {user}", 12, role="AXButton", label=user)
        app.ax("focus", f"path={control['path']}")
    capture(app, "blocked-addresses-narrow")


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
