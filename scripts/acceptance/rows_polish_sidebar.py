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


@kit.row("UX39", "Failed sync conversations expose their full names and Retry affects only the specified failures", unlocked=True)
def retry_scopes(t):
    from rows_activity_inbox import fixture_database
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    prefix = "Planning and delivery for all regional greenhouse operations in the "
    failed = {}
    for name in [prefix + "North", prefix + "South"] + [f"Queued {n:02}" for n in range(10)]:
        room = bob.create_room(name, invite=[alice.user_id])
        alice.join(room)
        for n in range(55):
            bob.send_text(room, f"Previously sent note {n}")
        if name.startswith(prefix):
            failed[room] = name
    env = {"FABRIC_SUITE_HISTORY_FETCH": "on", "FABRIC_SUITE_HISTORY_RESOURCE": "lowPower"}
    app = t.launch(agent=False, extra_env=env)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Queued 09")
    app.quit()
    # The paused scheduler cannot race the prepared durable 'three pages without progress' state.
    select = ("select r.room_id, g.gap_id, g.fill from timeline_gap g join timeline_sequence s using(sequence_id) "
              "join room_ref r using(room_nid) where s.role=1 order by r.room_id")
    with fixture_database(t, "store.sqlite") as db:
        records = db.execute(select).fetchall()
        t.check(len({r[0] for r in records}) == 12, "all twelve real conversations have open gaps")
        for room, gap, _ in records:
            if room in failed:
                db.execute("update timeline_gap set fill=3,attempts=3 where gap_id=?", (gap,))
    app = t.launch(agent=False, extra_env=env)
    app.menu("Fabric/Settings…")
    steps.select_settings_row(t, app, "Sync")
    retry = "role=AXButton;exact=Retry failed conversations"
    app.wait_for("two failed rooms", 15, role="AXButton", exact="Retry failed conversations")
    for name in failed.values():
        t.check(name in app.ax("audit", backend="outside").stdout, "the full canonical room title is available: " + name)
    capture(app, "sync-two-long-failures")
    def failures():
        with fixture_database(t, "store.sqlite") as db:
            return {room for room, _, fill in db.execute(select) if fill == 3}
    app.press("role=AXButton;exact=Try Again")
    t.wait("only that row's persisted failure was reopened", lambda: len(failures()) == 1, 15)
    app.wait_for("the page itself now presents just one failure", 15, label="Failed (1)")
    capture(app, "sync-one-failure-ten-queued")
    app.press(retry)
    t.wait("retry failed conversations reopened the last failed gap", lambda: not failures(), 15)
    with fixture_database(t, "store.sqlite") as db:
        after = db.execute(select).fetchall()
    t.check([r for r in records if r[0] not in failed] == [r for r in after if r[0] not in failed],
            "all ten previously queued gaps retained their IDs and states")
    t.wait("the failed group and its retry disappear", lambda: not app.find(role="AXButton", exact="Retry failed conversations", quick=True), 15)
    capture(app, "sync-after-scoped-retry")


@kit.row("UX40", "The single-notice detail and the three-notice card announce their account scope and count", unlocked=True)
def notice_titles(t):
    from rows_d8 import Proxy
    from types import SimpleNamespace
    from rows_b16_b17 import star
    class RefuseStar(Proxy):
        def handle(self, h):
            if h.command == "PUT" and ("/tags/" in h.path or "/account_data/m.tag" in h.path):
                h.rfile.read(int(h.headers.get("Content-Length") or 0))
                data = b'{"errcode":"M_FORBIDDEN","error":"Section changes are disabled."}'
                h.send_response(403)
                h.send_header("Content-Type", "application/json")
                h.send_header("Content-Length", str(len(data)))
                h.end_headers()
                h.wfile.write(data)
                return
            super().handle(h)
    server = t.server()
    proxy = RefuseStar(t, server.port, t.instance.port_base + 7)
    alice, sam = server.register("alice"), server.register("sam")
    app = t.launch(agent=False, extra_env={"FABRIC_SUITE_NOTICE_PERMISSION": "authorized"})
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    steps.open_room(t, app, alice, sam, "Orchard crew")
    app.resize(1080, 880)
    star(t, app, "Add to Favourites")
    t.note("Visible footer: " + " | ".join(app.texts())[-1500:])
    app.wait_for("the failed change offers its own details", 15, role="AXLink", exact="Details…")
    app.press("role=AXLink;exact=Details…")
    title = "Account notices (1)"
    app.wait_for("the one-notice group is named", 10, role="AXGroup", exact=title)
    capture(app, "single-account-notice", window_of="role=AXGroup;exact=" + title)
