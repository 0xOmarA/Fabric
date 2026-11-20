import Foundation

/// A throwaway repository holding the real `scripts/test.sh` next to stand-ins for everything it calls, so the runner's
/// own logic is tested without building, linting or touching the Mac.
///
/// `swift` records every invocation in `swiftLog`, `scripts/lint.sh` records the build folder it was given in `lintLog`
/// (followed by a tab and its arguments when it was given any), both record the temporary folders they were given in
/// `environmentLog` (`<tool><TAB><TMPDIR><TAB><FABRIC_TEST_SCRATCH_ROOT><TAB><whether both folders existed><TAB>
/// <whether descriptor 9 is the run lock>`),
/// `scripts/bench.sh` records its arguments in `benchLog`, and the fetch and tuwunel stand-ins succeed. Every `swift build`
/// but `--show-bin-path` appends a line to the file `FAKE_SWIFT_BUILD_DATABASE` names, as the build system rewrites its
/// database on every build, and exits with `FAKE_SWIFT_BUILD_STATUS` when that is set; the stand-in `scripts/bundle.sh`
/// records its arguments in `ASSEMBLY_LOG` when that is set. Each `swift test`
/// call records the report run's variables it was given in `reportEnvironmentLog`: one line of the `NAME=value` pairs of
/// `FABRIC_REPORT`, `FABRIC_REPORT_DIR`, `FABRIC_OPT_IN_SUITE` and the host executable's variable that are set, sorted
/// and tab-separated. The Python
/// stand-in answers every module check (`-c`) at once and hands anything else to the system's Python, so the real
/// `scripts/test-report.py` judges the run; the real test classes and budgets sit beside it. `swift test` writes the event stream it is asked for: the file
/// `FAKE_SWIFT_EVENTS` names, none when that is `none`, otherwise a run without tests; a serial call (`--no-parallel`)
/// writes `FAKE_SWIFT_SERIAL_EVENTS` instead when it is set, so serial and parallel calls each get a stream of their
/// own; it exits with `FAKE_SWIFT_TEST_STATUS` (default 0), or for a serial call with `FAKE_SWIFT_SERIAL_STATUS`
/// when set; each `swift test` call also records, in
/// `eventFieldsLog`, the value it was given for `SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED` (`unset` without one),
/// and in `widthLog` the one for `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`. `scripts/lint.sh` exits with
/// `FAKE_LINT_STATUS` (default 0), or, when called with `--rules L6,L49` (the runner's second lint, after its build), with
/// `FAKE_LINT_L6_STATUS` when that is set. For the
/// platform suite, `scripts/bundle-test-driver.sh` records each call in `bundleLog` and prints a bundle path, and the
/// driver is the scripted one of `driverOverrides` (`FABRIC_DRIVER_TEST_OVERRIDES`, which replaces the seams of
/// scripts/lib/platform-driver.sh): no process, its state in files of `driverState`, every answer given inside the
/// runner's `driver_tick`, so a platform run is synchronous and `driverTicks` counts exactly the ticks it took. Like
/// the real driver it skips requests written before it started and says `hello` (its first tick) from
/// `FAKE_DRIVER_ACCESSIBILITY`, `FAKE_DRIVER_JOURNAL` (the `JournalContents` JSON) and `FAKE_DRIVER_JOURNAL_PATH`
/// (default: the machine-wide journal under the run's `HOME`). It answers the n-th `restoreAll` with the n-th result of
/// the JSON array `FAKE_DRIVER_RESTORES` (default, and past its end: a `restored` report with nothing remaining), exits
/// without a word after `FAKE_DRIVER_EXIT_AFTER_RESTORES` of them when that is set at its launch (a driver dying
/// mid-suite), answers `quit` by quitting, and marks every answer with its pid (`answeredBy`). With
/// `FAKE_SWIFT_RESTARTS_DRIVER` set, `swift test` acts like a check whose driver died: it launches a replacement on the
/// exported channel (which never exits on its own) and records the replacement's pid in `driverLog`; with
/// `FAKE_SWIFT_LEAVES_SCRATCH_BUNDLE` set it acts like a check whose teardown left its scratch bundle registered and on
/// disk. Nothing the runner does waits on a clock or scans the Mac: `FABRIC_SLEEP` records every pause in `sleepLog`
/// and returns at once, `lsof` records its call in `lsofLog` and finds nothing, and the volume tools of the run-folder
/// sweep (`FABRIC_MOUNT`, `FABRIC_HDIUTIL`) list the mounts of `mounts` (`mount`'s format) and record each detach in
/// `hdiutilLog`, removing that mount and clearing the immutable flag of every file under its mount point, as a real
/// detach makes them deletable. `lsregister` stands in for LaunchServices: it records every call in
/// `lsregisterLog` and keeps its registrations in `launchServicesDatabase` (`register(_:at:)`), which `-dump` prints in
/// LaunchServices' layout and `-u` removes from (none with `FAKE_LS_KEEPS_REGISTRATIONS` set), so the runner never
/// touches the real database. `HOME` is a scratch folder, so the machine-wide state the runner keeps under Application
/// Support never touches the real one. The throwaway repository is a git repository of its own (the real `.gitignore`,
/// everything else committed on `develop`).
///
/// The unit suite runs as one `swift test` call (`FABRIC_UNIT_BUNDLE_WIDTH` is 1), the shape every runner test but the
/// unit bundle tests reads. Those set a width above 1 and `FAKE_SWIFT_BIN_PATH`, the folder `swift build --show-bin-path`
/// prints (default `/nonexistent/bin`, which holds no bundle), with `*.xctest` folders in it and a Package.swift whose
/// cached dump names the test targets (`UnitBundles`): the runner then launches each unit bundle through the stand-in `swiftpm-testing-helper` (`FABRIC_TESTING_HELPER`), which records one line per
/// call in `helperLog` (`<bundle><TAB><arguments>`, one write each, as the bundles run at once), writes the event stream it is asked
/// for (the file `FAKE_HELPER_EVENTS_<bundle>` names, otherwise a run without tests) and exits with
/// `FAKE_HELPER_STATUS_<bundle>` (default 0); with `HELPER_SDK_LOG` set it also records there, one line per call, the
/// bundle and the `SDKROOT` it was started with. For a meeting of two bundles, the one whose `FAKE_HELPER_SIGNALS_<bundle>`
/// names a FIFO writes a line into it and the one whose `FAKE_HELPER_AWAITS_<bundle>` names it reads that line, both
/// before writing their streams: a FIFO's opening waits for the other end, so both return only when both run at once.
/// A bundle whose `FAKE_HELPER_ENDS_BUNDLE_<bundle>` names the runner's path ends its bundle as a kill would, before it
/// can give its place back: after any FIFO meeting, the stand-in sends `SIGKILL` to the bundle's shells and watchdog,
/// from the outermost shell inwards so the place holder dies before its child can return. It stops at the runner
/// (the topmost ancestor whose command line holds that path), or exits 125 when it finds no such runner.
/// A bundle whose `FAKE_HELPER_HANGS_<bundle>` names a FIFO is a test process that does not exit by itself, as
/// `FAKE_SWIFT_HANGS` makes `swift test`: once it wrote its stream it records its pid in `hangLog`, appends the journal
/// lines of `FAKE_HELPER_WAITS_<bundle>` to its `FABRIC_PENDING_WAITS`, opens the FIFO for reading, fires its parent
/// watchdog with `SIGUSR1` and reads the FIFO. The test holds the FIFO's only write end and never writes it, so the
/// read blocks until the watchdog stops the stand-in, or, when nothing stops it, until the test closes that end.
///
/// With `FAKE_SWIFT_HANGS` set, `swift test` is a test process that never exits (run-17 package E-WATCHDOG): it records
/// its pid in `hangLog`, copies the per-bundle streams of the folder `FAKE_SWIFT_HANG_STREAMS` into a
/// `swiftpm-test-output-*` folder of its `TMPDIR` as SwiftPM's test processes write them, appends the journal lines
/// of `FAKE_SWIFT_HANG_WAITS` to the runner's `FABRIC_PENDING_WAITS`, ignores `SIGTERM` when the value is
/// `ignoring-term`, fires its parent watchdog with `SIGUSR1` (the alarm, so no test waits for a clock) and then blocks
/// for good opening the FIFO `FAKE_SWIFT_HANG_BLOCK`, which nothing ever writes.
///
/// With `FAKE_SWIFT_STARVES` naming a file that holds a count, `swift test` is a test process the machine starved while
/// the count lasts: it lowers the count, writes the stall watch's verdict file (`FABRIC_STALL_VERDICT`) with the word
/// `FAKE_SWIFT_VERDICT` (`starved` unless set) and then hangs as `FAKE_SWIFT_HANGS` says; once the count is spent it is
/// an ordinary `swift test` whose stream is `FAKE_SWIFT_RERUN_EVENTS`, the runner's rerun of the unfinished tests.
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
    /// One line per call of the stand-in `swiftpm-testing-helper` (a unit bundle's test process).
    let helperLog: URL
    /// One line per `swift test` call, holding the report run's variables it was given.
    let reportEnvironmentLog: URL
    /// One line per call of the stand-in driver assembly script.
    let bundleLog: URL
    /// One line per replacement driver the stand-in `swift test` started, holding its pid.
    let driverLog: URL
    /// One line per hanging stand-in `swift test` (`FAKE_SWIFT_HANGS`) or testing helper (`FAKE_HELPER_HANGS_<bundle>`),
    /// holding its pid.
    let hangLog: URL
    /// One line per call of the stand-in `lsregister`, holding its arguments.
    let lsregisterLog: URL
    /// One line per pause of the runner (`FABRIC_SLEEP`), holding its seconds.
    let sleepLog: URL
    /// One line per call of the stand-in `lsof`, holding its arguments.
    let lsofLog: URL
    /// One line per call of the stand-in `hdiutil`, holding its arguments.
    let hdiutilLog: URL
    /// The volumes the stand-in `mount` lists, one line each in `mount`'s format.
    let mounts: URL
    /// The scripted driver's state folder (`FAKE_DRIVER_STATE`).
    let driverState: URL
    /// The scripted driver: the file `FABRIC_DRIVER_TEST_OVERRIDES` names.
    let driverOverrides: URL
    /// The stand-in LaunchServices registrations, one `identifier<TAB>path` line each.
    let launchServicesDatabase: URL
    /// The `HOME` of the runner.
    let home: URL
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

    /// Runs git in the throwaway repository, or in `directory` (another worktree of it), and returns its output;
    /// a git failure throws, naming the call. Git reads no user or system configuration (``Tooling/gitIsolation``).
    @discardableResult
    func git(_ arguments: [String], in directory: URL? = nil) async throws -> ProcessResult {
        let folder = (directory ?? repositoryRoot).path(percentEncoded: false)
        let result = try await Tooling.run(URL(filePath: "/usr/bin/git"), arguments: ["-C", folder] + arguments)
        guard result.status == 0 else {
            throw ToolingError.scratchSetupFailed("git \(arguments.joined(separator: " ")): \(result.standardError)")
        }
        return result
    }

    /// Builds the throwaway repository.
    static func make() async throws -> RunnerStandIns {
        let scratch = try Tooling.makeScratchDirectory()
        let scripts = scratch.appending(path: "repo/scripts", directoryHint: .isDirectory)
        let bin = scratch.appending(path: "bin", directoryHint: .isDirectory)
        let home = scratch.appending(path: "home", directoryHint: .isDirectory)
        try [scripts, bin, home].forEach { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        for name in ["test.sh", "prebuild.sh", "test-report.py", "test-classes.txt", "test-budgets.txt", "design-shards.txt", "expected-skips.txt"] {
            try FileManager.default.copyItem(at: Tooling.script(name), to: scripts.appending(path: name))
        }
        try FileManager.default.createDirectory(at: scripts.appending(path: "lib"), withIntermediateDirectories: true)
        for name in ["lib/swift-flags.sh", "lib/platform-driver.sh", "lib/run-ended.py", "lib/starved-rerun.py", "lib/gui-bundle.sh", "lib/prebuilt.sh"] {
            try FileManager.default.copyItem(at: Tooling.script(name), to: scripts.appending(path: name))
        }
        // The gui-suite bundle step of `system`, `gui`, `all` and `cost` (scripts/lib/gui-bundle.sh): the real identity
        // listing, and a bundle.sh that assembles nothing, leaves an empty bundle folder where it was asked to and records
        // the call in `ASSEMBLY_LOG` when that is set.
        let packaging = scripts.deletingLastPathComponent().appending(path: "Packaging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: packaging, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: Tooling.repositoryRoot.appending(path: "Packaging/Identity.plist"), to: packaging.appending(path: "Identity.plist"))
        try writeExecutable(
            "#!/bin/sh\n[ -n \"${ASSEMBLY_LOG-}\" ] && echo \"$*\" >> \"$ASSEMBLY_LOG\"\n"
                + "while [ $# -gt 0 ]; do case \"$1\" in --output) mkdir -p \"$2/Fabric.app\"; shift 2 ;; *) shift ;; esac; done\n",
            to: scripts.appending(path: "bundle.sh"))
        let swiftLog = scratch.appending(path: "swift.log")
        let lintLog = scratch.appending(path: "lint.log")
        let environmentLog = scratch.appending(path: "environment.log")
        let eventFieldsLog = scratch.appending(path: "event-fields.log")
        let widthLog = scratch.appending(path: "width.log")
        let benchLog = scratch.appending(path: "bench.log")
        let helperLog = scratch.appending(path: "helper.log")
        let reportEnvironmentLog = scratch.appending(path: "report-environment.log")
        let bundleLog = scratch.appending(path: "bundle.log")
        let driverLog = scratch.appending(path: "driver.log")
        let hangLog = scratch.appending(path: "hang.log")
        let lsregisterLog = scratch.appending(path: "lsregister.log")
        let launchServicesDatabase = scratch.appending(path: "launch-services.tsv")
        let sleepLog = scratch.appending(path: "sleep.log")
        let lsofLog = scratch.appending(path: "lsof.log")
        let hdiutilLog = scratch.appending(path: "hdiutil.log")
        let mounts = scratch.appending(path: "mounts.txt")
        let driverState = scratch.appending(path: "driver-state", directoryHint: .isDirectory)
        let driverOverrides = scratch.appending(path: "driver-overrides.sh")
        try FileManager.default.createDirectory(at: driverState, withIntermediateDirectories: true)
        try writeExecutable(
            """
            #!/bin/sh
            if [ $# -gt 0 ]; then printf '%s\\t%s\\n' "${FABRIC_SCRATCH_PATH-unset}" "$*"; else echo "${FABRIC_SCRATCH_PATH-unset}"; fi \\
                >> "$LINT_LOG"
            \(recordEnvironment("lint"))
            status="${FAKE_LINT_STATUS:-0}"
            case " $* " in *" --rules L6,L49 "*) status="${FAKE_LINT_L6_STATUS:-$status}" ;; esac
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
            case "$*" in *--show-bin-path*) echo "${FAKE_SWIFT_BIN_PATH:-/nonexistent/bin}" ;; esac
            if [[ "$1" == build && "$*" != *--show-bin-path* ]]; then
                # As the build system rewrites its database on every build, even one with nothing to do.
                [[ -n "${FAKE_SWIFT_BUILD_DATABASE-}" ]] && { mkdir -p "$(dirname "$FAKE_SWIFT_BUILD_DATABASE")"; echo "$$" >> "$FAKE_SWIFT_BUILD_DATABASE"; }
                [[ -n "${FAKE_SWIFT_BUILD_STATUS-}" ]] && exit "$FAKE_SWIFT_BUILD_STATUS"
            fi
            if [[ "$1" == test && -n "${FAKE_SWIFT_RESTARTS_DRIVER-}" ]]; then
                source "$FABRIC_DRIVER_TEST_OVERRIDES"
                FAKE_DRIVER_EXIT_AFTER_RESTORES= driver_launch "/stand-in/Fabric Test Driver.app" "$FABRIC_TEST_DRIVER_CHANNEL"
                tail -n 1 "$FAKE_DRIVER_STATE/launches.log" >> "$DRIVER_LOG"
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
            if [[ "$1" == test && -n "${FAKE_SWIFT_STARVES-}" ]]; then
                left="$(cat "$FAKE_SWIFT_STARVES")"
                if [[ "$left" -gt 0 ]]; then
                    echo "$((left - 1))" > "$FAKE_SWIFT_STARVES"
                    verdict="${FAKE_SWIFT_VERDICT:-starved}"
                    { echo "$verdict"; echo "test process stall: $verdict: 3 threads could run; the machine's load was 300.0 on 16 processors"
                      echo "test process stall: tests started and not ended"; echo; } > "$FABRIC_STALL_VERDICT"
                else
                    FAKE_SWIFT_HANGS=""
                    FAKE_SWIFT_EVENTS="$FAKE_SWIFT_RERUN_EVENTS"
                fi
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
                { env | grep -E '^FABRIC_(REPORT|REPORT_DIR|OPT_IN_SUITE|HOST_BIN)=' | sort | paste -s -d '\\t' -; echo; } \\
                    | head -n 1 >> "$REPORT_ENV_LOG"
                echo "${SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED-unset}" >> "$EVENT_FIELDS_LOG"
                echo "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH-unset}" >> "$WIDTH_LOG"
                events="${FAKE_SWIFT_EVENTS-}"
                status="${FAKE_SWIFT_TEST_STATUS:-0}"
                case " $* " in
                    *" --no-parallel "*)
                        events="${FAKE_SWIFT_SERIAL_EVENTS:-$events}"; status="${FAKE_SWIFT_SERIAL_STATUS:-$status}" ;;
                esac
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
            bundle=""; stream=""; previous=""
            for argument; do
                [[ "$previous" == --test-bundle-path ]] && bundle="${argument##*/}"
                [[ "$previous" == --event-stream-output-path ]] && stream="$argument"
                previous="$argument"
            done
            perl -e 'open(my $log, ">>", shift) or exit 1; syswrite($log, join("\\t", @ARGV) . "\\n")' "$HELPER_LOG" "$bundle" "$*"
            if [[ -n "${HELPER_SDK_LOG-}" ]]; then
                perl -e 'open(my $log, ">>", shift) or exit 1; syswrite($log, join("\\t", @ARGV) . "\\n")' "$HELPER_SDK_LOG" "$bundle" "${SDKROOT-unset}"
            fi
            if [[ -n "${HELPER_WIDTH_LOG-}" ]]; then
                perl -e 'open(my $log, ">>", shift) or exit 1; syswrite($log, join("\\t", @ARGV) . "\\n")' "$HELPER_WIDTH_LOG" "$bundle" "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH-unset}"
            fi
            signals="FAKE_HELPER_SIGNALS_$bundle"; awaits="FAKE_HELPER_AWAITS_$bundle"
            events="FAKE_HELPER_EVENTS_$bundle"; status="FAKE_HELPER_STATUS_$bundle"; ends="FAKE_HELPER_ENDS_BUNDLE_$bundle"
            [[ -n "${!signals-}" ]] && echo started > "${!signals}"
            [[ -n "${!awaits-}" ]] && read -r _ < "${!awaits}"
            if [[ -n "${!ends-}" ]]; then
                chain=(); pid="$PPID"
                while [[ "$pid" -gt 1 ]]; do
                    chain+=("$pid"); pid="$(ps -o ppid= -p "$pid" | tr -d ' ')"
                done
                runner=-1
                for index in "${!chain[@]}"; do
                    [[ "$(ps -ww -o command= -p "${chain[$index]}")" == *"${!ends}"* ]] && runner="$index"
                done
                [[ "$runner" -gt 0 ]] || exit 125
                for ((index = runner - 1; index >= 0; index--)); do
                    kill -KILL "${chain[$index]}" || exit 125
                done
                exit 0
            fi
            if [[ -n "$stream" && -n "${!events-}" ]]; then
                cp "${!events}" "$stream"
            elif [[ -n "$stream" ]]; then
                printf '%s\\n' '{"kind":"event","payload":{"instant":{"absolute":1},"kind":"runStarted","messages":[]},"version":"6.4.0"}' \\
                    '{"kind":"event","payload":{"instant":{"absolute":2},"kind":"runEnded","messages":[]},"version":"6.4.0"}' > "$stream"
            fi
            hangs="FAKE_HELPER_HANGS_$bundle"; waits="FAKE_HELPER_WAITS_$bundle"
            if [[ -n "${!hangs-}" ]]; then
                echo "$$" >> "$HANG_LOG"
                [[ -n "${!waits-}" ]] && cat "${!waits}" >> "$FABRIC_PENDING_WAITS"
                exec 3< "${!hangs}"
                kill -USR1 "$PPID"
                read -r _ <&3
                exit 0
            fi
            exit "${!status:-0}"

            """,
            to: bin.appending(path: "swiftpm-testing-helper"))
        try writeExecutable(Self.scriptedDriver, to: driverOverrides)
        try writeExecutable("#!/bin/sh\necho \"$1\" >> \"$SLEEP_LOG\"\n", to: bin.appending(path: "sleep"))
        try writeExecutable("#!/bin/sh\necho \"$*\" >> \"$LSOF_LOG\"\nexit 1\n", to: bin.appending(path: "lsof"))
        try writeExecutable("#!/bin/sh\ncat \"$MOUNTS\" 2>/dev/null\nexit 0\n", to: bin.appending(path: "mount"))
        try writeExecutable(
            """
            #!/bin/bash
            echo "$*" >> "$HDIUTIL_LOG"
            [[ "$1" == detach ]] || exit 1
            point="${@: -1}"
            chflags -R nouchg "$point"
            grep -v -F " on $point (" "$MOUNTS" > "$MOUNTS.next"
            mv "$MOUNTS.next" "$MOUNTS"
            exit 0

            """,
            to: bin.appending(path: "hdiutil"))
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
            helperLog: helperLog, reportEnvironmentLog: reportEnvironmentLog,
            bundleLog: bundleLog, driverLog: driverLog, hangLog: hangLog,
            lsregisterLog: lsregisterLog, sleepLog: sleepLog, lsofLog: lsofLog, hdiutilLog: hdiutilLog, mounts: mounts,
            driverState: driverState, driverOverrides: driverOverrides,
            launchServicesDatabase: launchServicesDatabase, home: home,
            environment: [
                "PATH": path, "SWIFT_LOG": swiftLog.path(),
                "LINT_LOG": lintLog.path(),
                "ENVIRONMENT_LOG": environmentLog.path(percentEncoded: false),
                "EVENT_FIELDS_LOG": eventFieldsLog.path(percentEncoded: false), "BENCH_LOG": benchLog.path(),
                "WIDTH_LOG": widthLog.path(percentEncoded: false),
                "HELPER_LOG": helperLog.path(percentEncoded: false),
                "REPORT_ENV_LOG": reportEnvironmentLog.path(percentEncoded: false),
                "FABRIC_UNIT_BUNDLE_WIDTH": "1",
                "FABRIC_TESTING_HELPER": bin.appending(path: "swiftpm-testing-helper").path(percentEncoded: false),
                "BUNDLE_LOG": bundleLog.path(),
                "DRIVER_LOG": driverLog.path(), "HANG_LOG": hangLog.path(percentEncoded: false), "LSREGISTER_LOG": lsregisterLog.path(percentEncoded: false),
                "LAUNCH_SERVICES_DATABASE": launchServicesDatabase.path(percentEncoded: false),
                "FABRIC_LSREGISTER": bin.appending(path: "lsregister").path(percentEncoded: false),
                "HOME": home.path(percentEncoded: false).trimmingSuffix("/"), "FABRIC_TUWUNEL": bin.appending(path: "tuwunel").path(),
                "FABRIC_PYTHON": bin.appending(path: "python").path(),
                "FABRIC_SLEEP": bin.appending(path: "sleep").path(percentEncoded: false),
                "SLEEP_LOG": sleepLog.path(percentEncoded: false), "LSOF_LOG": lsofLog.path(percentEncoded: false),
                "FABRIC_MOUNT": bin.appending(path: "mount").path(percentEncoded: false),
                "FABRIC_HDIUTIL": bin.appending(path: "hdiutil").path(percentEncoded: false),
                "MOUNTS": mounts.path(percentEncoded: false), "HDIUTIL_LOG": hdiutilLog.path(percentEncoded: false),
                "FABRIC_DRIVER_TEST_OVERRIDES": driverOverrides.path(percentEncoded: false),
                "FAKE_DRIVER_STATE": driverState.path(percentEncoded: false),
            ])
        try await standIns.git(["init", "-q", "-b", "develop"])
        try await standIns.git(["add", "-A"])
        try await standIns.git(["commit", "-q", "-m", "The throwaway repository"])
        return standIns
    }

    /// The scripted platform driver (see the type's comment), sourced by the runner after scripts/lib/platform-driver.sh
    /// and by the stand-in `swift test` that launches a replacement.
    static let scriptedDriver = """
            #!/bin/bash
            # The scripted platform driver of the runner's own tests: scripts/lib/platform-driver.sh's seams, replaced. The runner
            # calls them in subshells, so all state lives in files of FAKE_DRIVER_STATE:
            #   table          the live drivers, one pid per line
            #   ticks.log      one line per tick
            #   signals.log    one `<signal> <pid>` line per signal
            #   launches.log   one pid per launch
            #   driver-<pid>   `<hello said 0|1> <requests handled> <restores answered> <restores before exit or ->`
            #   channel-<pid>  the driver's channel folder
            # A pid is above the highest pid macOS hands out (99998), so none names a real process.
            # FAKE_DRIVER_ACCESSIBILITY, FAKE_DRIVER_JOURNAL (the journal JSON) and FAKE_DRIVER_JOURNAL_PATH (default: the
            # machine-wide journal under HOME) shape the hello; FAKE_DRIVER_RESTORES (a JSON array) answers the n-th restoreAll
            # (default and past its end: restored, nothing remaining); FAKE_DRIVER_EXIT_AFTER_RESTORES, read at launch, makes the
            # driver exit without a word after that many restores; FAKE_DRIVER_MUTE answers nothing (the hello included);
            # FAKE_DRIVER_LINGERS answers quit but stays alive; FAKE_DRIVER_IGNORES_TERM survives SIGTERM.

            fake_driver_drop() {
                grep -vx "$1" "$FAKE_DRIVER_STATE/table" > "$FAKE_DRIVER_STATE/table.next" 2>/dev/null
                mv "$FAKE_DRIVER_STATE/table.next" "$FAKE_DRIVER_STATE/table"
            }

            fake_driver_answer() {
                jq -c --arg id "$2" --argjson by "$1" '{id: $id, result: ., answeredBy: $by}' >> "$3/responses.jsonl"
            }

            driver_launch() {
                local pid
                pid=$(( $(cat "$FAKE_DRIVER_STATE/next-pid" 2>/dev/null || echo 4000000) + 1 ))
                echo "$pid" > "$FAKE_DRIVER_STATE/next-pid"
                echo "$pid" >> "$FAKE_DRIVER_STATE/table"
                echo "$pid" >> "$FAKE_DRIVER_STATE/launches.log"
                printf '%s\\n' "$2" > "$FAKE_DRIVER_STATE/channel-$pid"
                echo "0 $(( $(cat "$2/requests.jsonl" 2>/dev/null | wc -l) )) 0 ${FAKE_DRIVER_EXIT_AFTER_RESTORES:--}" \\
                    > "$FAKE_DRIVER_STATE/driver-$pid"
            }

            driver_alive() {
                grep -qx "$1" "$FAKE_DRIVER_STATE/table" 2>/dev/null
            }

            driver_processes() {
                cat "$FAKE_DRIVER_STATE/table" 2>/dev/null
            }

            driver_signal() {
                local signal="$1" pid; shift
                for pid; do
                    echo "$signal $pid" >> "$FAKE_DRIVER_STATE/signals.log"
                    [[ "$signal" == TERM && -n "${FAKE_DRIVER_IGNORES_TERM-}" ]] || fake_driver_drop "$pid"
                done
            }

            driver_keep_awake() {
                echo "$1" >> "$FAKE_DRIVER_STATE/keep-awake.log"
            }

            driver_tick() {
                local pid
                echo tick >> "$FAKE_DRIVER_STATE/ticks.log"
                for pid in $(cat "$FAKE_DRIVER_STATE/table" 2>/dev/null); do
                    fake_driver_step "$pid"
                done
            }

            # fake_driver_step PID: one step of driver PID: its hello the first time, then an answer to every request written
            # since it started, as the real driver gives them.
            fake_driver_step() {
                local pid="$1" channel hello handled restores exit_after request id path
                channel="$(cat "$FAKE_DRIVER_STATE/channel-$pid")"
                read -r hello handled restores exit_after < "$FAKE_DRIVER_STATE/driver-$pid"
                [[ -z "${FAKE_DRIVER_MUTE-}" ]] || return 0
                if [[ "$hello" == 0 ]]; then
                    path="${FAKE_DRIVER_JOURNAL_PATH:-$HOME/Library/Application Support/Fabric Test Driver/settings-journal.jsonl}"
                    jq -cn --argjson pid "$pid" --arg trust "$FAKE_DRIVER_ACCESSIBILITY" --arg path "$path" \\
                        --argjson journal "$FAKE_DRIVER_JOURNAL" \\
                        '{id: "hello", result: {status: {report: {pid: $pid, accessibility: $trust,
                            instruction: "Grant the stand-in driver.", bundlePath: "/stand-in", journalPath: $path,
                            journal: $journal}}}}' >> "$channel/responses.jsonl"
                    hello=1
                fi
                while IFS= read -r request; do
                    handled=$((handled + 1))
                    id="$(jq -r '.id' <<<"$request")"
                    if jq -e '.command.quit' <<<"$request" >/dev/null; then
                        jq -n '{quitting: {}}' | fake_driver_answer "$pid" "$id" "$channel"
                        echo "$hello $handled $restores $exit_after" > "$FAKE_DRIVER_STATE/driver-$pid"
                        [[ -n "${FAKE_DRIVER_LINGERS-}" ]] || fake_driver_drop "$pid"
                        return 0
                    fi
                    if jq -e '.command.restoreAll' <<<"$request" >/dev/null; then
                        jq -c --argjson n "$restores" '.[$n] // {restored: {report: {restored: [], dropped: [], remaining: []}}}' \\
                            <<<"${FAKE_DRIVER_RESTORES:-[]}" | fake_driver_answer "$pid" "$id" "$channel"
                        restores=$((restores + 1))
                        if [[ "$restores" == "$exit_after" ]]; then
                            echo "$hello $handled $restores $exit_after" > "$FAKE_DRIVER_STATE/driver-$pid"
                            fake_driver_drop "$pid"
                            return 0
                        fi
                    fi
                done < <(tail -n "+$((handled + 1))" "$channel/requests.jsonl" 2>/dev/null)
                echo "$hello $handled $restores $exit_after" > "$FAKE_DRIVER_STATE/driver-$pid"
            }

            """

    /// How many ticks the runner's waits on the scripted driver took.
    func driverTicks() throws -> Int {
        try lines(of: driverState.appending(path: "ticks.log")).count
    }

    /// The signals the runner sent to scripted drivers, `<signal> <pid>` each.
    func driverSignals() throws -> [String] {
        try lines(of: driverState.appending(path: "signals.log"))
    }

    /// The scripted drivers still alive.
    func liveDrivers() throws -> [String] {
        try lines(of: driverState.appending(path: "table"))
    }

    /// The command of every request the runner wrote to the driver channel of its run (`restoreAll`, `quit`), in order.
    func driverRequests() throws -> [String] {
        try channelLines("requests.jsonl").map { line in
            let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let command = object?["command"] as? [String: Any]
            return command?.keys.sorted().joined(separator: ",") ?? ""
        }
    }

    /// The pid that answered each request, in the order of the answers (the hello carries none).
    func driverAnswerers() throws -> [Int] {
        try channelLines("responses.jsonl").compactMap { line in
            let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            return object?["answeredBy"] as? Int
        }
    }

    /// The lines of `name` in the driver channel of the run (`.tools/run/<run>/driver/`); none without a run.
    private func channelLines(_ name: String) throws -> [String] {
        let runs = (try? FileManager.default.contentsOfDirectory(atPath: runRoot.path(percentEncoded: false))) ?? []
        return try runs.sorted().flatMap { try lines(of: runRoot.appending(path: "\($0)/driver/\(name)")) }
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
