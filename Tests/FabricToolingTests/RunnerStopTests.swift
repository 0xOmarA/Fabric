import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A stopped `scripts/test-target.sh` run (the machine limiter cancelling or timing out the job: SIGTERM to the job's
/// process group) ends its test process before it deletes the run folder, and leaves nothing running. On 2026-11-15 a
/// cancelled run's test process, which `scripts/lib/stall-stop.py` starts in a session of its own, went on alone after
/// the script had deleted its temporary folder: every store it held failed, a retry line repeated past the log guard's
/// limit, and the guard's report to the closed standard error aborted it with a crash report.
///
/// The run is the real script and stopper in a throwaway repository, with stand-ins for `swift`, `xcrun` and the
/// test helper. The stand-in helper records its pid, and on SIGTERM records that it got it, waits for the driver's word
/// on a FIFO, then records whether its `TMPDIR` (a folder of the run) still exists, and exits. The driver
/// (`driver.py`, which does every waiting with a bound so the test itself never waits on a clock) starts the script
/// in a process group of its own, sends SIGTERM to that group once the helper runs, and reports what it saw.
@Suite(.scratchDirectory)
struct RunnerStopTests {
    /// The stand-in test helper. Its wait for the driver's word opens the FIFO again until a read succeeds: the stop also
    /// ends its background `sleep`, whose SIGCHLD can interrupt the open, and a wait that gave up there let the stand-in
    /// end before the driver looked (6 runs in 20 under load on 2026-11-17, the candidate's failure of 2026-11-16). It
    /// sets its trap before it writes its pid: the driver stops the run as soon as the pid is there, and a SIGTERM between
    /// the pid and the trap ended the stand-in unrecorded (the whole unit run of 2026-11-27, 1127-104625-420b).
    static let helper = """
        #!/bin/bash
        trap 'echo term > "$PROBE/term"; until read -r word < "$PROBE/release"; do :; done; if [ -d "$TMPDIR" ]; then echo present; else echo gone; fi > "$PROBE/folder"; exit 143' TERM
        echo $$ > "$PROBE/helper.pid"
        while :; do sleep 1 & wait $!; done

        """

    /// The stand-in `swift`: every build succeeds, and `--show-bin-path` names the planted products.
    static let swift = """
        #!/bin/bash
        case " $* " in *" --show-bin-path "*) echo "$FAKE_BIN" ;; esac
        exit 0

        """

    /// The stand-in `xcrun`.
    static let xcrun = """
        #!/bin/bash
        case "$1" in --find) echo "$FAKE_TOOLS/swift" ;; *) echo "$FAKE_TOOLS" ;; esac

        """

    /// Starts the run, stops it as the limiter does, and prints `key=value` lines: `helper` (the stand-in started),
    /// `stopped` (it got the SIGTERM), `runnerWaited` (the script was still running while its test process stopped),
    /// `whenStopped` (at that moment: the script's status, whether the stopper and the helper ran, the term file's age),
    /// `folder` (what the helper saw of its TMPDIR as it ended), `status` (the script's exit), `helperLeft` (the helper
    /// still running after the script ended), `runFoldersLeft`. Anything it started that is left is killed at the end.
    static let driver = #"""
        import os, signal, subprocess, sys, time
        root, probe = sys.argv[1], sys.argv[2]
        def until(check, bound):
            end = time.monotonic() + bound
            while time.monotonic() < end:
                if check():
                    return True
                time.sleep(0.02)
            return check()
        def alive(pid):
            try:
                os.kill(pid, 0)
                return True
            except ProcessLookupError:
                return False
        run = subprocess.Popen(["/bin/bash", "scripts/test-target.sh", "PlantedTests"], cwd=root, start_new_session=True,
                               stdout=open(os.path.join(probe, "run.log"), "w"), stderr=subprocess.STDOUT)
        pidfile = os.path.join(probe, "helper.pid")
        started = until(lambda: os.path.exists(pidfile) and open(pidfile).read().strip(), 60)
        print(f"helper={'yes' if started else 'no'}")
        helper = int(open(pidfile).read()) if started else 0
        os.killpg(run.pid, signal.SIGTERM)
        stopped = until(lambda: os.path.exists(os.path.join(probe, "term")), 30)
        print(f"stopped={'yes' if stopped else 'no'}")
        early = run.poll()
        stopper = subprocess.run(["/usr/bin/pgrep", "-f", os.path.join(root, "scripts", "lib", "stall-stop.py")],
                                 capture_output=True, text=True).stdout.split()
        term_age = time.time() - os.path.getmtime(os.path.join(probe, "term")) if stopped else -1
        print(f"runnerWaited={'yes' if early is None else 'no'}")
        print(f"whenStopped=script status {early}, stopper {'running' if stopper else 'ended'}, "
              f"helper {'running' if helper and alive(helper) else 'ended'}, term written {term_age:.2f} s before")
        if stopped:
            def release():
                try:
                    descriptor = os.open(os.path.join(probe, "release"), os.O_WRONLY | os.O_NONBLOCK)
                except OSError:
                    return False
                os.write(descriptor, b"go\n")
                os.close(descriptor)
                return True
            until(release, 30)
        ended = until(lambda: run.poll() is not None, 30)
        folder = os.path.join(probe, "folder")
        until(lambda: os.path.exists(folder) or not stopped, 10)
        print(f"folder={open(folder).read().strip() if os.path.exists(folder) else 'unrecorded'}")
        print(f"status={run.returncode if ended else 'running'}")
        print(f"helperLeft={'yes' if helper and alive(helper) else 'no'}")
        tmp = os.path.join(root, ".build", "test-tmp")
        print(f"runFoldersLeft={len(os.listdir(tmp)) if os.path.isdir(tmp) else 0}")
        for pid in [helper] if helper else []:
            if alive(pid):
                os.killpg(pid, signal.SIGKILL) if os.getpgid(pid) == pid else os.kill(pid, signal.SIGKILL)
        if not ended:
            os.killpg(run.pid, signal.SIGKILL)
        """#

    /// SIGTERM to the run's process group reaches the test process through the stopper, the script waits for it to end
    /// before deleting the run folder, and nothing of the run is left running.
    @Test func aStoppedRunEndsItsTestProcessBeforeDeletingItsFolder() async throws {
        // Arrange
        let files = FileManager.default
        let root = try TestScratch.newFolder(named: "stopped-run")
        let probe = try TestScratch.newFolder(named: "probe")
        let tools = try TestScratch.newFolder(named: "tools")
        let products = try TestScratch.newFolder(named: "products")
        let bundle = products.appending(path: "PlantedTests.xctest/Contents/MacOS", directoryHint: .isDirectory)
        try files.createDirectory(at: bundle, withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(path: "scripts/lib", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(path: "Tests/PlantedTests", directoryHint: .isDirectory), withIntermediateDirectories: true)
        for name in ["test-target.sh", "lib/stall-stop.py", "lib/run-ended.py"] {
            try files.copyItem(at: Tooling.script(name), to: root.appending(path: "scripts/\(name)"))
        }
        let executables = [
            (tools.appending(path: "swift"), Self.swift), (tools.appending(path: "xcrun"), Self.xcrun),
            (tools.appending(path: "helper"), Self.helper), (bundle.appending(path: "PlantedTests"), "#!/bin/sh\n"),
        ]
        for (file, text) in executables {
            try text.write(to: file, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path(percentEncoded: false))
        }
        try Self.driver.write(to: probe.appending(path: "driver.py"), atomically: true, encoding: .utf8)
        let fifo = try await Tooling.run(URL(filePath: "/usr/bin/mkfifo"), arguments: [probe.appending(path: "release").path(percentEncoded: false)])
        try #require(fifo.status == 0, "mkfifo: \(fifo.standardError)")
        let environment = [
            "PATH": "\(tools.path(percentEncoded: false)):/usr/bin:/bin", "FABRIC_TESTING_HELPER": tools.appending(path: "helper").path(percentEncoded: false),
            "PROBE": probe.path(percentEncoded: false), "FAKE_BIN": products.path(percentEncoded: false), "FAKE_TOOLS": tools.path(percentEncoded: false),
            "FABRIC_STALL_STOP_GRACE_SECONDS": "20",
        ]

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", probe.appending(path: "driver.py").path(percentEncoded: false), root.path(percentEncoded: false), probe.path(percentEncoded: false)],
            environment: environment)
        let seen = Dictionary(
            result.standardOutput.split(separator: "\n").compactMap { line -> (String, String)? in
                let parts = line.split(separator: "=", maxSplits: 1)
                return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
            }, uniquingKeysWith: { _, last in last })
        let log = (try? String(contentsOf: probe.appending(path: "run.log"), encoding: .utf8)) ?? ""

        // Assert
        #expect(result.status == 0, "driver: \(result.standardError)")
        #expect(seen["helper"] == "yes", "the stand-in test helper never started: \(log)")
        #expect(seen["stopped"] == "yes", "the SIGTERM to the run's group never reached the test process: \(log)")
        #expect(seen["runnerWaited"] == "yes", "the script ended while its test process was still stopping: \(seen["whenStopped"] ?? "")")
        #expect(seen["folder"] == "present", "the test process's TMPDIR as it ended: \(seen["folder"] ?? "unrecorded")")
        #expect(seen["status"] == "143", "the script's exit: \(seen["status"] ?? "unrecorded"): \(log)")
        #expect(seen["helperLeft"] == "no", "the test process outlived its run")
        #expect(seen["runFoldersLeft"] == "0", "run folders left: \(seen["runFoldersLeft"] ?? "unrecorded")")
    }
}
