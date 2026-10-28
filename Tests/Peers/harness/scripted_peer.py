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
- anything else: answers ``ok: false`` with kind ``unknown_command``.
"""

import json
import sys


def answer(identifier, result):
    """Prints the successful answer to command ``identifier``."""
    print(json.dumps({"id": identifier, "ok": True, "result": result}), flush=True)


def main():
    """Serves commands until standard input ends."""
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
        else:
            error = {"kind": "unknown_command", "message": name}
            print(json.dumps({"id": identifier, "ok": False, "error": error}), flush=True)


if __name__ == "__main__":
    main()
