"""Reconcile an already posted encrypted notification after the user's privacy choice changes."""
import json
import threading
from types import SimpleNamespace

import kit
import notify
import steps
from rows_activity_inbox import capture
from rows_d8 import Proxy


@kit.row("UX69", "A late room key cannot reveal a sender or message after the user hides previews", notifications=True, unlocked=True)
def private_after_decryption(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("greenhousekeeper")
    held, release = [], threading.Event()
    class DeferredKey(Proxy):
        def rewrite(self, method, bare, data):
            if bare.endswith("/sync"):
                root = json.loads(data)
                with self.lock:
                    events = root.setdefault("to_device", {}).setdefault("events", [])
                    if release.is_set():
                        events[:0] = held
                        held.clear()
                    else:
                        waiting = [e for e in events if e.get("type") == "m.room.encrypted" and e.get("sender") == bob.user_id]
                        held.extend(waiting)
                        events[:] = [e for e in events if e not in waiting]
                data = json.dumps(root).encode()
            return super().rewrite(method, bare, data)
    proxy = DeferredKey(t, server.port, t.instance.port_base + 7)
    app = t.launch(agent=False, attention="idle")
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    device = t.wait("Fabric's Matrix device", lambda: next((d["device_id"] for d in alice.devices() if d["device_id"] != alice.device_id), None), 15)
    t.wait("Fabric publishes its encryption keys", lambda: steps.keys_uploaded(alice, device), 20)
    peer = notify.NioPeer(t, bob)
    title, text = "Private orchard schedule", "Plant the green asparagus before Thursday"
    room = peer.create_room(title, invite=[alice.user_id], direct=True)
    alice.join(room)
    steps.wait_listed(t, app, title)
    known = {n["identifier"] for n in t.delivered()}
    peer.send_text(room, text)
    t.wait("the server withholds the sender's room key", lambda: bool(held), 18)
    placeholder = t.wait("the pending ciphertext posts a notification", lambda: next((n for n in t.delivered() if n["identifier"] not in known), None), 50)
    app.menu("Fabric/Settings…")
    steps.select_settings_row(t, app, "Notifications")
    app.press("role=AXRadioButton;label=No details")
    t.wait("No details is visibly selected", lambda: str((app.find(role="AXRadioButton", label="No details") or {}).get("value", "")).lower() in ("1", "on", "true"), 8)
    capture(app, "privacy-hidden-before-key")
    release.set()
    bob.send_text(room, "Room update")
    t.wait("Fabric takes the delayed to-device key", lambda: not held, 35)
    def private_replacement():
        for entry in t.delivered():
            if entry["identifier"] != placeholder["identifier"]: continue
            words = " ".join(str(entry.get(k, "")) for k in ("title", "subtitle", "body"))
            if entry != placeholder and all(w.casefold() not in words.casefold() for w in (title, text, "greenhousekeeper")):
                return words
    redacted = t.wait("the same delivered notification loses its identifying contents", private_replacement, 35)
    t.note("Notification Center after decryption: " + redacted)
    app.press("role=AXButton;exact=Close")
    app.select("role=AXCell;label=" + title)
    app.wait_for("the actual message decrypted on this Mac", 25, role="AXCell", label=text)
    capture(app, "privacy-decrypted-source")

