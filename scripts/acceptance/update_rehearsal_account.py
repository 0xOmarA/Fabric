"""Account continuity evidence for the software update rehearsal.

Every GUI action uses the test copy’s in-app driver. The server, socket, and
database roots belong to this rehearsal.
"""
import socket
import sqlite3
import subprocess

import backends
import kit
import steps

ROOM = "Update rehearsal"
QUEUED = "rehearsal pending send"
DRAFT = "rehearsal unsent draft"


class AccountRehearsal:
    driver = backends.IN_APP
    driver_check = None
    comparison = None
    id = "software-updates"

    def __init__(self, root, driver, tuwunel):
        self.root = root
        self.data = root / "Data"
        self.socket = self.data / "ui.sock"
        self.in_app_steps = []
        kit.AXDRIVE = driver
        kit.TUWUNEL = tuwunel
        self.server = None

    @staticmethod
    def note(message):
        print(message, flush=True)

    def wait(self, what, predicate, timeout):
        return kit.Row.wait(self, what, predicate, timeout)

    def app(self, pid):
        return kit.App(self, pid, socket=self.socket)

    def seed(self, pid):
        with socket.socket() as listen:
            listen.bind(("127.0.0.1", 0))
            port = listen.getsockname()[1]
        self.server = kit.Server(self.root / "Homeserver", port).start()
        self.user = self.server.register("fabric")
        self.peer = self.server.register("peer")
        self.room = self.peer.create_room(ROOM, invite=[self.user.user_id])
        self.user.join(self.room)
        self.peer.send_text(self.room, "before the update")
        app = self.app(pid)
        self.device = steps.sign_in(self, app, self.server, self.user)
        steps.wait_listed(self, app, ROOM)
        app.select(f"role=AXCell;label={ROOM}")
        steps.wait_open(self, app, ROOM)
        steps.wait_transcript_shows(self, app, ROOM, "before the update")
        assert not app.find(role="AXButton", label="railUpdate")
        self.server.stop()
        app.set(f"role=AXTextArea;label=Message {ROOM}", QUEUED)
        app.press("role=AXButton;exact=Send")
        self.txn = self.wait("the offline send persisted in A’s outbox", self.pending_transaction, 20)
        self.store = self.wait("the original account store", self.account_store, 10)
        self.store_id = self.store.stat().st_ino
        app.set(f"role=AXTextArea;label=Message {ROOM}", DRAFT)
        self.note("A account, offline send, and unsent draft are ready")

    def account_store(self):
        stores = list((self.data / "accounts").glob("*/store.sqlite"))
        if len(stores) == 1:
            return stores[0]

    def pending_transaction(self):
        if store := self.account_store():
            try:
                with sqlite3.connect(store.as_uri() + "?mode=ro", uri=True) as conn:
                    row = conn.execute("SELECT txn_id FROM outgoing WHERE event_nid IS NULL").fetchone()
                    return row[0] if row else None
            except sqlite3.OperationalError:
                return None

    def close_seed_app(self, pid):
        app = self.app(pid)
        reply = app.ax("quit-event", "logout", backend=backends.IN_APP)
        assert reply.stdout.strip() == "sending logout"
        self.wait("the setup GUI has quit", lambda: not kit.alive(pid), 30)
        with sqlite3.connect((self.data / "ui.sqlite").as_uri() + "?mode=ro", uri=True) as conn:
            draft = conn.execute("SELECT length(document) FROM draft WHERE room_id = ? AND thread = 'main'", (self.room,)).fetchone()
        assert draft and draft[0] > 0
        assert self.pending_transaction() == self.txn

    def install_from_rail(self, pid):
        app = self.app(pid)

        def capture(name):
            picture = app.in_app_picture(name, name, window_of=f"role=AXTextArea;label=Message {ROOM}")
            subprocess.run(["/usr/bin/sips", "-s", "format", "png", picture["path"], "--out",
                            self.root / (name + ".png")], check=True, stdout=subprocess.DEVNULL)

        button = app.wait_for("the update button above Create", 20, role="AXButton", label="railUpdate")
        assert button["enabled"]
        capture("update-available")
        app.press(f"path={button['path']}")
        progress = app.wait_for("download progress in the rail", 20, role="AXButton", label="Downloading Fabric")
        assert not progress["enabled"]
        capture("update-downloading")
        download = self.data / "Software Updates" / "Download" / "installer.dmg"
        total = (self.root / "Candidate.dmg").stat().st_size
        for percent in (45, 80):
            self.wait("download advances", lambda: download.stat().st_size >= total * percent / 100, 20)
            later = app.wait_for("updated download progress", 5, role="AXButton", label="Downloading Fabric")
            assert not later["enabled"] and kit.name_of(later) != kit.name_of(progress)
            progress = later
            capture(f"update-{percent}")
        self.note("A requested a one-time update from the rail and showed progress.")

    def install_from_preferences(self, pid):
        app = self.app(pid)
        app.menu("Fabric/Settings…")
        pane = app.wait_for("the Software Updates pane", 20, role="AXCell", exact="Software Updates")
        app.press(f"path={pane['path']}")
        app.wait_for("the offered update", 20, role="AXButton", exact="Download and Install…")
        app.press("role=AXButton;exact=Download and Install…")
        app.wait_for("the install confirmation", 15, role="AXButton", exact="Install")
        app.press("role=AXButton;exact=Install")
        self.note("A requested a manual update from the open Software Updates pane.")

    def check_draft(self, pid):
        app = self.app(pid)
        steps.wait_listed(self, app, ROOM)
        composer = lambda: app.find(role="AXTextArea", label=f"Message {ROOM}")
        if not composer():
            app.select(f"role=AXCell;label={ROOM}")
        self.wait("B restores the composer draft", lambda: (composer() or {}).get("value") == DRAFT, 25)
        assert not app.find(role="AXButton", label="railUpdate")
        self.note("B restored the exact composer draft")
        picture = app.in_app_picture("restored-draft", "the updated app and its restored draft",
                                     window_of=f"role=AXTextArea;label=Message {ROOM}")
        subprocess.run(["/usr/bin/sips", "-s", "format", "png", picture["path"], "--out",
                        self.root / "restored-draft.png"], check=True, stdout=subprocess.DEVNULL)

    def check_delivery(self):
        assert self.pending_transaction() == self.txn, "B lost the offline outbox transaction"
        assert self.account_store().stat().st_ino == self.store_id, "B replaced the account store"
        self.server.start()

        def deliveries():
            return [message for message in self.peer.texts(self.room) if message["body"] == QUEUED]

        self.wait("the pending message reaches the same room", deliveries, 50)
        self.wait("the pending transaction clears", lambda: self.pending_transaction() is None, 35)
        rows = deliveries()
        assert len(rows) == 1 and rows[0]["sender"] == self.user.user_id
        devices = [device["device_id"] for device in self.user.devices()]
        assert self.device in devices and len(devices) == 2, "B opened a new Matrix device"
        self.note("B kept the same account store, Matrix device, and outbox transaction. The server received the queued message once.")

    def stop(self):
        if self.server is not None:
            self.server.stop()
