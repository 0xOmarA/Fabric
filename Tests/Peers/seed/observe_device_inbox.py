"""Watches a Synapse's SQLite database (``homeserver.db``) for the to-device messages one user's device sends, as the
large-room send measurement needs: every 50 ms it reads the rows of ``device_inbox`` newer than the last it saw and
writes one JSON line per message from ``--sender`` (an encrypted message, the room key, or ``m.room_key.withheld`` with
its code) with the wall time it was first seen; and one line per room event ``--sender`` sends, with the time Synapse
received it (``events.received_ts``), until ``--stop`` exists. The database is opened read-only.

    python observe_device_inbox.py --database homeserver.db --sender @main:synapse.test --out inbox.jsonl --stop stop
"""

import argparse
import json
import os
import sqlite3
import sys
import time


def observe(arguments):
    connection = sqlite3.connect(f"file:{arguments.database}?mode=ro", uri=True, timeout=5)
    last = connection.execute("SELECT COALESCE(MAX(stream_id), 0) FROM device_inbox").fetchone()[0]
    last_event = connection.execute("SELECT COALESCE(MAX(stream_ordering), 0) FROM events").fetchone()[0]
    with open(arguments.out, "w", encoding="utf-8") as out:
        out.write(json.dumps({"ready": time.time(), "from_stream": last}) + "\n")
        out.flush()
        while not os.path.exists(arguments.stop):
            try:
                rows = connection.execute(
                    "SELECT stream_id, user_id, device_id, message_json FROM device_inbox WHERE stream_id > ? ORDER BY stream_id",
                    (last,)).fetchall()
            except sqlite3.OperationalError:
                time.sleep(0.05)
                continue
            try:
                events = connection.execute(
                    "SELECT stream_ordering, event_id, type, received_ts FROM events WHERE stream_ordering > ? AND sender = ? "
                    "ORDER BY stream_ordering", (last_event, arguments.sender)).fetchall()
            except sqlite3.OperationalError:
                events = []
            seen = time.time()
            for stream_ordering, event_id, event_type, received_ts in events:
                last_event = max(last_event, stream_ordering)
                out.write(json.dumps({"t": seen, "event": event_id, "type": event_type, "received": received_ts / 1000.0}) + "\n")
            for stream_id, user_id, device_id, message_json in rows:
                last = max(last, stream_id)
                message = json.loads(message_json)
                if message.get("sender") != arguments.sender:
                    continue
                content = message.get("content", {})
                out.write(json.dumps({"t": seen, "user": user_id, "device": device_id, "type": message.get("type"),
                                      "code": content.get("code"), "session": content.get("session_id") or (content.get("body") or {}).get("session_id"),
                                      "action": content.get("action"), "request": content.get("request_id")}) + "\n")
            out.flush()
            time.sleep(0.05)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--database", required=True)
    parser.add_argument("--sender", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--stop", required=True)
    observe(parser.parse_args())
    sys.stderr.write("observe: stopped\n")


if __name__ == "__main__":
    main()
