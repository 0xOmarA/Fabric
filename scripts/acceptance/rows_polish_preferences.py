"""Check what the actual account's Preferences shows and accepts through its native controls."""
import backends
import kit
import matrix
import steps
from rows_activity_inbox import capture
from rows_k19_shortcut_settings import RECORDING, SEARCH


def settings(t, section, blocked=()):
    server = t.server()
    alice = server.register("alice")
    alice.create_room("Garden")
    if blocked:
        alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.ignored_user_list",
                   {"ignored_users": {user: {} for user in blocked}})
    app = t.launch(agent=False, attention="attended")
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
