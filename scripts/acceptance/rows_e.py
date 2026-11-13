"""E. Notifications. These rows run on the identity that holds notification permission, one run at a time."""

from __future__ import annotations

import secrets
import time
from datetime import datetime

import steps
from kit import NOTIFYING, Row, row


@row("E2", "App closed: the agent posts within seconds", notifications=True, unlocked=True)
def e2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    room = bob.create_room(f"Notify room {secrets.token_hex(2)}", invite=[alice.user_id])
    alice.join(room)
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    account = t.wait("the account's store", t.stores, 15)[0].parent.name
    took = app.quit(timeout=120)
    agent = t.wait("the agent launchd runs to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 60)
    t.note(f"the app quit {took:.1f} s after its Quit menu item; the agent (pid {agent}) holds the account store")
    watch = t.watch_log(f'process == "usernoted" AND eventMessage BEGINSWITH "Delivering <NotificationRecord app:\\"{NOTIFYING}\\""')
    text = f"while you were away {secrets.token_hex(3)}"
    sent = time.time()
    bob.send_text(room, text)
    ours = f'req:"fab1.{account}.'
    entry = t.wait("the system to deliver a message notification of this account",
                   lambda: watch.matching(lambda e: ours in e["eventMessage"] and 'category:"message"' in e["eventMessage"]),
                   15)[0]
    delay = datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z").timestamp() - sent
    t.check(delay < 5, f"Notification Center delivered a message notification of account {account[:8]}… "
                       f"{delay:.2f} s after bob's message, with the app closed (usernoted: "
                       f"{entry['eventMessage'][:150]}…)")
