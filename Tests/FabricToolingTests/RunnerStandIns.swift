import Foundation

/// A throwaway repository holding the real `scripts/test.sh` next to stand-ins for everything it calls, so the runner's
/// own logic is tested without building, linting or touching the Mac.
///
/// `swift` records every invocation in `swiftLog`, `scripts/lint.sh` records the build folder it was given in `lintLog`
/// (followed by a tab and its arguments when it was given any), both record the temporary folders they were given in
/// `environmentLog` (`<tool><TAB><TMPDIR><TAB><FABRIC_TEST_SCRATCH_ROOT><TAB><whether both folders existed><TAB>
/// <whether descriptor 9 is the run lock>`),
/// `scripts/bench.sh` records its arguments in `benchLog`, and the fetch and tuwunel stand-ins succeed. The Python
/// stand-in answers every module check (`-c`) at once and hands anything else to the system's Python, so the real
/// `scripts/test-report.py` judges the run; the real test classes and budgets sit beside it, and `test-verdicts.txt` is
/// `verdicts` (`listInVerdicts(_:)`), empty at first. `swift test` writes the event stream it is asked for: the file
/// `FAKE_SWIFT_EVENTS` names, none when that is `none`, otherwise a run without tests; a serial call (`--no-parallel`)
/// writes `FAKE_SWIFT_SERIAL_EVENTS` and a call given `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH` writes
/// `FAKE_SWIFT_CONTENTION_EVENTS` instead when they are set, so the passes of an admission run each get a stream of
/// their own; it exits with `FAKE_SWIFT_TEST_STATUS` (default 0), or for those calls with `FAKE_SWIFT_SERIAL_STATUS` and
/// `FAKE_SWIFT_CONTENTION_STATUS` when set; each `swift test` call also records, in
/// `eventFieldsLog`, the value it was given for `SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED` (`unset` without one),
/// and in `widthLog` the one for `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`. `scripts/lint.sh` exits with
/// `FAKE_LINT_STATUS` (default 0), or, when called with `--rules L6` (the runner's second lint, after its build), with
/// `FAKE_LINT_L6_STATUS` when that is set. For the
/// platform suite, `scripts/bundle-test-driver.sh` records each call in `bundleLog` and prints a bundle path, and
/// `open` starts `fake-driver --channel <folder>` instead of a bundle. Like the real driver it skips requests written
/// before it started and writes a `hello` status from `FAKE_DRIVER_ACCESSIBILITY`, `FAKE_DRIVER_JOURNAL` (the
/// `JournalContents` JSON) and `FAKE_DRIVER_JOURNAL_PATH` (default: the machine-wide journal under the run's `HOME`).
/// It answers the n-th `restoreAll` with the n-th result of the JSON array `FAKE_DRIVER_RESTORES` (default, and past
/// its end: a `restored` report with nothing remaining), exits without a word after `FAKE_DRIVER_EXIT_AFTER_RESTORES`
/// of them when that is set (a driver dying mid-suite), and answers `quit` by quitting. With
/// `FAKE_SWIFT_RESTARTS_DRIVER` set, `swift test` acts like a check whose driver died: it waits for the latest driver
/// of the exported channel to exit, starts a replacement there (which never exits on its own) and records the
/// replacement's pid in `driverLog`; with `FAKE_SWIFT_LEAVES_SCRATCH_BUNDLE` set it acts like a check whose teardown
/// left its scratch bundle registered and on disk. `lsregister` stands in for LaunchServices: it records every call in
/// `lsregisterLog` and keeps its registrations in `launchServicesDatabase` (`register(_:at:)`), which `-dump` prints in
/// LaunchServices' layout and `-u` removes from (none with `FAKE_LS_KEEPS_REGISTRATIONS` set), so the runner never
/// touches the real database. `HOME` is a scratch folder, so the machine-wide state the runner keeps under Application
/// Support never touches the real one. The throwaway repository is a git repository of its own (the real `.gitignore`,
/// everything else committed on `develop`), since the runner names the code under test by its tree hash and records
/// the outcomes in the throwaway repository's `.tools/test-history/history.sqlite` (`history`).
///
/// With `FAKE_SWIFT_HANGS` set, `swift test` is a test process that never exits (run-17 package E-WATCHDOG): it records
/// its pid in `hangLog`, copies the per-bundle streams of the folder `FAKE_SWIFT_HANG_STREAMS` into a
/// `swiftpm-test-output-*` folder of its `TMPDIR` as SwiftPM's test processes write them, appends the journal lines
/// of `FAKE_SWIFT_HANG_WAITS` to the runner's `FABRIC_PENDING_WAITS`, ignores `SIGTERM` when the value is
/// `ignoring-term`, fires its parent watchdog with `SIGUSR1` (the alarm, so no test waits for a clock) and then blocks
/// for good opening the FIFO `FAKE_SWIFT_HANG_BLOCK`, which nothing ever writes.
///
/// With `FAKE_SWIFT_TICKS` set to a count, `swift test` drives its watchdog's ticks (the watchdog's
/// `FABRIC_WATCHDOG_TICKS` FIFO): it first appends to `TICK_MASK_LOG` one line naming which of SIGALRM, SIGUSR1,
/// SIGTERM, SIGINT and SIGHUP it started with blocked (`ALRM`, `USR1`, ... separated by spaces; an empty line for
/// none), the mask the watchdog handed on to it; before each tick it appends one event of the kind
/// `FAKE_SWIFT_TICK_PROGRESS` to a per-bundle stream, sends its parent watchdog `SIGALRM`, reads the watchdog's
/// acknowledgement line from the FIFO (opened once, after the first tick, as the watchdog opens its end at its first
/// acknowledgement) and appends it to `TICK_LOG`, then carries on as an ordinary `swift test`. On the tick the
/// watchdog fires on no line comes: the stand-in waits in that read (or in opening the FIFO, when the first tick
/// fires) until the watchdog's SIGTERM ends it, so it writes nothing after the watchdog decided.
/// `FAKE_SWIFT_TICK_STREAM` says where the events go: `own`, a `swiftpm-test-output-*` folder it makes;
/// `unterminated`, the same without a line's newline; `earlier`, a folder the run's `swift build` made, so it existed
/// before the watchdog started.
struct RunnerStandIns {
    /// Scratch folder removed by the caller.
    let scratch: URL
    /// The runner under test.
    let runner: URL
    /// One line per `swift` invocation, written by the stand-in compiler driver.
    let swiftLog: URL
    /// One line per lint run, holding the build folder the lint script was given and, after a tab, its arguments
    /// when it was given any.
    let lintLog: URL
    /// One line per `swift` or lint call, holding the temporary folders it was given and whether they existed.
    let environmentLog: URL
    /// One line per `swift test` call, holding its `SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED` or `unset`: without
    /// the variable a real stream carries no case IDs, so `cost` could not measure each case.
    let eventFieldsLog: URL
    /// One line per `swift test` call, holding its `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH` or `unset`.
    let widthLog: URL
    /// One line per run of the stand-in benchmark gate, holding its arguments.
    let benchLog: URL
    /// One line per call of the stand-in driver assembly script.
    let bundleLog: URL
    /// One line per replacement driver the stand-in `swift test` started, holding its pid.
    let driverLog: URL
    /// One line per hanging stand-in `swift test` (`FAKE_SWIFT_HANGS`), holding its pid.
    let hangLog: URL
    /// One line per call of the stand-in `lsregister`, holding its arguments.
    let lsregisterLog: URL
    /// The stand-in LaunchServices registrations, one `identifier<TAB>path` line each.
    let launchServicesDatabase: URL
    /// The `HOME` of the runner.
    let home: URL
    /// The throwaway repository's `scripts/test-verdicts.txt`.
    let verdicts: URL
    /// Environment that puts the stand-ins in front of the real tools.
    let environment: [String: String]

