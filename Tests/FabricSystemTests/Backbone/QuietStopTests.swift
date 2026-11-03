import Darwin
import FabricCore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// `QuietStop`, which BB-A2 and PN-S34 freeze an owner with before another host of the root starts: a process frozen
/// inside a write transaction would make that host's first transaction (or its startup's open of `agent.sqlite`) end
/// `busy`, so the stop must never leave a lock holder frozen. The holder here is the system's `sqlite3`, a process that
/// takes and lets go of a database's write lock exactly when the test says and reports each step on its standard output,
/// which the test waits for; so the outcome does not depend on when `SIGSTOP` lands, and nothing waits on time (the stop
/// itself waits for a held database in a `sqlite3` of its own, which returns when the holder lets go).
@Suite(.scratchDirectory)
struct QuietStopTests {
    /// A process stopped inside its write transaction is never left frozen: the stop finds the lock held, lets the
    /// process run again (it is running when the stop says so), waits until it lets go of the lock, and then freezes
    /// it, with every lock free while it is stopped.
    @Test func holderInsideItsWriteTransactionRunsOnAndIsFrozenOnceItLetsGo() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "quiet-stop-kept")
        let holder = try await WriteLockHolder.start(in: folder)
        try await holder.take()
        let locks = HostLocks(databases: [holder.database], fileLocks: [folder.appending(path: "app.lock", directoryHint: .notDirectory)])
        let (found, finding) = AsyncStream<String>.makeStream()

        // Act
        let stopping = Task {
            await StopAttempt.run {
                try await QuietStop.stop(holder.controller, holdingNone: locks, folder: folder) { finding.yield($0.lastPathComponent) }
            }
        }
        let firstHeld = await found.first { _ in true }
        let statusWhileHeld = ProcessStatus.of(holder.controller.process.processIdentifier)
        try await holder.letGo()
        let stop = await stopping.value
        let status = ProcessStatus.of(holder.controller.process.processIdentifier)
        let freeWhileFrozen = try QuietStop.noneHeld(locks)
        try await holder.end()

        // Assert
        #expect(firstHeld == "held.sqlite")
        #expect(statusWhileHeld == .running)
        #expect(stop == .stopped)
        #expect(status == .stopped)
        #expect(freeWhileFrozen)
    }

    /// A process found holding a lock file at every stop is left running: after its attempts the stop refuses, naming
    /// the process and the file, and the process runs (here the lock is the test's own `flock`, which never ends).
    @Test func holderOfALockFileAtEveryStopIsLeftRunningAndRefused() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "quiet-stop-file")
        let holder = try await WriteLockHolder.start(in: folder)
        let roleLock = folder.appending(path: "app.lock", directoryHint: .notDirectory)
        try Data().write(to: roleLock)
        let handle = try FileHandle(forReadingFrom: roleLock)
        let locked = flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0
        let locks = HostLocks(databases: [holder.database], fileLocks: [roleLock])
        let held = Mutex(0)

        // Act
        let stop = await StopAttempt.run {
            try await QuietStop.stop(holder.controller, holdingNone: locks, folder: folder, attempts: 3) { _ in held.withLock { $0 += 1 } }
        }
        let status = ProcessStatus.of(holder.controller.process.processIdentifier)
        flock(handle.fileDescriptor, LOCK_UN)
        try handle.close()
        try await holder.end()

        // Assert
        #expect(locked)
        #expect(stop == .refused(.holdsLock("sqlite3-holder", "app.lock")))
        #expect(held.withLock { $0 } == 3)
        #expect(status == .running)
    }

    /// A process that let go of the write lock is frozen: the stop returns with the process stopped and every lock free
    /// while it is.
    @Test func holderThatLetGoOfTheWriteLockIsFrozenWithEveryLockFree() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "quiet-stop-released")
        let holder = try await WriteLockHolder.start(in: folder)
        try await holder.take()
        let heldBefore = try DatabaseWriteLock.writeIsRefused(holder.database)
        try await holder.letGo()
        let locks = HostLocks(databases: [holder.database], fileLocks: [folder.appending(path: "app.lock", directoryHint: .notDirectory)])

        // Act
        let stop = await StopAttempt.run { try await QuietStop.stop(holder.controller, holdingNone: locks, folder: folder) }
        let status = ProcessStatus.of(holder.controller.process.processIdentifier)
        let freeWhileFrozen = try QuietStop.noneHeld(locks)
        try await holder.end()

        // Assert
        #expect(heldBefore)
        #expect(stop == .stopped)
        #expect(status == .stopped)
        #expect(freeWhileFrozen)
    }

    /// A `flock` on the role lock file by another open file description (as the app's `LOCK_EX` or the agent's momentary
    /// `LOCK_SH` probe) counts as held, and the file counts as free once it is released.
    @Test
    func roleLockHeldByAnotherOpenCountsAsHeld() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "quiet-stop-role-lock")
        let roleLock = folder.appending(path: "app.lock", directoryHint: .notDirectory)
        try Data().write(to: roleLock)
        let handle = try FileHandle(forReadingFrom: roleLock)
        let locks = HostLocks(databases: [], fileLocks: [roleLock])
        let locked = flock(handle.fileDescriptor, LOCK_SH | LOCK_NB) == 0

        // Act
        let freeWhileHeld = try QuietStop.noneHeld(locks)
        flock(handle.fileDescriptor, LOCK_UN)
        let freeAfterRelease = try QuietStop.noneHeld(locks)
        try handle.close()

        // Assert
        #expect(locked)
        #expect(!freeWhileHeld)
        #expect(freeAfterRelease)
    }

    /// The locks an owner is frozen outside of include the shared host keychain's file lock: an owner frozen inside the
    /// custody mirror's keychain write would leave the next host's sealing-key read pending for good, so a root whose
    /// `host-keychain.json.lock` another open holds counts as held, and as free once it is released.
    @Test
    func sharedKeychainLockHeldByTheOwnerCountsAsHeld() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "quiet-stop-keychain-lock")
        let keychainLock = root.appending(path: "host-keychain.json.lock", directoryHint: .notDirectory)
        try Data().write(to: keychainLock)
        let handle = try FileHandle(forReadingFrom: keychainLock)
        let locks = QuietStop.locks(of: try AccountKey("0123456789abcdef0123456789abcdef"), root: root)
        let locked = flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0

        // Act
        let freeWhileHeld = try QuietStop.noneHeld(locks)
        flock(handle.fileDescriptor, LOCK_UN)
        let freeAfterRelease = try QuietStop.noneHeld(locks)
        try handle.close()

        // Assert
        #expect(locked)
        #expect(!freeWhileHeld)
        #expect(freeAfterRelease)
    }
}

