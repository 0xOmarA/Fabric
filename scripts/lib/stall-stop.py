"""Runs one test process and stops it when it stalls, for scripts/test-target.sh.

Usage: stall-stop.py STREAM CONSOLE VERDICT -- COMMAND...

Runs COMMAND in a session of its own, writes everything it prints to standard output and to CONSOLE, and follows its
event stream STREAM. The test process's own stall watch (FabricTestScratchTesting `StallWatch`, after
FABRIC_STALL_STACK_SECONDS without a test ending) prints every thread's stack and its verdict, a line
`test process stall: busy|parked|starved|slow: ...`, then `test process stall: N tests started and not ended: ...`.
On that verdict, or when no test ended for FABRIC_TARGET_STALL_SECONDS (default 300, scripts/test.sh's watchdog
interval: a process without the stall watch, or one too stuck to print it), it stops the whole session (SIGTERM, then
SIGKILL after 10 s) and writes VERDICT: the verdict's word (`none` when the bound ran out without one), the verdict
line and the tests-not-ended line, one per line. Exits with COMMAND's status, or 124 when it stopped the process.

COMMAND's session is not the caller's, so a stop sent to the caller's process group (the machine limiter cancelling or
timing out a job) does not reach it by itself. A SIGTERM, SIGINT or SIGHUP to this script goes on to COMMAND's whole
session, SIGKILL follows after FABRIC_STALL_STOP_GRACE_SECONDS (10) if anything of it is left, and the script exits
128 + the signal only once COMMAND has ended. On 2026-11-15 a cancelled run's test process went on alone after its
runner had deleted its temporary folder: every store it held failed, and it aborted with a crash report.
"""
import os
import re
import signal
import subprocess
import sys
import threading
import time

VERDICT_LINE = re.compile(r"test process stall: (busy|parked|starved|slow): ")
RUNNING_LINE = re.compile(r"test process stall: \d+ tests? started and not ended: ")


def main():
    stream, console, verdict_path = sys.argv[1:4]
    command = sys.argv[sys.argv.index("--") + 1:]
    bound = int(os.environ.get("FABRIC_TARGET_STALL_SECONDS", "300") or 300)
    grace = float(os.environ.get("FABRIC_STALL_STOP_GRACE_SECONDS", "10") or 10)
    asked = []
    started = []

    def pass_on(number, _frame=None):
        if not asked:
            asked.append((number, time.monotonic()))
        for child in started:
            try:
                os.killpg(child.pid, number)
            except ProcessLookupError:
                pass

    # The handlers come first, so a stop that arrives while COMMAND starts is held and passed on once it runs.
    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(number, pass_on)
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    started.append(process)
    if asked:
        pass_on(asked[0][0])
    found = {"verdict": None, "verdict_line": "", "running_line": ""}
    done = threading.Event()

    def copy():
        with open(console, "wb") as out:
            for raw in iter(process.stdout.readline, b""):
                sys.stdout.buffer.write(raw)
                sys.stdout.buffer.flush()
                out.write(raw)
                out.flush()
                line = raw.decode("utf-8", "replace").rstrip("\n")
                match = VERDICT_LINE.search(line)
                if match and found["verdict"] is None:
                    found["verdict"], found["verdict_line"] = match.group(1), line[match.start():]
                elif RUNNING_LINE.search(line) and found["verdict"] is not None and not found["running_line"]:
                    found["running_line"] = line[RUNNING_LINE.search(line).start():]
                    done.set()
        done.set()

    reader = threading.Thread(target=copy, daemon=True)
    reader.start()
    ended, last_progress, offset = 0, time.monotonic(), 0
    stopped = False
    while process.poll() is None:
        done.wait(1)
        if asked:
            if time.monotonic() - asked[0][1] >= grace:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            continue
        if found["running_line"]:
            stopped = True
            break
        try:
            with open(stream, "rb") as events:
                events.seek(offset)
                chunk = events.read()
            offset += len(chunk)
            count = len(re.findall(rb'"kind"\s*:\s*"test(?:Case)?Ended"', chunk))
        except OSError:
            count = 0
        if count:
            ended += count
            last_progress = time.monotonic()
        elif time.monotonic() - last_progress >= bound:
            stopped = True
            break
    if stopped:
        for sent in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(process.pid, sent)
            except ProcessLookupError:
                break
            try:
                process.wait(timeout=10)
                break
            except subprocess.TimeoutExpired:
                continue
        reader.join(timeout=5)
        with open(verdict_path, "w") as out:
            out.write(f"{found['verdict'] or 'none'}\n{found['verdict_line']}\n{found['running_line']}\n")
        return 124
    reader.join(timeout=5 if asked else None)
    status = process.wait()
    return 128 + asked[0][0] if asked else status


if __name__ == "__main__":
    sys.exit(main())
