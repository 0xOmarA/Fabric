import Foundation

/// A throwaway repository holding the real `scripts/test.sh` next to stand-ins for everything it calls, so the runner's
/// own logic is tested without building, linting or touching the Mac.
///
/// `swift` records every invocation in `swiftLog`, and again in `allocatorLog` behind the `MallocSpaceEfficient` it was
/// launched with (`unset` without one; `<value><TAB><arguments>`), `scripts/lint.sh` records the build folder it was given in
/// `lintLog`, both record the temporary folders they were given in `environmentLog` (`<tool><TAB><TMPDIR><TAB>
/// <FABRIC_TEST_SCRATCH_ROOT><TAB><whether both folders existed><TAB><whether descriptor 9 is the run lock>`),
/// `scripts/bench.sh` records its arguments in `benchLog`, and the fetch, tuwunel and Python stand-ins succeed. For the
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
/// Support never touches the real one.
struct RunnerStandIns {
    /// Scratch folder removed by the caller.
    let scratch: URL
    /// The runner under test.
    let runner: URL
    /// One line per `swift` invocation, written by the stand-in compiler driver.
    let swiftLog: URL
    /// One line per `swift` invocation with the allocator mode variable it was launched with.
    let allocatorLog: URL
    /// One line per lint run, holding the build folder the lint script was given.
    let lintLog: URL
    /// One line per `swift` or lint call, holding the temporary folders it was given and whether they existed.
    let environmentLog: URL
    /// One line per run of the stand-in benchmark gate, holding its arguments.
    let benchLog: URL
    /// One line per call of the stand-in driver assembly script.
    let bundleLog: URL
    /// One line per replacement driver the stand-in `swift test` started, holding its pid.
    let driverLog: URL
    /// One line per call of the stand-in `lsregister`, holding its arguments.
    let lsregisterLog: URL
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

    /// Builds the throwaway repository.
    static func make() throws -> RunnerStandIns {
        let scratch = try Tooling.makeScratchDirectory()
        let scripts = scratch.appending(path: "repo/scripts", directoryHint: .isDirectory)
        let bin = scratch.appending(path: "bin", directoryHint: .isDirectory)
        let home = scratch.appending(path: "home", directoryHint: .isDirectory)
        try [scripts, bin, home].forEach { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        try FileManager.default.copyItem(at: Tooling.script("test.sh"), to: scripts.appending(path: "test.sh"))
        let swiftLog = scratch.appending(path: "swift.log")
        let allocatorLog = scratch.appending(path: "allocator.log")
        let lintLog = scratch.appending(path: "lint.log")
        let environmentLog = scratch.appending(path: "environment.log")
        let benchLog = scratch.appending(path: "bench.log")
        let bundleLog = scratch.appending(path: "bundle.log")
        let driverLog = scratch.appending(path: "driver.log")
        let lsregisterLog = scratch.appending(path: "lsregister.log")
        let launchServicesDatabase = scratch.appending(path: "launch-services.tsv")
        try writeExecutable(
            "#!/bin/sh\necho \"${FABRIC_SCRATCH_PATH-unset}\" >> \"$LINT_LOG\"\n\(recordEnvironment("lint"))",
            to: scripts.appending(path: "lint.sh"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: scripts.appending(path: "fetch-webrtc.sh"))
        try writeExecutable("#!/bin/sh\necho \"$*\" >> \"$BENCH_LOG\"\n", to: scripts.appending(path: "bench.sh"))
        try writeExecutable(
            "#!/bin/sh\necho \"$*\" >> \"$BUNDLE_LOG\"\necho \"/stand-in/Fabric Test Driver.app\"\n",
            to: scripts.appending(path: "bundle-test-driver.sh"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: bin.appending(path: "tuwunel"))
        try writeExecutable(
            "#!/bin/sh\ncase \"$*\" in *importlib.metadata*) echo 2.3.0 ;; esac\nexit 0\n", to: bin.appending(path: "python"))
        try writeExecutable(
            """
            #!/bin/bash
            echo "$*" >> "$SWIFT_LOG"
            printf '%s\t%s\n' "${MallocSpaceEfficient-unset}" "$*" >> "$ALLOCATOR_LOG"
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
        let path = "\(bin.path()):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"
        return RunnerStandIns(
            scratch: scratch, runner: scripts.appending(path: "test.sh"), swiftLog: swiftLog, allocatorLog: allocatorLog,
            lintLog: lintLog,
            environmentLog: environmentLog, benchLog: benchLog, bundleLog: bundleLog, driverLog: driverLog,
            lsregisterLog: lsregisterLog, launchServicesDatabase: launchServicesDatabase, home: home,
            environment: [
                "PATH": path, "SWIFT_LOG": swiftLog.path(), "ALLOCATOR_LOG": allocatorLog.path(percentEncoded: false),
                "LINT_LOG": lintLog.path(),
                "ENVIRONMENT_LOG": environmentLog.path(percentEncoded: false), "BENCH_LOG": benchLog.path(),
                "BUNDLE_LOG": bundleLog.path(),
                "DRIVER_LOG": driverLog.path(), "LSREGISTER_LOG": lsregisterLog.path(percentEncoded: false),
                "LAUNCH_SERVICES_DATABASE": launchServicesDatabase.path(percentEncoded: false),
                "FABRIC_LSREGISTER": bin.appending(path: "lsregister").path(percentEncoded: false),
                "HOME": home.path(percentEncoded: false).trimmingSuffix("/"), "FABRIC_TUWUNEL": bin.appending(path: "tuwunel").path(),
                "FABRIC_PYTHON": bin.appending(path: "python").path(),
            ])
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