/// The system's `sqlite3` on a fresh WAL database under a controller the test can stop and resume: it takes the write
/// lock (`BEGIN IMMEDIATE`) and lets go of it (`ROLLBACK`) when told, and after each step prints a line of its own on
/// standard output, which the shell flushes after every statement, so the test waits for that line and never polls.
/// `-bail` ends it at its first failed statement, so a step that failed ends its output instead of printing its line.
private struct WriteLockHolder {
    /// The `sqlite3` process.
    let controller: ProcessController
    /// The database whose write lock it takes.
    let database: URL

    /// Creates a WAL database with one table in `folder` and starts `sqlite3` on it, holding no lock, once it printed
    /// that it runs.
    static func start(in folder: URL) async throws -> WriteLockHolder {
        let database = folder.appending(path: "held.sqlite", directoryHint: .notDirectory)
        let controller = try ProcessController.launch(
            ProcessSpec(
                name: "sqlite3-holder", executable: URL(filePath: "/usr/bin/sqlite3"),
                arguments: ["-bail", database.path(percentEncoded: false)],
                logFile: folder.appending(path: "sqlite3-holder.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let holder = WriteLockHolder(controller: controller, database: database)
        try await holder.step(["PRAGMA journal_mode = WAL;", "CREATE TABLE t (x);"], reporting: "ready")
        return holder
    }

    /// Takes the database's write lock and returns once the holder holds it.
    func take() async throws {
        try await step(["BEGIN IMMEDIATE;"], reporting: "locked")
    }

    /// Lets go of the write lock and returns once the holder holds no lock.
    func letGo() async throws {
        try await step(["ROLLBACK;"], reporting: "released")
    }

    /// Ends the holder as its lifeline does: resumed if it is stopped, its input closed (the shell rolls back and exits at
    /// the end of its input), and its exit awaited.
    func end() async throws {
        if ProcessStatus.of(controller.process.processIdentifier) == .stopped {
            try await controller.resume()
        }
        controller.process.closeInput()
        _ = await controller.process.exited()
    }

    /// Sends `statements`, then has the holder print `marker`, and returns once it did; an end of its output before
    /// the marker (a statement failed) fails with the holder's exit.
    private func step(_ statements: [String], reporting marker: String) async throws {
        for statement in statements + ["SELECT '\(marker)';"] {
            try controller.process.send(line: statement)
        }
        let process = controller.process
        let printed = await PendingWaits.shared.awaiting("sqlite3-holder to print \(marker)") {
            for await line in process.lines where line.trimmingCharacters(in: .whitespaces) == marker {
                return true
            }
            return false
        }
        guard printed else {
            throw HarnessFailure.processExited(name: process.name, exit: await process.exited(), logTail: process.logTail(lines: 20))
        }
    }
}

/// How a `QuietStop.stop` call ended.
private enum StopAttempt: Equatable {
    /// It returned with the process frozen.
    case stopped
    /// It refused, the process running again.
    case refused(QuietStopFailure)
    /// It failed otherwise (described).
    case failed(String)

    /// Runs `stop` and names how it ended.
    static func run(_ stop: () async throws -> Void) async -> StopAttempt {
        do {
            try await stop()
            return .stopped
        } catch let failure as QuietStopFailure {
            return .refused(failure)
        } catch {
            return .failed(String(describing: error))
        }
    }
}
