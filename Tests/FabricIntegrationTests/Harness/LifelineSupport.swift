import Darwin
import Foundation
import Testing

import FabricTestHarness

/// The processes of a crashed or cancelled test, found from outside the test process that started them.
enum LeftoverProcesses {
    /// The processes holding a file or folder below `folder` open, from `lsof +D`; empty when the folder does not
    /// exist.
    ///
    /// Every process the harness starts writes its standard error to a log in its folder, and so do the
    /// processes those start (the lifeline reader, its `cat` and `sleep`), so a process holding a file below a
    /// test's own folder is one the test started, even after the test process died and nothing else links them.
    static func holding(_ folder: URL) -> Set<Int32> {
        Set(
            lines("/usr/sbin/lsof", ["-t", "+D", folder.path(percentEncoded: false)])
                .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) })
    }

    /// The tuwunel processes running with a configuration below `folder`, from the command lines `ps` lists. The
    /// lifeline wrapper and its reader carry the same arguments behind `/bin/sh -c`, so only a command line that
    /// starts with the tuwunel executable counts.
    static func servers(in folder: URL) -> [Int32] {
        let tuwunel = HarnessEnvironment.current.tuwunel.path(percentEncoded: false) + " "
        let folderPath = folder.path(percentEncoded: false)
        return lines("/bin/ps", ["-axww", "-o", "pid=,command="]).compactMap { line in
            let fields = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard fields.count == 2, fields[1].hasPrefix(tuwunel), fields[1].contains(folderPath) else {
                return nil
            }
            return Int32(fields[0])
        }
    }

    /// `parent` and every process below it, from `pgrep -P`.
    static func tree(of parent: Int32) -> [Int32] {
        [parent] + lines("/usr/bin/pgrep", ["-P", String(parent)]).compactMap { Int32($0) }.flatMap { tree(of: $0) }
    }

    /// Deletes `folder` when `clean` says the test left nothing running in it, unless `FABRIC_KEEP_RUN_DIRS=1`
    /// keeps run folders; the folder of a failure stays, with the logs of what was left.
    static func discard(_ folder: URL, when clean: Bool) {
        guard clean, HarnessEnvironment.runDirectoryRetention == .discard else {
            return
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// A fresh folder named after `name` below the run folder of this process.
    static func freshFolder(_ name: String) throws -> URL {
        let folder = try HarnessEnvironment.current.runDirectory().appending(
            path: "\(name)-\(UUID().uuidString.prefix(8).lowercased())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Runs `executable` with `arguments` to completion and returns the lines of its standard output.
    private static func lines(_ executable: String, _ arguments: [String]) -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
            return []
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }
}

/// What the child process of a crash test does. It dies by `SIGKILL`, never by returning, and reports on
/// standard output what the parent needs to look for afterwards.
enum CrashingChild {
    /// The line prefix of the progress the child reports.
    static let phasePrefix = "PHASE "
    /// The phase that names a failed start, which the parent counts as a failure of its own.
    static let failedPhase = "failed"
    /// The line prefix of the processes the child started, reported just before it kills itself.
    static let processesPrefix = "PROCESSES "

    /// The server variant of the crash test, starting from `database`.
    static func variant(database: DatabaseSource) -> InstanceVariant {
        InstanceVariant(suite: "lifeline", serverName: "crash.test", database: database)
    }

    /// Starts what a server test starts, through the harness's own entry points: a tuwunel instance cloned from
    /// `template` (the parent built it, so the child builds none), a registered user, a nio peer and a fault proxy.
    static func startServerPeerAndProxy(template: URL) async throws -> StartedProcesses {
        let instance = try await TuwunelInstance.start(variant(database: .prebuilt(template)))
        let account = try await instance.registerUser(prefix: "crash")
        let nio = try await NioPeer.start(account: account, homeserver: instance.baseURL)
        let proxy = try await FaultProxy.start(upstream: instance.baseURL)
        return StartedProcesses(instance: instance, nio: nio, proxy: proxy)
    }

    /// Reports every process `started` consists of: the server and the processes below it (its lifeline reader
    /// and the reader's `cat`), the nio peer and the proxy.
    static func reportProcesses(of started: StartedProcesses) {
        let processes =
            LeftoverProcesses.tree(of: started.instance.process.processIdentifier)
            + [started.nio.peer.process.processIdentifier, started.proxy.peer.process.processIdentifier]
        write(processesPrefix + processes.map(String.init).joined(separator: " "))
    }

    /// Launches a server and the two kinds of peer with every log and database in `folder`, one after the other
    /// as a test would, reporting each phase as it begins, and kills this process at `moment`: tuwunel on a fresh
    /// database under its lifeline (as a template build does), then, once it listens, a nio peer and a fault
    /// proxy reading commands.
    ///
    /// The harness's own entry points keep their folders below the run folder of the environment, which an exit
    /// test shares with its parent; these launches keep everything in a folder only this child uses.
    static func launchServerAndPeers(in folder: URL, killingAt moment: KillMoment) async throws -> LaunchedProcesses {
        let environment = HarnessEnvironment.current
        scheduleKill(at: moment, reached: .childStart)
        report(phase: "server")
        let configuration = folder.appending(path: "tuwunel.toml", directoryHint: .notDirectory)
        try minimalConfiguration(database: folder.appending(path: "db", directoryHint: .isDirectory))
            .write(to: configuration, atomically: true, encoding: .utf8)
        let server = try ManagedProcess.launch(
            ProcessSpec(
                name: "tuwunel", executable: environment.tuwunel,
                arguments: ["-c", configuration.path(percentEncoded: false)],
                logFile: folder.appending(path: "tuwunel.log", directoryHint: .notDirectory), input: .lifeline))
        scheduleKill(at: moment, reached: .serverLaunch)
        try await eventually("tuwunel to listen", timeout: .seconds(30)) {
            server.logTail(lines: 400).contains("Listening on")
        }
        report(phase: "peers")
        let nio = try python(script: "nio/peer.py", arguments: [], name: "nio-peer", in: folder)
        scheduleKill(at: moment, reached: .peersLaunch)
        let proxy = try python(
            script: "proxy/fault_proxy.py",
            arguments: [
                "--upstream", "http://127.0.0.1:1", "--clock", "real", "--spec-dir",
                environment.specDirectory.path(percentEncoded: false),
            ],
            name: "fault-proxy", in: folder)
        try await eventually("the proxy to listen", timeout: .seconds(30)) {
            proxy.output.lines.contains { $0.contains("\"listening\"") }
        }
        report(phase: "running")
        return LaunchedProcesses(server: server, nio: nio, proxy: proxy)
    }

    /// Kills this process with `SIGKILL`.
    ///
    /// `kill` can return before a signal sent to the own process takes it down: another thread may receive it
    /// while the caller runs on. A caller that went on to return from the exit test would make Swift Testing end
    /// the child with `EXIT_SUCCESS`, which on a loaded machine sometimes beats the signal, so the caller blocks
    /// here instead.
    static func killItselfNow() -> Never {
        kill(getpid(), SIGKILL)
        while true {
            pause()
        }
    }

    /// Waits for the kill that `launchServerAndPeers(in:killingAt:)` scheduled, holding `launched` so nothing
    /// stops before the kill (a released process closes its lifeline).
    static func waitForTheKill(holding launched: LaunchedProcesses) async -> Never {
        while true {
            withExtendedLifetime(launched) {}
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    /// Reports that launching failed with `error`; the child then kills itself at once, since the moment it was
    /// to die at may never come.
    static func report(failure error: any Error) {
        write(phasePrefix + failedPhase + " \(error)")
    }

    /// The phases a child reported in `output`, in order.
    static func phases(in output: String) -> [String] {
        output.split(separator: "\n").filter { $0.hasPrefix(phasePrefix) }
            .map { String($0.dropFirst(phasePrefix.count)) }
    }

    /// The processes a child reported in `output`, if it reported them.
    static func processes(in output: String) -> [Int32]? {
        output.split(separator: "\n").first { $0.hasPrefix(processesPrefix) }
            .map { $0.dropFirst(processesPrefix.count).split(separator: " ").compactMap { Int32($0) } }
    }

    /// The fewest keys a tuwunel needs to start on a fresh database in `database` and listen on a free port.
    static func minimalConfiguration(database: URL) -> String {
        """
        [global]
        server_name = "lifeline.test"
        database_path = "\(database.path(percentEncoded: false))"
        address = ["127.0.0.1"]
        port = 0
        allow_federation = false
        startup_netburst = false
        media_startup_check = false
        rocksdb_direct_io = false
        db_pool_workers = 4
        db_pool_max_workers = 8
        rocksdb_parallelism_threads = 2
        log = "warn,tuwunel_router::serve=info"
        log_colors = false

        """
    }

    /// Kills this process with `SIGKILL` `moment.milliseconds` after `anchor`, from a thread of its own, when
    /// `moment` counts from `anchor`.
    private static func scheduleKill(at moment: KillMoment, reached anchor: KillAnchor) {
        guard moment.anchor == anchor else {
            return
        }
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: Double(moment.milliseconds) / 1000)
            killItselfNow()
        }
    }

    /// Launches the Python counterpart `script` (below `Tests/Peers`) as `PythonPeer` does, logging to `folder`.
    private static func python(
        script: String, arguments: [String], name: String, in folder: URL
    ) throws(HarnessFailure) -> ManagedProcess {
        let environment = HarnessEnvironment.current
        return try ManagedProcess.launch(
            ProcessSpec(
                name: name, executable: environment.python,
                arguments: [environment.peersDirectory.appending(path: script).path(percentEncoded: false)] + arguments,
                environment: [
                    "PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": folder.path(percentEncoded: false),
                ],
                logFile: folder.appending(path: "\(name).log", directoryHint: .notDirectory), input: .commands,
                output: .lines))
    }

    /// Reports that the child begins `phase`.
    private static func report(phase: String) {
        write(phasePrefix + phase)
    }

    /// Writes `line` to standard output at once, so it reaches the parent even if the child dies right after.
    private static func write(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

/// What `CrashingChild.startServerPeerAndProxy()` started.
struct StartedProcesses: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The nio peer, signed in on the server.
    let nio: NioPeer
    /// The proxy in front of the server.
    let proxy: FaultProxy
}

/// What `CrashingChild.launchServerAndPeers(in:killingAt:)` launched.
struct LaunchedProcesses: Sendable {
    /// tuwunel, under its lifeline.
    let server: ManagedProcess
    /// The nio peer, waiting for commands.
    let nio: ManagedProcess
    /// The fault proxy, waiting for commands.
    let proxy: ManagedProcess
}

/// When the child of `LifelineTests.killedTestLeavesNoProcessWhateverItWasDoing` dies: some milliseconds after
/// one of the moments of its launch sequence.
struct KillMoment: Codable, Sendable, CustomTestStringConvertible {
    /// The moment the delay counts from.
    let anchor: KillAnchor
    /// The delay after `anchor`.
    let milliseconds: Int

    /// The moment in test output, such as `serverLaunch+5ms`.
    var testDescription: String {
        "\(anchor.rawValue)+\(milliseconds)ms"
    }
}

/// A moment of the crashing child's launch sequence.
enum KillAnchor: String, Codable, Sendable {
    /// The child began the exit test's body.
    case childStart
    /// `ManagedProcess.launch` of tuwunel returned.
    case serverLaunch
    /// `ManagedProcess.launch` of the nio peer returned.
    case peersLaunch
}