    /// The platform suite's machine-wide state folder under the runner's `HOME`.
    var platformState: URL {
        home.appending(path: "Library/Application Support/Fabric Test Driver", directoryHint: .isDirectory)
    }

    /// The machine-wide run lock under the runner's `HOME`.
    var platformLock: URL {
        platformState.appending(path: "platform-run.lock")
    }

    /// The folder holding the runner's run folders (`.tools/run` of the throwaway repository).
    var runRoot: URL {
        runner.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".tools/run", directoryHint: .isDirectory)
    }

    /// Registers `bundle` under `identifier` with the stand-in LaunchServices and returns the path it registered.
    @discardableResult
    func register(_ identifier: String, at bundle: URL) throws -> String {
        let path = bundle.path(percentEncoded: false).trimmingSuffix("/")
        let existing = (try? String(contentsOf: launchServicesDatabase, encoding: .utf8)) ?? ""
        try (existing + "\(identifier)\t\(path)\n").write(to: launchServicesDatabase, atomically: true, encoding: .utf8)
        return path
    }

    /// The throwaway repository's root, where the runner writes `build/test-report.md` and
    /// `build/test-work-items.json`.
    var repositoryRoot: URL {
        runner.deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The throwaway repository's outcome history, which the runner writes and `scripts/test.sh report` reads.
    var history: URL {
        repositoryRoot.appending(path: ".tools/test-history/history.sqlite")
    }

    /// Runs git in the throwaway repository, or in `directory` (another worktree of it), and returns its output;
    /// a git failure throws, naming the call. Git reads no user or system configuration (``Tooling/gitIsolation``).
    @discardableResult
    func git(_ arguments: [String], in directory: URL? = nil) throws -> ProcessResult {
        let folder = (directory ?? repositoryRoot).path(percentEncoded: false)
        let result = try Tooling.run(URL(filePath: "/usr/bin/git"), arguments: ["-C", folder] + arguments)
        guard result.status == 0 else {
            throw ToolingError.scratchSetupFailed("git \(arguments.joined(separator: " ")): \(result.standardError)")
        }
        return result
    }

    /// Lists `id` in the throwaway repository's verdict file as a deleted test whose replacement is pending.
    func listInVerdicts(_ id: String) throws {
        let existing = try String(contentsOf: verdicts, encoding: .utf8)
        try (existing + "\(id) | wall-clock-wait | e15803ce | pending E-REPORT\n").write(to: verdicts, atomically: true, encoding: .utf8)
    }

    /// Builds the throwaway repository.
    static func make() throws -> RunnerStandIns {
        let scratch = try Tooling.makeScratchDirectory()
        let scripts = scratch.appending(path: "repo/scripts", directoryHint: .isDirectory)
        let bin = scratch.appending(path: "bin", directoryHint: .isDirectory)
        let home = scratch.appending(path: "home", directoryHint: .isDirectory)
        try [scripts, bin, home].forEach { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        for name in ["test.sh", "test-report.py", "test-classes.txt", "test-budgets.txt"] {
            try FileManager.default.copyItem(at: Tooling.script(name), to: scripts.appending(path: name))
        }
        try FileManager.default.createDirectory(at: scripts.appending(path: "lib"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("lib/swift-flags.sh"), to: scripts.appending(path: "lib/swift-flags.sh"))
        let verdicts = scripts.appending(path: "test-verdicts.txt")
        try "# Deleted test IDs of the throwaway repository.\n".write(to: verdicts, atomically: true, encoding: .utf8)
        let swiftLog = scratch.appending(path: "swift.log")
        let lintLog = scratch.appending(path: "lint.log")
        let environmentLog = scratch.appending(path: "environment.log")
        let eventFieldsLog = scratch.appending(path: "event-fields.log")
        let widthLog = scratch.appending(path: "width.log")
        let benchLog = scratch.appending(path: "bench.log")
        let bundleLog = scratch.appending(path: "bundle.log")
        let driverLog = scratch.appending(path: "driver.log")
        let hangLog = scratch.appending(path: "hang.log")
        let lsregisterLog = scratch.appending(path: "lsregister.log")
        let launchServicesDatabase = scratch.appending(path: "launch-services.tsv")
        try writeExecutable(
            """
            #!/bin/sh
            if [ $# -gt 0 ]; then printf '%s\\t%s\\n' "${FABRIC_SCRATCH_PATH-unset}" "$*"; else echo "${FABRIC_SCRATCH_PATH-unset}"; fi \\
                >> "$LINT_LOG"
            \(recordEnvironment("lint"))
            status="${FAKE_LINT_STATUS:-0}"
            case " $* " in *" --rules L6 "*) status="${FAKE_LINT_L6_STATUS:-$status}" ;; esac
            exit "$status"
            """,
            to: scripts.appending(path: "lint.sh"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: scripts.appending(path: "fetch-webrtc.sh"))
        try writeExecutable("#!/bin/sh\necho \"$*\" >> \"$BENCH_LOG\"\n", to: scripts.appending(path: "bench.sh"))
        try writeExecutable(
            "#!/bin/sh\necho \"$*\" >> \"$BUNDLE_LOG\"\necho \"/stand-in/Fabric Test Driver.app\"\n",
            to: scripts.appending(path: "bundle-test-driver.sh"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: bin.appending(path: "tuwunel"))
        try writeExecutable(
            "#!/bin/sh\ncase \"$*\" in *importlib.metadata*) echo 2.3.0; exit 0 ;; *mcp-spec.py*) exit 0 ;; esac\n"
                + "case \"$1\" in -c) exit 0 ;; esac\nexec /usr/bin/python3 \"$@\"\n", to: bin.appending(path: "python"))
        try writeExecutable(
            """
            #!/bin/bash
            echo "$*" >> "$SWIFT_LOG"
            \(recordEnvironment("swift"))
            case "$*" in *--show-bin-path*) echo /nonexistent/bin ;; esac
            latest() {
                jq -r 'select(.id == "hello") | .result.status.report.pid' \\
                    "$FABRIC_TEST_DRIVER_CHANNEL/responses.jsonl" 2>/dev/null | tail -n 1
            }
            if [[ "$1" == test && -n "${FAKE_SWIFT_RESTARTS_DRIVER-}" ]]; then
                old="$(latest)"
                for _ in $(seq 1 100); do kill -0 "$old" 2>/dev/null || break; sleep 0.1; done
                FAKE_DRIVER_EXIT_AFTER_RESTORES= open -g -n "/stand-in/Fabric Test Driver.app" \\
                    --args --channel "$FABRIC_TEST_DRIVER_CHANNEL"
                for _ in $(seq 1 100); do [[ "$(latest)" != "$old" ]] && break; sleep 0.1; done
                latest >> "$DRIVER_LOG"
            fi
            if [[ "$1" == test && -n "${FAKE_SWIFT_LEAVES_SCRATCH_BUNDLE-}" ]]; then
                mkdir -p "$FABRIC_RUN_DIR/platform/FabricPlatformTest.app/Contents"
                printf 'app.fabric.mac.platformtest\\t%s\\n' "$FABRIC_RUN_DIR/platform/FabricPlatformTest.app" \
                    >> "$LAUNCH_SERVICES_DATABASE"
            fi
            if [[ "$1" == build && "${FAKE_SWIFT_TICK_STREAM-}" == earlier ]]; then
                mkdir -p "$TMPDIR/swiftpm-test-output-earlier"
            fi
            if [[ "$1" == test && -n "${FAKE_SWIFT_TICKS-}" ]]; then
                perl -MPOSIX -e 'my $mask = POSIX::SigSet->new; POSIX::sigprocmask(POSIX::SIG_BLOCK(), undef, $mask) or exit 1; print join(" ", grep { $mask->ismember(POSIX->can("SIG$_")->()) } qw(ALRM USR1 TERM INT HUP)), "\\n"' \\
                    >> "$TICK_MASK_LOG"
                folder="$TMPDIR/swiftpm-test-output-.standin"
                [[ "$FAKE_SWIFT_TICK_STREAM" == earlier ]] && folder="$TMPDIR/swiftpm-test-output-earlier"
                mkdir -p "$folder"
                end=$'\n'
                [[ "$FAKE_SWIFT_TICK_STREAM" == unterminated ]] && end=""
                for tick in $(seq 1 "$FAKE_SWIFT_TICKS"); do
                    printf '{"kind":"event","payload":{"instant":{"absolute":%s},"kind":"%s","messages":[]},"version":"6.4.0"}%s' \
                        "$tick" "$FAKE_SWIFT_TICK_PROGRESS" "$end" >> "$folder/event-stream-0-RecorderAlphaTests.jsonl"
                    kill -ALRM "$PPID"
                    [[ "$tick" == 1 ]] && exec 3< "$FABRIC_WATCHDOG_TICKS"
                    read -r acknowledgement <&3
                    echo "$acknowledgement" >> "$TICK_LOG"
                done
                exec 3<&-
            fi
            if [[ "$1" == test && -n "${FAKE_SWIFT_HANGS-}" ]]; then
                echo "$$" >> "$HANG_LOG"
                mkdir -p "$TMPDIR/swiftpm-test-output-.standin"
                cp "$FAKE_SWIFT_HANG_STREAMS"/* "$TMPDIR/swiftpm-test-output-.standin/"
                cat "$FAKE_SWIFT_HANG_WAITS" >> "$FABRIC_PENDING_WAITS"
                [[ "$FAKE_SWIFT_HANGS" == ignoring-term ]] && trap '' TERM
                kill -USR1 "$PPID"
                read -r _ < "$FAKE_SWIFT_HANG_BLOCK"
                exit 0
            fi
            if [[ "$1" == test ]]; then
                echo "${SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED-unset}" >> "$EVENT_FIELDS_LOG"
                echo "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH-unset}" >> "$WIDTH_LOG"
                events="${FAKE_SWIFT_EVENTS-}"
                status="${FAKE_SWIFT_TEST_STATUS:-0}"
                case " $* " in
                    *" --no-parallel "*)
                        events="${FAKE_SWIFT_SERIAL_EVENTS:-$events}"; status="${FAKE_SWIFT_SERIAL_STATUS:-$status}" ;;
                esac
                if [[ -n "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH-}" ]]; then
                    events="${FAKE_SWIFT_CONTENTION_EVENTS:-$events}"
                    status="${FAKE_SWIFT_CONTENTION_STATUS:-$status}"
                fi
                stream=""
                previous=""
                for argument; do
                    [[ "$previous" == --event-stream-output-path ]] && stream="$argument"
                    previous="$argument"
                done
                if [[ -n "$stream" && "$events" != none ]]; then
                    if [[ -n "$events" ]]; then
                        cp "$events" "$stream"
                    else
                        printf '%s\\n' '{"kind":"event","payload":{"instant":{"absolute":1},"kind":"runStarted","messages":[]},"version":"6.4.0"}' \
                            '{"kind":"event","payload":{"instant":{"absolute":2},"kind":"runEnded","messages":[]},"version":"6.4.0"}' > "$stream"
                    fi
                fi
                exit "$status"
            fi
            exit 0

            """,
            to: bin.appending(path: "swift"))
        try writeExecutable(
            """
            #!/bin/bash
            for channel; do :; done
            "$(dirname "$0")/fake-driver" --channel "$channel" </dev/null >/dev/null 2>&1 &
            exit 0

            """,
            to: bin.appending(path: "open"))
        try writeExecutable(
            """
            #!/bin/bash
            channel="$2"
            journal_path="${FAKE_DRIVER_JOURNAL_PATH:-$HOME/Library/Application Support/Fabric Test Driver/settings-journal.jsonl}"
            handled=$(( $(cat "$channel/requests.jsonl" 2>/dev/null | wc -l) ))
            restores=0
            jq -cn --argjson pid $$ --arg trust "$FAKE_DRIVER_ACCESSIBILITY" --arg path "$journal_path" \\
                --argjson journal "$FAKE_DRIVER_JOURNAL" \\
                '{id: "hello", result: {status: {report: {pid: $pid, accessibility: $trust,
                    instruction: "Grant the stand-in driver.", bundlePath: "/stand-in", journalPath: $path,
                    journal: $journal}}}}' >> "$channel/responses.jsonl"
            for _ in $(seq 1 300); do
                while IFS= read -r request; do
                    handled=$((handled + 1))
                    id="$(jq -r '.id' <<<"$request")"
                    if jq -e '.command.quit' <<<"$request" >/dev/null; then
                        jq -cn --arg id "$id" '{id: $id, result: {quitting: {}}}' >> "$channel/responses.jsonl"
                        exit 0
                    fi
                    if jq -e '.command.restoreAll' <<<"$request" >/dev/null; then
                        jq -c --arg id "$id" --argjson n "$restores" \\
                            '{id: $id, result: (.[$n] // {restored: {report: {restored: [], dropped: [], remaining: []}}})}' \\
                            <<<"${FAKE_DRIVER_RESTORES:-[]}" >> "$channel/responses.jsonl"
                        restores=$((restores + 1))
                        [[ "$restores" == "${FAKE_DRIVER_EXIT_AFTER_RESTORES-}" ]] && exit 0
                    fi
                done < <(tail -n "+$((handled + 1))" "$channel/requests.jsonl" 2>/dev/null)
                sleep 0.1
            done

            """,
            to: bin.appending(path: "fake-driver"))
        try writeExecutable(
            """
            #!/bin/bash
            echo "$*" >> "$LSREGISTER_LOG"
            touch "$LAUNCH_SERVICES_DATABASE"
            case "$1" in
                -dump)
                    while IFS=$'\\t' read -r identifier bundle; do
                        echo "--------------------------------------------------------------------------------"
                        echo "bundle id:                  $(basename "$bundle" .app) (0x1)"
                        echo "path:                       $bundle (0x2)"
                        echo "identifier:                 $identifier"
                    done < "$LAUNCH_SERVICES_DATABASE" ;;
                -u)
                    grep -q -F "$(printf '\\t%s' "$2")" "$LAUNCH_SERVICES_DATABASE" || exit 1
                    [[ -n "${FAKE_LS_KEEPS_REGISTRATIONS-}" ]] && exit 0
                    awk -F '\\t' -v bundle="$2" '$2 != bundle' "$LAUNCH_SERVICES_DATABASE" \\
                        > "$LAUNCH_SERVICES_DATABASE.next"
                    mv "$LAUNCH_SERVICES_DATABASE.next" "$LAUNCH_SERVICES_DATABASE" ;;
            esac
            exit 0

            """,
            to: bin.appending(path: "lsregister"))
        try FileManager.default.copyItem(
            at: Tooling.repositoryRoot.appending(path: ".gitignore"), to: scripts.deletingLastPathComponent().appending(path: ".gitignore"))
        let path = "\(bin.path()):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"
        let standIns = RunnerStandIns(
            scratch: scratch, runner: scripts.appending(path: "test.sh"), swiftLog: swiftLog,
            lintLog: lintLog,
            environmentLog: environmentLog, eventFieldsLog: eventFieldsLog, widthLog: widthLog, benchLog: benchLog,
            bundleLog: bundleLog, driverLog: driverLog, hangLog: hangLog,
            lsregisterLog: lsregisterLog, launchServicesDatabase: launchServicesDatabase, home: home, verdicts: verdicts,
            environment: [
                "PATH": path, "SWIFT_LOG": swiftLog.path(),
                "LINT_LOG": lintLog.path(),
                "ENVIRONMENT_LOG": environmentLog.path(percentEncoded: false),
                "EVENT_FIELDS_LOG": eventFieldsLog.path(percentEncoded: false), "BENCH_LOG": benchLog.path(),
                "WIDTH_LOG": widthLog.path(percentEncoded: false),
                "BUNDLE_LOG": bundleLog.path(),
                "DRIVER_LOG": driverLog.path(), "HANG_LOG": hangLog.path(percentEncoded: false), "LSREGISTER_LOG": lsregisterLog.path(percentEncoded: false),
                "LAUNCH_SERVICES_DATABASE": launchServicesDatabase.path(percentEncoded: false),
                "FABRIC_LSREGISTER": bin.appending(path: "lsregister").path(percentEncoded: false),
                "HOME": home.path(percentEncoded: false).trimmingSuffix("/"), "FABRIC_TUWUNEL": bin.appending(path: "tuwunel").path(),
                "FABRIC_PYTHON": bin.appending(path: "python").path(),
            ])
        try standIns.git(["init", "-q", "-b", "develop"])
        try standIns.git(["add", "-A"])
        try standIns.git(["commit", "-q", "-m", "The throwaway repository"])
        return standIns
    }

    /// The non-empty lines of a log file; none when the file was never written.
    func lines(of url: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: url.path()) else {
            return []
        }
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    /// The shell lines a stand-in uses to record the temporary folders it was given in `environmentLog`, and
    /// whether its descriptor 9 is the run folder's `run.lock` (inherited from the runner, which holds its lock).
    private static func recordEnvironment(_ tool: String) -> String {
        """
        if [ -d "$TMPDIR" ] && [ -d "$FABRIC_TEST_SCRATCH_ROOT" ]; then present=present; else present=missing; fi; \
        if perl -e 'open(my $fh, ">>&=", 9) or exit 1; my @own = stat($fh); my @lock = stat($ARGV[0]) or exit 1; \
            exit(($own[0] == $lock[0] && $own[1] == $lock[1]) ? 0 : 1)' "$(dirname "$TMPDIR")/run.lock"; \
        then lock=inherited; else lock=missing; fi; \
        printf '\(tool)\t%s\t%s\t%s\t%s\n' "$TMPDIR" "$FABRIC_TEST_SCRATCH_ROOT" "$present" "$lock" >> "$ENVIRONMENT_LOG"

        """
    }

    /// Writes an executable script.
    private static func writeExecutable(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path())
    }
}

/// Path text of the stand-ins.
extension String {
    /// The string without one trailing `suffix`, so a folder URL's path can serve as `HOME`.
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
