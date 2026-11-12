# The platform suite's machine-wide lock, LaunchServices sweep and interface driver (PN 4.2) of scripts/test.sh.
# Sourced by scripts/test.sh, never run; the caller defines `fail` and `runner_sleep` (see scripts/test.sh) and sets
# SCRIPT_DIR, REPO_ROOT, RUN_ROOT, FABRIC_RUN_DIR, FABRIC_PYTHON and HOME before it sources this file.
#
# Every wait on the driver is counted in ticks, never measured: a tick is one `driver_tick`, a pause of a tenth of a
# second (`runner_sleep 0.1`) between two looks at the channel, so a deadline of S seconds is S*10 ticks. Everything
# this file does to the driver's processes goes through five more seams: `driver_launch APP CHANNEL` starts the
# driver (`open`), `driver_alive PID` says whether a pid lives (`kill -0`), `driver_processes` lists the live
# processes whose command line names the channel (`pgrep`) and `driver_signal SIGNAL PID...` signals them (`kill`);
# `driver_keep_awake PID` keeps the display awake while the runner lives (`caffeinate`). The runner's own tests replace
# the six functions with a scripted driver that answers inside `driver_tick`, in the
# file FABRIC_DRIVER_TEST_OVERRIDES names (scripts/test.sh sources it right after this file), so the outcome of every
# exchange and the exact number of ticks it took are fixed by the script, never by how fast a machine runs.

# driver_tick: one tick of every wait on the driver (see above).
driver_tick() {
    runner_sleep 0.1
}

# driver_launch APP CHANNEL: starts the driver bundle APP on CHANNEL through LaunchServices, in the background, with
# the run's settings Fabric's LaunchForwarding passes on (FABRIC_SIGNPOSTS, FABRIC_WINDOW_SCREEN, each when set, in
# name order; LaunchServices passes on no environment), which the driver hands to what it opens.
driver_launch() {
    open -g -n ${FABRIC_SIGNPOSTS:+--env "FABRIC_SIGNPOSTS=$FABRIC_SIGNPOSTS"} \
        ${FABRIC_WINDOW_SCREEN:+--env "FABRIC_WINDOW_SCREEN=$FABRIC_WINDOW_SCREEN"} "$1" --args --channel "$2"
}

# driver_alive PID: whether process PID is alive.
driver_alive() {
    kill -0 "$1" 2>/dev/null
}

# driver_processes: prints, one per line, the pid of every live process whose command line names this run's
# channel: a driver that has not said hello yet, or an earlier one still running.
driver_processes() {
    pgrep -f -- "--channel $DRIVER_CHANNEL"
}

