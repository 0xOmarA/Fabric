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

Memory guard: every second it reads the memory footprint of each process of the test process's group (the testing
helper, the bundle, anything they start) and stops the group at once when one passes FABRIC_TEST_MEMORY_LIMIT_GB
(default 8; the largest test process doing normal work on 2026-11-17 was about 1 GB, and a deliberate mistake that
night grew one to 51 GB on this 48 GB Mac in two and a half minutes at no processor time, unseen by the stall bound).
VERDICT then reads `memory`, `test process ended by the memory guard at <N> GB (resident <R> GB) while <tests> ran`
and the tests started and not ended. The footprint is the kernel's `phys_footprint` from `proc_pid_rusage` (libproc),
the figure top's MEM column and Activity Monitor show: it counts the process's dirty memory whether resident,
compressed or swapped out, where `ps`'s resident size counts only the resident part, so a process whose pages the
compressor holds is seen at its real size. The call reads the kernel's accounting of a process of the same user; it
does not attach to the process or read its memory.

COMMAND's session is not the caller's, so a stop sent to the caller's process group (the machine limiter cancelling or
timing out a job) does not reach it by itself. A SIGTERM, SIGINT or SIGHUP to this script goes on to COMMAND's whole
session, SIGKILL follows after FABRIC_STALL_STOP_GRACE_SECONDS (10) if anything of it is left, and the script exits
128 + the signal only once COMMAND has ended. On 2026-11-15 a cancelled run's test process went on alone after its
runner had deleted its temporary folder: every store it held failed, and it aborted with a crash report; on 2026-11-17
a 51 GB test process outlived its job's cancel.
"""
import ctypes
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time

VERDICT_LINE = re.compile(r"test process stall: (busy|parked|starved|slow): ")
RUNNING_LINE = re.compile(r"test process stall: \d+ tests? started and not ended: ")
LOCATION_SUFFIX = re.compile(r"/[^/]+:\d+:\d+$")
GB = 1 << 30
try:
    LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
except OSError:
    LIBPROC = None


def group_footprints(group):
    """(pid, footprint bytes, resident bytes) of each process of process group `group`, from proc_pid_rusage."""
    if LIBPROC is None:
        return []
    pids = (ctypes.c_int * 4096)()
    size = LIBPROC.proc_listpids(2, group, pids, ctypes.sizeof(pids))  # PROC_PGRP_ONLY
    found = []
    for i in range(max(0, size) // ctypes.sizeof(ctypes.c_int)):
        if pids[i] <= 0:
            continue
        info = ctypes.create_string_buffer(256)
        if LIBPROC.proc_pid_rusage(pids[i], 0, info) != 0:  # RUSAGE_INFO_V0
            continue
        # rusage_info_v0: 16-byte uuid, then user and system time, idle and interrupt wakeups, pageins, wired size,
        # resident size, phys_footprint, ... (sys/resource.h), each 64 bits.
        resident = int.from_bytes(info.raw[16 + 6 * 8:16 + 7 * 8], "little")
        footprint = int.from_bytes(info.raw[16 + 7 * 8:16 + 8 * 8], "little")
        found.append((pids[i], footprint, resident))
    return found


def main():
    stream, console, verdict_path = sys.argv[1:4]
    command = sys.argv[sys.argv.index("--") + 1:]
    bound = int(os.environ.get("FABRIC_TARGET_STALL_SECONDS", "300") or 300)
    limit = float(os.environ.get("FABRIC_TEST_MEMORY_LIMIT_GB", "8") or 8) * GB
    running = {}  # function tests started and not ended, by ID, from the event stream
    partial = b""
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
    stopped = memory = False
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
            # Whole lines only: a line the test process is still writing is kept for the next read.
            lines = (partial + chunk).split(b"\n")
            partial = lines.pop()
            for line in lines:
                if b'"testStarted"' in line or b'"testEnded"' in line:
                    try:
                        payload = json.loads(line)["payload"]
                    except (ValueError, KeyError, TypeError):
                        continue
                    test = payload.get("testID")
                    if isinstance(test, str):
                        if payload.get("kind") == "testStarted":
                            running[test] = running.get(test, 0) + 1
                        elif payload.get("kind") == "testEnded" and running.get(test):
                            running[test] -= 1
        except OSError:
            count = 0
        largest = max(group_footprints(process.pid), key=lambda row: row[1], default=None)
        if largest and largest[1] >= limit:
            names = sorted({LOCATION_SUFFIX.sub("", test) for test, open_count in running.items() if open_count > 0})
            found["verdict"] = "memory"
            found["verdict_line"] = (f"test process ended by the memory guard at {largest[1] / GB:.1f} GB (resident "
                                     f"{largest[2] / GB:.1f} GB) while {', '.join(names) or 'no test'} ran")
            found["running_line"] = (f"test process stall: {len(names)} tests started and not ended: {', '.join(names)}"
                                     if names else "")
            stopped, memory = True, True
            break
        if count:
            ended += count
            last_progress = time.monotonic()
        elif time.monotonic() - last_progress >= bound:
            stopped = True
            break
    if stopped:
        # A process outgrowing its memory is not asked twice: each second at 51 GB in 150 s is another third of a GB.
        for sent in ((signal.SIGKILL,) if memory else (signal.SIGTERM, signal.SIGKILL)):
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
        if memory:
            print(f"stall-stop: {found['verdict_line']}", file=sys.stderr, flush=True)
        with open(verdict_path, "w") as out:
            out.write(f"{found['verdict'] or 'none'}\n{found['verdict_line']}\n{found['running_line']}\n")
        return 124
    reader.join(timeout=5 if asked else None)
    status = process.wait()
    return 128 + asked[0][0] if asked else status


if __name__ == "__main__":
    sys.exit(main())
