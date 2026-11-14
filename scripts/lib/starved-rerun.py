"""The two steps of scripts/test.sh's one rerun of a call whose test process starved.

Usage: starved-rerun.py filters STREAM
       starved-rerun.py mark HANG VERDICT RERUN
       starved-rerun.py idle SECONDS

`filters` prints one `--filter` pattern a line for every function test the call's event stream STREAM discovered and
did not end (started and cut off, or never started because the process was stopped): the test's ID without its source
location, as a regular expression that matches it alone. It prints nothing when every test ended or was skipped.

`mark` records in the watchdog's file HANG (JSON) that the call starved: `starved` holds the verdict line of the stall
watch's file VERDICT (FabricTestScratchTesting `StallWatch.verdictRecord`: the word, the verdict line, the line of tests
not ended and their IDs) and RERUN, the label of the call that ran the unfinished tests again, or null when there is
none (the rerun itself starved: one rerun, whose verdict is final). scripts/test-report.py reads it: a starved call
that ran again is judged by its rerun, not as a hang.

`idle` prints the share of the machine's processor time that was idle over the next SECONDS, in percent to one
decimal, from the host's processor tick counters (`host_statistics`, `HOST_CPU_LOAD_INFO`: user, system, idle and nice
ticks of every processor, read before and after). The load average is no measure of free processors on this Mac:
it counts the background tier's runnable threads, which never compete (2026-11-13: about 60 of them at scheduler
priority 4 with the load always above the 16 processors).
"""
import ctypes
import json
import os
import re
import sys
import tempfile
import time

# A function test's ID ends with its source location (`File.swift:line:column`).
LOCATION_SUFFIX = re.compile(r"/[^/]+:\d+:\d+$")


def unfinished(stream_path):
    """The IDs, without source locations, of the function tests the stream discovered and did not end or skip, sorted."""
    functions, suites, ended, skipped, started = set(), set(), set(), set(), set()
    try:
        lines = open(stream_path, encoding="utf-8", errors="replace").readlines()
    except OSError:
        return []
    for line in lines:
        try:
            record = json.loads(line)
            payload = record["payload"]
        except (ValueError, KeyError, TypeError):
            continue  # The last line of a process that was cut off may be partial.
        if record.get("kind") == "test":
            if isinstance(payload.get("id"), str):
                (functions if payload.get("kind") == "function" else suites).add(payload["id"])
            continue
        kind, test = payload.get("kind"), payload.get("testID")
        if not isinstance(test, str):
            continue
        if kind == "testStarted":
            started.add(test)
        elif kind == "testEnded":
            ended.add(test)
        elif kind == "testSkipped":
            skipped.add(test)
    # A suite starts and ends too; only function tests run again.
    return sorted({LOCATION_SUFFIX.sub("", test) for test in (functions | started) - suites - ended - skipped})


def mark(hang_path, verdict_path, rerun):
    """Adds `starved` to the watchdog's file, written through a temporary file so no reader sees half of it."""
    with open(hang_path, encoding="utf-8") as listing:
        stop = json.load(listing)
    try:
        verdict = open(verdict_path, encoding="utf-8", errors="replace").read().split("\n")
    except OSError:
        verdict = []
    stop["starved"] = {"verdict": verdict[1] if len(verdict) > 1 else "", "rerun": rerun or None}
    folder = os.path.dirname(os.path.abspath(hang_path))
    descriptor, temporary = tempfile.mkstemp(dir=folder, prefix=".hang-")
    with os.fdopen(descriptor, "w", encoding="utf-8") as out:
        json.dump(stop, out)
    os.replace(temporary, hang_path)


def processor_ticks():
    """The machine's processor ticks so far: user, system, idle and nice, summed over its processors."""
    system = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    system.mach_host_self.restype = ctypes.c_uint32
    system.host_statistics.argtypes = [ctypes.c_uint32, ctypes.c_int, ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(ctypes.c_uint32)]
    ticks, count = (ctypes.c_uint32 * 4)(), ctypes.c_uint32(4)
    status = system.host_statistics(system.mach_host_self(), 3, ticks, ctypes.byref(count))  # HOST_CPU_LOAD_INFO
    if status != 0:
        raise OSError(f"host_statistics returned {status}")
    return list(ticks)


def idle_share(seconds):
    """The idle share of the machine's processor time over the next `seconds`, in percent."""
    before = processor_ticks()
    time.sleep(seconds)
    after = processor_ticks()
    spent = [(late - early) % 2**32 for early, late in zip(before, after)]
    return 100.0 * spent[2] / sum(spent) if sum(spent) else 0.0


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "filters":
        for test in unfinished(sys.argv[2]):
            print(re.escape(test))
        return 0
    if len(sys.argv) == 5 and sys.argv[1] == "mark":
        mark(sys.argv[2], sys.argv[3], sys.argv[4])
        return 0
    if len(sys.argv) == 3 and sys.argv[1] == "idle":
        print(f"{idle_share(float(sys.argv[2])):.1f}")
        return 0
    print(__doc__.strip().split("\n\n")[1], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
