"""Account notices, permission explanations and unread destinations in the signed-in sidebar."""
import kit
import steps
from rows_activity_inbox import capture


def first_login(t, count, permission, resource):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    names = []
    for i in range(count):
        name = f"Garden {i+1:02}"
        room = bob.create_room(name, invite=[alice.user_id])
        alice.join(room)
        for j in range(55 if i == 0 else 1):
            bob.send_text(room, f"Before sign-in {j}")
        names.append(name)
    app = t.launch(agent=False, attention="idle", extra_env={
        "FABRIC_SUITE_NOTICE_PERMISSION": permission, "FABRIC_SUITE_HISTORY_FETCH": "on",
        "FABRIC_SUITE_HISTORY_RESOURCE": resource})
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, names[0])
    app.resize(950, 600)
    capture(app, f"first-login-{permission.lower()}-{count}")
    app.press("role=AXButton;exact=View unread messages")
    capture(app, f"unread-destination-{count}")
    return app


def check_health(t, app, resource, permission):
    sync = app.wait_for("a paused history sync", 30, role="AXLink", label="History sync paused")
    expected = "Low Power Mode" if resource == "lowPower" else "disk is almost full"
    if expected not in str(sync.get("help", "")):
        audit = app.ax("audit", backend="outside")
        t.check(expected in audit.stdout, f"the paused sync link exposes {expected} as accessible help")
    app.hover("role=AXLink;label=History sync paused")
    capture(app, f"paused-history-{resource.lower()}")
    label = "Notifications are off" if permission == "denied" else "Allow notifications"
    more = app.wait_for("the folded permission reason", 15, role="AXButton", label=label)
    app.press(f"path={more['path']}")
    capture(app, f"account-notices-{permission.lower()}", window_of="role=AXGroup;label=Account notices (")
    title = next((n for n in app.tree(32) if "Account notices (" in kit.name_of(n)), None)
    t.check(title is not None, "the expanded card announces account notices and their count")
    expected_action = "Settings" if permission == "denied" else "Allow notifications"
    t.check(any(expected_action in kit.name_of(n) and n["role"] == "AXLink" for n in app.tree(32)),
            "the concrete permission action matches the state")


@kit.row("UX7", "Denied notification permission identifies Settings and a low disk pause explains itself", unlocked=True)
def denied(t):
    app = first_login(t, 1, "denied", "lowDisk")
    check_health(t, app, "lowDisk", "denied")


@kit.row("UX10", "Undecided notification permission offers the prompt and a low power pause explains itself", unlocked=True)
def undecided(t):
    app = first_login(t, 12, "notDetermined", "lowPower")
    check_health(t, app, "lowPower", "notDetermined")
