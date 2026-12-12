"""Keep a stable choice when two federated directory entries have the same display name."""
import json
import threading
from types import SimpleNamespace

import backends
import matrix
import steps
from kit import row
from rows_activity_inbox import capture
from rows_b4_b5 import COMPOSER, press_send, wait_sent
from rows_d8 import Proxy


NAME = "Robin Ellis"
IDS = [f"@robin.with.a.long.shared.local.part:{domain}.example" for domain in ("east", "west")]


class Directory(Proxy):
    def __init__(self, t, upstream):
        self.release = threading.Event()
        self.release.set()
        self.waiting = threading.Event()
        super().__init__(t, upstream, t.instance.port_base + 7)

    def rewrite(self, method, bare, data):
        if method == "POST" and bare.endswith("/user_directory/search"):
            self.waiting.set()
            self.release.wait(30)
            return json.dumps({"limited": False, "results": [
                {"user_id": address, "display_name": NAME} for address in IDS]}).encode()
        return super().rewrite(method, bare, data)

    def stop(self):
        self.release.set()
        super().stop()


@row("B59", "Federated recipients stay identifiable before and after choosing them", unlocked=True)
def federated_recipients(t):
    server = t.server()
    alice = server.register("alice")
    room = alice.create_room("Garden")
    t.room = room
    local = []
    for index in range(10):
        person = server.register(f"robin{index:02d}")
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname",
                    {"displayname": f"Robin {index:02d}"})
        alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/invite", {"user_id": person.user_id})
        person.join(room)
        local.append(person.user_id)
    directory = Directory(t, server.port)
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, SimpleNamespace(url=directory.url), alice)
    steps.wait_listed(t, app, "Garden")
    app.menu("File/New Message")
    for address in IDS:
        app.wait_for("the To field", 15, role="AXTextField", exact="To")
        app.set("role=AXTextField;exact=To", "Robin Ellis")
        app.wait_for("the directory offers the exact account", 15, role="AXButton", label=address)
        app.press(f"role=AXButton;label={address}")
    for address in IDS:
        app.wait_for("both chosen chips identify their account", 12, role="AXPopUpButton", label=address)
    capture(app, "same-name-selected-recipients")
    app.ax("keys", "role=AXTextField;exact=To", "backspace", "backspace", backend=backends.IN_APP)
    t.wait("only the east recipient remains", lambda: sum(n["role"] == "AXPopUpButton" and NAME in
           n.get("description", "") for n in app.tree(25)) == 1, 10)
    capture(app, "one-recipient-after-removal")
    app.select("role=AXCell;label=Garden")
    steps.wait_open(t, app, "Garden")
    app.resize(472, 640)
    directory.waiting.clear()
    directory.release.clear()
    app.ax("keys", COMPOSER, "text:@robin", backend=backends.IN_APP)
    try:
        app.wait_for("the local matches", 15, role="AXCell", label=local[0])
    except Exception:
        capture(app, "mention-local-diagnostic")
        raise
    t.wait("the directory is waiting", directory.waiting.is_set, 12)
    # The first Down activates the default row. Each subsequent Down advances one person.
    app.ax("keys", COMPOSER, *(["down"] * len(local)), backend=backends.IN_APP)

    def last_local():
        return app.find(role="AXCell", label=local[-1])

    last = t.wait("the last local candidate", last_local, 12)
    app.hover(f"role=AXCell;label={local[-1]}")
    capture(app, "mention-before-append", window_of=f"role=AXCell;label={local[-1]}")
    directory.release.set()
    app.wait_for("the east candidate arrived", 15, role="AXCell", label=IDS[0])
    current = last_local()
    t.check(current and current.get("frame") == last.get("frame") and last.get("frame") is not None,
            f"the local row kept its frame {last.get('frame')} after directory delivery: {current}")
    capture(app, "mention-after-append", window_of=f"role=AXCell;label={local[-1]}")
    app.ax("keys", COMPOSER, "down", "down", backend=backends.IN_APP)
    capture(app, "mention-equal-names", window_of=f"role=AXCell;label={IDS[-1]}")
    app.ax("keys", COMPOSER, "tab", backend=backends.IN_APP)
    capture(app, "mention-west-picked")
    press_send(t, app)
    event = wait_sent(t, person, alice.user_id, "m.room.message", "the chosen federated mention",
                      lambda e: NAME in e["content"].get("body", ""))
    t.check(event["content"]["m.mentions"]["user_ids"] == [IDS[-1]], "the western account was tagged")
