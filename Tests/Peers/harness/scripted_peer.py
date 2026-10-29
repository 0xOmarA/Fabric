"""A JSON-lines counterpart that prints exactly what the test tells it to (ES 1.13.2), for the harness's own tests.

Usage: python scripted_peer.py

Reads one command per line on standard input, ``{"id": N, "cmd": "...", "args": {...}}``, and exits at the end of
its input (the harness's lifeline). It never acts on its own and has no timers, so every line it prints is the
answer to a command the test sent:

- ``echo``: answers ``{"id": N, "ok": true, "result": <args>}``.
- ``emit``: prints every string of ``args.lines`` verbatim as its own line (events, answers to other ids, noise),
  then answers ``{"emitted": <count>}``.
- ``exit``: writes ``args.stderr`` to standard error and exits with ``args.status`` without answering.
- ``silent``: prints nothing.
- ``hold_lock``: takes an exclusive ``flock`` on the file ``args.path`` (creating it), keeps it until the peer exits,
  and answers once it holds it, as the app host holds ``app.lock``.
- ``lock_at_end``: answers at once; at the end of its input the peer then waits for an exclusive ``flock`` on
  ``args.path`` before it exits, as an agent host standing by on ``app.lock`` quits only once the app has.
- anything else: answers ``ok: false`` with kind ``unknown_command``.
"""

import fcntl
import json
import os
import sys


def answer(identifier, result):
    """Prints the successful answer to command ``identifier``."""
    print(json.dumps({"id": identifier, "ok": True, "result": result}), flush=True)


def lock(path):
    """Waits for an exclusive ``flock`` on ``path`` and returns its descriptor, which holds the lock until exit."""
    descriptor = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.flock(descriptor, fcntl.LOCK_EX)
    return descriptor


def main():
    """Serves commands until standard input ends, then takes the lock a ``lock_at_end`` named, if any."""
    held = []
    at_end = None
    for line in sys.stdin:
        command = json.loads(line)
        identifier = command["id"]
        name = command["cmd"]
        arguments = command.get("args", {})
        if name == "echo":
            answer(identifier, arguments)
        elif name == "emit":
            for emitted in arguments["lines"]:
                print(emitted, flush=True)
            answer(identifier, {"emitted": len(arguments["lines"])})
        elif name == "exit":
            sys.stderr.write(arguments.get("stderr", "") + "\n")
            sys.stderr.flush()
            sys.exit(arguments["status"])
        elif name == "silent":
            continue
        elif name == "hold_lock":
            held.append(lock(arguments["path"]))
            answer(identifier, {"held": arguments["path"]})
        elif name == "lock_at_end":
            at_end = arguments["path"]
            answer(identifier, {"at_end": at_end})
        else:
            error = {"kind": "unknown_command", "message": name}
            print(json.dumps({"id": identifier, "ok": False, "error": error}), flush=True)
    if at_end is not None:
        held.append(lock(at_end))


if __name__ == "__main__":
    main()