# driver_signal SIGNAL PID...: sends SIGNAL (TERM or KILL) to each PID; nothing without a pid.
driver_signal() {
    local signal="$1"; shift
    [[ $# -gt 0 ]] || return 0
    kill "-$signal" "$@" 2>/dev/null || true
}

# driver_keep_awake PID: keeps the display awake until process PID (the runner) exits, in the background, because a
# locked or sleeping screen fails every interface step and screen capture; caffeinate ends by itself with PID.
driver_keep_awake() {
    /usr/bin/caffeinate -d -i -w "$1" &
}

# The platform suite's interface driver (PN 4.2), reached over the JSON-lines files of its channel folder. A check
# whose driver died starts a replacement on the same folder (Tests/Platform/Support/TestDriver.swift), which says
# hello there too, so the runner always asks the folder which drivers are alive instead of remembering one pid.
DRIVER_CHANNEL=""

# The platform suite's machine-wide state (Tests/Platform/Support/PlatformState.swift): the driver's settings
# journal, PN-M8's record and the run lock, a symbolic link whose target is the pid of the runner that holds it.
# Focus, Login Items and notification settings belong to the Mac, not to a checkout, so none of these may live
# under build/, which every worktree and clone has its own copy of.
PLATFORM_STATE="$HOME/Library/Application Support/Fabric Test Driver"
DRIVER_JOURNAL="$PLATFORM_STATE/settings-journal.jsonl"
PLATFORM_LOCK="$PLATFORM_STATE/platform-run.lock"
PLATFORM_RECORD="$PLATFORM_STATE/platform-facts-PN-M8.json"
PLATFORM_LOCKED=0

# platform_lock: takes the machine-wide run lock for this runner ($$) or refuses the run, naming the live run that
# holds it. A lock whose runner is dead (a crashed or killed run) is moved aside and taken over; the move is checked,
# so a lock another run took in the meantime is put back instead of removed.
platform_lock() {
    local attempt holder aside="$PLATFORM_LOCK.stale-$$"
    mkdir -p "$PLATFORM_STATE" || fail "cannot create $PLATFORM_STATE"
    for attempt in 1 2 3; do
        if ln -s "$$" "$PLATFORM_LOCK" 2>/dev/null; then
            PLATFORM_LOCKED=1
            export FABRIC_PLATFORM_LOCK_HOLDER="$$"
            return 0
        fi
        holder="$(readlink "$PLATFORM_LOCK" 2>/dev/null)" || continue
        if [[ "$holder" =~ ^[0-9]+$ ]] && kill -0 "$holder" 2>/dev/null; then
            fail "another platform run holds $PLATFORM_LOCK (pid $holder: $(ps -o command= -p "$holder" 2>/dev/null))." \
                "The settings it changes belong to the whole Mac, so only one platform run at a time; wait for it to end," \
                "or delete the lock if that process is no platform run"
        fi
        if mv "$PLATFORM_LOCK" "$aside" 2>/dev/null; then
            if [[ "$(readlink "$aside" 2>/dev/null)" == "$holder" ]]; then
                rm -f "$aside"
                echo "test.sh: NOTICE took over the platform run lock of pid $holder, which is no longer running" >&2
            else
                mv -n "$aside" "$PLATFORM_LOCK" 2>/dev/null || rm -f "$aside"
            fi
        fi
    done
    fail "cannot take the platform run lock $PLATFORM_LOCK"
}

# platform_unlock: releases the run lock if this runner holds it; fails, loudly, when the lock no longer names it.
platform_unlock() {
    [[ $PLATFORM_LOCKED -eq 1 ]] || return 0
    PLATFORM_LOCKED=0
    if [[ "$(readlink "$PLATFORM_LOCK" 2>/dev/null)" == "$$" ]]; then
        rm -f "$PLATFORM_LOCK"
        return 0
    fi
    echo "test.sh: FAILURE the platform run lock $PLATFORM_LOCK no longer names this run (pid $$)" >&2
    return 1
}

# The platform suite's scratch bundles (Tests/Platform/Support/ScratchBundle.swift) carry PN's scratch identifier or one
# of its suffixed variants (PN-M8's `.permission`) and are assembled in <run>/platform/. LaunchServices registers each
# copy it sees, and an open by identifier, a notification click or a login item may start any registered copy, so every
# check's teardown unregisters and deletes its bundle, the end of a platform run sweeps whatever of this run is left,
# and the start of one unregisters every copy earlier runs left, before anything is assembled.
LSREGISTER_DEFAULT="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework"
LSREGISTER="${FABRIC_LSREGISTER:-$LSREGISTER_DEFAULT/Versions/A/Support/lsregister}"
SCRATCH_IDENTIFIER="app.fabric.mac.platformtest"

# scratch_registered: prints, one per line, the path of every existing bundle LaunchServices has registered under the
# scratch identifier or one of its suffixed variants. A registered path that no longer exists has nothing to launch.
scratch_registered() {
    local registered
    "$LSREGISTER" -dump 2>/dev/null | awk -v id="$SCRATCH_IDENTIFIER" '
        /^-+$/ { path = "" }
        /^path:/ { path = $0; sub(/^path:[[:space:]]+/, "", path); sub(/ \(0x[0-9a-f]+\)$/, "", path) }
        /^identifier:/ { if (($2 == id || index($2, id ".") == 1) && path != "") print path; path = "" }' \
        | sort -u | while IFS= read -r registered; do
            [[ -e "$registered" ]] && printf '%s\n' "$registered"
        done
}

# scratch_remove APP: unregisters APP from LaunchServices and deletes it; fails, naming it, when it stays on disk.
# `lsregister -u` exits non-zero for a bundle that was never registered, so only the deletion is checked here and the
# start of the next run (`scratch_sweep_earlier`) checks LaunchServices itself.
scratch_remove() {
    "$LSREGISTER" -u "$1" >/dev/null 2>&1 || true
    rm -rf "$1" 2>/dev/null
    [[ ! -e "$1" ]] && return 0
    echo "test.sh: FAILURE cannot delete the scratch bundle $1" >&2
    return 1
}

# scratch_sweep_earlier: unregisters every scratch bundle LaunchServices still knows (left by an earlier run of any
# worktree or clone, or by a run that ended before its teardown) and deletes the copies left in the run folders of
# .tools/run; fails, naming each one, when a copy stays registered or cannot be deleted. Runs under the run lock, so no
# other platform run's bundle is touched.
scratch_sweep_earlier() {
    local app status=0
    while IFS= read -r app; do
        "$LSREGISTER" -u "$app" >/dev/null 2>&1 || true
    done < <(scratch_registered)
    for app in "$RUN_ROOT"/*/platform/*.app; do
        [[ -e "$app" ]] || continue
        scratch_remove "$app" || status=1
    done
    while IFS= read -r app; do
        echo "test.sh: FAILURE LaunchServices still lists the scratch bundle $app after lsregister -u" >&2
        status=1
    done < <(scratch_registered)
    return $status
}

# scratch_sweep_run: unregisters and deletes every scratch bundle of this run that a check's teardown left (none,
# normally); fails, naming it, when one cannot be deleted.
scratch_sweep_run() {
    local app status=0
    for app in "$FABRIC_RUN_DIR"/platform/*.app; do
        [[ -e "$app" ]] || continue
        echo "test.sh: NOTICE a check left the scratch bundle $app; unregistering and deleting it" >&2
        scratch_remove "$app" || status=1
    done
    return $status
}

# driver_pids: prints every live driver of this run's channel, one pid per line: the pid of the latest hello in the
# response file (the driver a check started last, if the first one died) and every process whose command line names
# the channel (a driver that has not said hello yet, or an earlier one still running).
driver_pids() {
    local hello
    hello="$(jq -r 'select(.id == "hello") | .result.status.report.pid' "$DRIVER_CHANNEL/responses.jsonl" 2>/dev/null \
        | tail -n 1)"
    {
        [[ "$hello" =~ ^[0-9]+$ ]] && driver_alive "$hello" && echo "$hello"
        driver_processes
    } | sort -u
}

# driver_await ID SECONDS: prints the driver's response line with ID once it appears; fails after SECONDS, or at
# once when a driver has said hello on the channel and none of its drivers is alive any more. Liveness is looked at
# before the response file, so an answer the last driver wrote just before exiting (as `quit` does) is still read.
driver_await() {
    local id="$1" limit=$(( $2 * 10 )) waited=0 line gone
    while [[ $waited -lt $limit ]]; do
        gone=0
        if jq -e 'select(.id == "hello")' "$DRIVER_CHANNEL/responses.jsonl" >/dev/null 2>&1 \
            && [[ -z "$(driver_pids)" ]]; then
            gone=1
        fi
        line="$(jq -c --arg id "$id" 'select(.id == $id)' "$DRIVER_CHANNEL/responses.jsonl" 2>/dev/null | tail -n 1)"
        if [[ -n "$line" ]]; then
            printf '%s\n' "$line"
            return 0
        fi
        [[ $gone -eq 0 ]] || return 1
        driver_tick
        waited=$((waited + 1))
    done
    return 1
}

# driver_request NAME COMMAND_JSON TIMEOUT_MS: sends one request and prints its response line.
driver_request() {
    local id="$1-$$-$RANDOM"
    printf '{"id":"%s","timeoutMilliseconds":%s,"command":%s}\n' "$id" "$3" "$2" >> "$DRIVER_CHANNEL/requests.jsonl" \
        || return 1
    driver_await "$id" $(( $3 / 1000 + 15 ))
}

# driver_kill: ends every live driver of this run's channel (`driver_pids`) whether or not it answers, so neither a
# driver that hangs or never said hello nor a replacement a check started ever outlives the run.
driver_kill() {
    local pids
    pids="$(driver_pids)"
    [[ -n "$pids" ]] || return 0
    driver_signal TERM $pids
    runner_sleep 1
    driver_signal KILL $(driver_pids)
}

# driver_quit: asks the driver to quit, gives every driver of the channel 5 s to exit, kills whichever is still
# running, and forgets the channel; so when it returns no driver of this run is working any more.
driver_quit() {
    local waited=0
    driver_request quit '{"quit":{}}' 5000 >/dev/null
    while [[ -n "$(driver_pids)" && $waited -lt 50 ]]; do
        driver_tick
        waited=$((waited + 1))
    done
    driver_kill
    DRIVER_CHANNEL=""
}

# driver_restore: sends restoreAll; succeeds only on a `restored` answer with nothing remaining (each setting dropped
# because its target is gone is named), otherwise (settings remaining, or any other answer, such as `failed`,
# `accessibilityNotGranted` or `timedOut`, or none) names every setting that stays changed and how to settle it, and
# fails.
driver_restore() {
    local answer
    if answer="$(driver_request restore '{"restoreAll":{}}' 120000)" \
        && jq -e '.result.restored.report.remaining | type == "array" and length == 0' <<<"$answer" >/dev/null; then
        jq -r '.result.restored.report.dropped // [] | .[] | "test.sh: NOTICE dropped a journaled setting whose target is gone: \(tojson)"' \
            <<<"$answer" >&2
        return 0
    fi
    echo "test.sh: FAILURE these settings changed by the test driver could not be restored:" >&2
    if jq -e '.result.restored.report.remaining' <<<"$answer" >/dev/null 2>&1; then
        jq -r '.result.restored.report.remaining[] | "  - \(.setting | tojson): \(.reason)"' <<<"$answer" >&2
    else
        echo "  the driver answered: ${answer:-nothing within the deadline}" >&2
        [[ -s "$DRIVER_JOURNAL" ]] && sed 's/^/  - /' "$DRIVER_JOURNAL" >&2
    fi
    echo "test.sh: they stay journaled in $DRIVER_JOURNAL and every run restores them before any check;" \
        "to settle one by hand, put it back in System Settings or Control Center and delete its line there" >&2
    return 1
}

# driver_journal_failures HELLO: names, as failures, every setting the hello status still lists in the journal (or
# why the journal cannot be read); used when the driver cannot restore them, so they are never passed over silently.
driver_journal_failures() {
    jq -r --arg file "$DRIVER_JOURNAL" '.result.status.report.journal
        | if has("entries") then
            .entries.settings[]
            | "test.sh: FAILURE a setting an earlier run changed stays changed and cannot be restored without the grant: \(tojson)"
          else
            "test.sh: FAILURE the settings journal \($file) cannot be read: \(.unreadable.reason)"
          end' <<<"$1" >&2
    if ! jq -e '.result.status.report.journal.entries.settings | length == 0' <<<"$1" >/dev/null 2>&1; then
        echo "test.sh: they stay journaled in $DRIVER_JOURNAL; the first run with the grant restores them before any check," \
            "or put each back in System Settings or Control Center and delete its line there" >&2
    fi
}

# driver_start: takes the machine-wide run lock (before the bundle is replaced, so a second run of the same checkout
# never deletes the running driver), unregisters the scratch bundles earlier runs left, assembles and starts the driver,
# refuses a driver that journals anywhere but beside the lock, refuses the run with the owner's one-time step (and every
# setting an earlier run left changed) when it is not trusted for Accessibility, restores whatever an earlier run left
# changed (refusing the run, with every setting named, when that is impossible), and exports the channel for the tests.
driver_start() {
    local app hello trust journal
    platform_lock
    scratch_sweep_earlier \
        || fail "scratch bundles left by an earlier run could not be unregistered and deleted, so no check starts"
    app="$("$SCRIPT_DIR/bundle-test-driver.sh" --scratch-path "$REPO_ROOT/build/platform-swiftpm" | tail -n 1)" \
        || fail "the test driver could not be assembled (scripts/bundle-test-driver.sh)"
    DRIVER_CHANNEL="$FABRIC_RUN_DIR/driver"
    mkdir -p "$DRIVER_CHANNEL" && : > "$DRIVER_CHANNEL/requests.jsonl" && : > "$DRIVER_CHANNEL/responses.jsonl" \
        || fail "cannot create the driver channel $DRIVER_CHANNEL"
    driver_launch "$app" "$DRIVER_CHANNEL" || fail "LaunchServices could not start $app"
    if ! hello="$(driver_await hello 20)"; then
        driver_kill
        DRIVER_CHANNEL=""
        fail "the test driver did not answer in $FABRIC_RUN_DIR/driver/responses.jsonl"
    fi
    trust="$(jq -r '.result.status.report.accessibility' <<<"$hello")"
    journal="$(jq -r '.result.status.report.journalPath' <<<"$hello")"
    if [[ "$(jq -r '.result.status.report.screen' <<<"$hello")" == locked ]]; then
        driver_quit
        fail "screen locked: no interface step or screen capture can run while the Mac's screen is locked. Unlock it, then run scripts/test.sh platform --opt-in again."
    fi
    if [[ "$journal" != "$DRIVER_JOURNAL" ]]; then
        driver_quit
        fail "the test driver journals settings in $journal, not in $DRIVER_JOURNAL beside the run lock"
    fi
    if [[ "$trust" != granted ]]; then
        driver_journal_failures "$hello"
        driver_quit
        fail "Accessibility is not granted to the test driver, so the platform suite cannot run unattended. $(jq -r '.result.status.report.instruction' <<<"$hello") Then run scripts/test.sh platform --opt-in again."
    fi
    if ! driver_restore; then
        driver_quit
        fail "settings left changed by an earlier run could not be restored, so no check starts"
    fi
    export FABRIC_TEST_DRIVER_CHANNEL="$DRIVER_CHANNEL"
    driver_keep_awake $$
}

# driver_stop: restores every setting the tests changed, quits the driver and only then releases the run lock (runs
# after the suite and on every exit); fails when a setting stays changed.
driver_stop() {
    local status=0
    if [[ -n "$DRIVER_CHANNEL" ]]; then
        driver_restore || status=1
        driver_quit
    fi
    platform_unlock || status=1
    return $status
}

# platform_check_results XML: prints one JSON object mapping every test case of a Swift Testing xunit report
# (`<suite class>/<test name>`) to passed, failed or skipped.
platform_check_results() {
    "$FABRIC_PYTHON" - "$1" <<'PYTHON'
import json
import sys
import xml.etree.ElementTree as tree

def outcome(case):
    if case.find("failure") is not None or case.find("error") is not None:
        return "failed"
    if case.find("skipped") is not None:
        return "skipped"
    return "passed"

cases = tree.parse(sys.argv[1]).iter("testcase")
print(json.dumps({f'{case.get("classname", "")}/{case.get("name", "")}': outcome(case) for case in cases}, sort_keys=True))
PYTHON
}

# platform_summary STATUS RESTORE: merges every recorded platform fact into <run>/platform-facts/summary.json
# (one key per check; `_run` with the outcome and whether the final restore was complete; `_checks` with each
# test's pass, fail or skip from the xunit report) and copies it to build/platform-facts-summary.json. PN-M8 runs
# once per machine, so its machine-wide record stands in for it when this run skipped it.
platform_summary() {
    local facts="$FABRIC_RUN_DIR/platform-facts" outcome=passed file checks
    local xunit="$FABRIC_RUN_DIR/xunit-platform-swift-testing.xml" once="$PLATFORM_RECORD"
    [[ "$1" -eq 0 ]] || outcome=failed
    mkdir -p "$facts" || return 1
    if [[ -f "$xunit" ]]; then
        checks="$(platform_check_results "$xunit")" || { echo "test.sh: cannot read $xunit" >&2; return 1; }
    else
        checks='{"_missing": "swift test wrote no xunit report"}'
    fi
    {
        jq -n --arg outcome "$outcome" --arg restore "$2" --arg run "$FABRIC_RUN_DIR" --argjson checks "$checks" \
            '{"_run": {"outcome": $outcome, "settingsRestore": $restore, "folder": $run}, "_checks": $checks}'
        for file in "$facts"/*.json; do
            [[ -f "$file" && "${file##*/}" != summary.json ]] || continue
            jq --arg check "$(basename "$file" .json)" '{($check): .}' "$file"
        done
        if [[ ! -f "$facts/PN-M8.json" && -f "$once" ]]; then
            jq '{"PN-M8": .}' "$once"
        fi
    } | jq -s 'add' > "$facts/summary.json.tmp" && mv "$facts/summary.json.tmp" "$facts/summary.json" || {
        echo "test.sh: cannot write $facts/summary.json" >&2
        return 1
    }
    mkdir -p "$REPO_ROOT/build" && cp "$facts/summary.json" "$REPO_ROOT/build/platform-facts-summary.json" || return 1
    echo "test.sh: platform facts of $(( $(jq 'length' "$facts/summary.json") - 2 )) checks in $facts/summary.json (copied to build/platform-facts-summary.json)"
}
