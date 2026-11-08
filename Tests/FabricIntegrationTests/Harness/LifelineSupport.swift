import Darwin
import Foundation
import Synchronization
import Testing

@testable import FabricTestHarness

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

    /// `parent` and every process below it, from the kernel's lists of each process's children (no `ps` spawned).
    static func tree(of parent: Int32) -> [Int32] {
        var found: [Int32] = []
        var pending = [parent]
        while let next = pending.popLast() {
            found.append(next)
            pending.append(contentsOf: ProcessForkWatch.children(of: next))
        }
        return found
    }

    /// `wrapped` and every process below it, once each child of `wrapped` has a child of its own: the lifeline
    /// wrapper's reader and the reader's `cat`, for a program that starts no process of its own (every program of the
    /// lifeline self-tests).
    ///
    /// The wrapper forks the reader before it prints a line or replaces itself with the program, so the reader is
    /// listed by the time the test saw the program's line; the reader forks `cat` on its own schedule, which a loaded
    /// machine can delay past that line, so the count waits for the reader's fork as a kernel event.
    static func lifelineTree(of wrapped: Int32) async throws -> [Int32] {
        for reader in ProcessForkWatch.children(of: wrapped) {
            let outcome = await ProcessForkWatch.firstChild(of: reader)
            guard outcome == .forked else {
                throw LifelineStateFailure.readerWithoutChild(outcome)
            }
        }
        return tree(of: wrapped)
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

    /// Starts what a server test starts, through the harness's own launch paths: the stand-in server `standIn`
    /// through `TuwunelLauncher` in `directory` (under its lifeline wrapper, ready once it listens and answered
    /// `/versions`), and two scripted peers through `PythonPeer`, as the nio peer and the fault proxy start. The peers
    /// start side by side: neither needs the other.
    static func startServerAndPeers(standIn: URL, directory: URL) async throws -> StartedProcesses {
        let server = try await StandInServer.launcher(executable: standIn).start(
            configuration: ServerConfiguration(), directory: directory, registrationToken: "lifeline")
        async let first = PythonPeer.launch(name: "lifeline-peer-a", script: "harness/scripted_peer.py")
        async let second = PythonPeer.launch(name: "lifeline-peer-b", script: "harness/scripted_peer.py")
        return StartedProcesses(server: server.process, peers: [try await first, try await second])
    }

    /// Reports every process `started` consists of: the server and the processes below it (its lifeline reader,
    /// which the wrapper starts before it becomes the server, and the reader's `cat`), and the peers.
    static func reportProcesses(of started: StartedProcesses) {
        let processes = LeftoverProcesses.tree(of: started.server.processIdentifier) + started.peers.map(\.process.processIdentifier)
        write(processesPrefix + processes.map(String.init).joined(separator: " "))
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

    /// Writes `line` to standard output at once, so it reaches the parent even if the child dies right after.
    private static func write(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

/// What `CrashingChild.startServerAndPeers(standIn:directory:)` started.
struct StartedProcesses: Sendable {
    /// The server, under its lifeline wrapper.
    let server: ManagedProcess
    /// The peers, on their command pipes.
    let peers: [JSONLinePeer]
}

/// A named pipe nobody writes to, which a lifeline self-test holds a process at: a shell that reads it blocks for as
/// long as the process lives, so whatever the shell would do after the read never happens.
struct NamedPipe: Sendable {
    /// Where the pipe is.
    let location: URL

    /// Creates a named pipe called `name` in `folder` with `mkfifo(1)` (the system call takes a C string, which this
    /// target's strict memory safety keeps to the harness's islands).
    static func make(named name: String, in folder: URL) async throws -> NamedPipe {
        let location = folder.appending(path: name, directoryHint: .notDirectory)
        let made = try await CommandRunner.run("/usr/bin/mkfifo", ["-m", "600", location.path(percentEncoded: false)])
        guard made.status == 0 else {
            throw LifelineStateFailure.pipeUnmade(made.text)
        }
        return NamedPipe(location: location)
    }

    /// The path, single-quoted for a shell line.
    var quoted: String {
        "'" + location.path(percentEncoded: false).replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Where a start of `TuwunelInstance` is stopped by `StartGate`.
enum StartStop: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Once the slot is taken.
    case slotTaken
    /// Once the database is cloned.
    case cloned
    /// Once the server process runs.
    case launched
    /// Once the server logged its address.
    case listening
    /// Once the server answered `/versions`.
    case answered

    /// The test case's name.
    var testDescription: String { rawValue }

    /// Whether the start already launched the server process when it reaches this stop.
    var serverRuns: Bool {
        switch self {
        case .slotTaken, .cloned: false
        case .launched, .listening, .answered: true
        }
    }
}

/// The observer of a start that a lifeline self-test stops at one `StartStop`: it records every step, suspends the
/// start at the stop until the test resumes it, and notes how the server process had ended when the start gave its slot
/// back.
final class StartGate: Sendable {
    /// What the start reached so far and the waits on it.
    private let state = Mutex(StartGateState())
    /// Where the start is held.
    let stop: StartStop

    /// A gate holding a start at `stop`.
    init(stoppingAt stop: StartStop) {
        self.stop = stop
    }

    /// The observer to hand the start.
    var observer: StartPhaseObserver {
        StartPhaseObserver { [self] phase in await reached(phase) }
    }

    /// The steps the start reported, in order.
    var steps: [String] {
        state.withLock { $0.steps }
    }

    /// How the server process had ended when the start gave its slot back; `nil` when it had not ended, or no server
    /// was launched.
    var serverExitAtSlotReturn: ProcessExit? {
        state.withLock { $0.serverExitAtSlotReturn }
    }

    /// Returns once the start is held at the stop.
    func held() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let reachedAlready = state.withLock { state -> Bool in
                guard case .notYet = state.hold else {
                    return true
                }
                state.hold = .notYet(testWaiting: continuation)
                return false
            }
            if reachedAlready {
                continuation.resume()
            }
        }
    }

    /// Lets the held start go on.
    func resume() {
        let held = state.withLock { state -> CheckedContinuation<Void, Never>? in
            defer { state.hold = .released }
            if case .held(let start) = state.hold {
                return start
            }
            return nil
        }
        held?.resume()
    }

    /// Records `phase` and holds the start when it is the stop.
    private func reached(_ phase: StartPhase) async {
        let name: String
        switch phase {
        case .slotTaken: name = "slotTaken"
        case .cloned: name = "cloned"
        case .launched(let process):
            name = "launched"
            state.withLock { $0.server = process }
        case .listening: name = "listening"
        case .answered: name = "answered"
        case .slotReturned:
            name = "slotReturned"
            state.withLock { $0.serverExitAtSlotReturn = $0.server?.exit }
        }
        state.withLock { $0.steps.append(name) }
        guard name == stop.rawValue else {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let outcome = state.withLock { state -> HoldArrival in
                switch state.hold {
                case .notYet(let test):
                    state.hold = .held(start: continuation)
                    return .held(testWaiting: test)
                case .held, .released:
                    return .alreadyReleased
                }
            }
            switch outcome {
            case .held(let test): test?.resume()
            case .alreadyReleased: continuation.resume()
            }
        }
    }
}

/// Where a `StartGate`'s hold of the start is.
private enum StartHold {
    /// The start has not reached the stop; the test may be waiting for it.
    case notYet(testWaiting: CheckedContinuation<Void, Never>?)
    /// The start is held at the stop.
    case held(start: CheckedContinuation<Void, Never>)
    /// The test let the start go on.
    case released
}

/// What the start found when it reached the stop.
private enum HoldArrival {
    /// It is held now; the test's wait, if any, is to be resumed.
    case held(testWaiting: CheckedContinuation<Void, Never>?)
    /// The test already let it go.
    case alreadyReleased
}

/// The mutable part of a `StartGate`.
private struct StartGateState {
    /// The steps reported so far.
    var steps: [String] = []
    /// The server process once launched.
    var server: ManagedProcess?
    /// Its exit when the slot went back.
    var serverExitAtSlotReturn: ProcessExit?
    /// Where the hold of the start is.
    var hold = StartHold.notYet(testWaiting: nil)
}
