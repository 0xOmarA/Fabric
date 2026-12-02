"""Reading and keyboard selection while a real homeserver is completing media requests."""
import json
import threading
import time
import urllib.parse
from types import SimpleNamespace

import backends
import kit
import rows_c2 as media
import steps
from rows_activity_inbox import capture
from rows_b40 import drawn_rows
from rows_d8 import Proxy
from rows_polish_navigation import offset, scroll_area, visible


class MediaGate(Proxy):
    def __init__(self, t, server):
        self.gates = {}
        super().__init__(t, server.port, t.instance.port_base + 7)

    def handle(self, handler):
        bare = urllib.parse.unquote(handler.path.split("?")[0])
        identifier = bare.rsplit("/", 1)[-1]
        gate = self.gates.get(identifier) if "/media/" in bare else None
        if gate and handler.command == "GET":
            gate[0].set()
            gate[1].wait(90)
        super().handle(handler)
        if gate and handler.command == "GET": gate[2].set()

    def rewrite(self, method, bare, data):
        if bare.endswith("/sync"):
            root = json.loads(data)
            for room in root.get("rooms", {}).get("join", {}).values():
                for event in room.get("timeline", {}).get("events", []):
                    if str(event.get("content", {}).get("body", "")).startswith("Archived bed "):
                        event["origin_server_ts"] -= 24 * 60 * 60 * 1000
            data = json.dumps(root).encode()
        return super().rewrite(method, bare, data)

    def stop(self):
        for _, release, _ in self.gates.values(): release.set()
        super().stop()


def media_room(t, choose=False):
    server = t.server()
    gate = MediaGate(t, server)
    alice, sam = server.register("alice"), server.register("sam")
    app = t.launch(agent=False, attention="attended", extra_env=t.choose_files() if choose else None)
    steps.sign_in(t, app, SimpleNamespace(url=gate.url), alice)
    room = steps.open_room(t, app, alice, sam, "Photo journal")
    app.resize(980, 680)
    return app, gate, sam, room


def share(peer, room, gate, name, *, wait=False, dimensions=True, image=True, size=(72, 56)):
    data = media.png(*size) if image else ("Orchard journal: " + name).encode()
    mime = "image/png" if image else "text/plain"
    uri = media.upload(peer, data, mime, name)
    events = tuple(threading.Event() for _ in range(3))
    if wait: gate.gates[uri.rsplit("/", 1)[-1]] = events
    info = {"mimetype": mime, "size": len(data)}
    if image and dimensions: info.update(w=size[0], h=size[1])
    event = media.send_media(peer, room, "m.image" if image else "m.file", name, uri, info)
    return event, events


@kit.row("UX70", "Late image decodes above a reader preserve the same message baseline", unlocked=True)
def image_reading_line(t):
    app, proxy, sam, room = media_room(t)
    for i in range(12): sam.send_text(room, f"Morning inspection {i+1}")
    gates, images = [], []
    for i, size in enumerate(((72, 56), (200, 90), (70, 160))):
        event, g = share(sam, room, proxy, f"Greenhouse {i+1}.png", wait=True, dimensions=i != 1, size=size)
        gates.append(g)
        images.append(event)
        t.wait("Fabric requests the image before its bytes arrive", g[0].is_set, 15)
    notes = [sam.send_text(room, f"Afternoon inspection {i+1}") for i in range(32)]
    area = scroll_area(app)
    t.wait("the latest entry arrives", lambda: any("Afternoon inspection 32" in kit.name_of(n) for n in app.tree(38)), 18)
    app.ax("keys", "role=AXTable;label=Messages", "cmd+down", backend=backends.IN_APP)
    def halfway():
        row = next((r for r in drawn_rows(app) if r.get("event") in notes[9:21] and r.get("shown") and 30 < offset(r) < 210), None)
        if row: return row
        app.scroll(area, by=-65)
    mark = t.wait("the middle of the afternoon entries", halfway, 20)
    event, y = mark["event"], offset(mark)
    capture(app, "image-reader-before")
    for i in (2, 0, 1):
        gates[i][1].set()
        t.wait(f"image {i+1} completes its request", gates[i][2].is_set, 15)
        time.sleep(0.3)
        actual = visible(app, event)
        t.check(actual and abs(offset(actual)-y) <= 1, f"image {i+1}: the same event remains at {offset(actual) if actual else None} pt (started at {y} pt)")
    capture(app, "image-reader-after")
    def pictures():
        rows = [r for r in drawn_rows(app) if r.get("shown") and r.get("event") in images]
        if rows: return rows
        app.scroll(area, by=-65)
    t.wait("the decoded photos are visible in their timeline rows", pictures, 15)
    capture(app, "image-reader-decoded")


