import Darwin
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `QuietStop`, which PN-S34, BB-A2, BB-A3, BB-A11 and C55 use to freeze an owner before another host of the root
/// starts: a process frozen inside a write transaction would make that host's first transaction (or its startup's
/// open of `agent.sqlite`) end `busy`, so the stop must never leave a lock holder frozen. The holder here is the
/// system's `sqlite3` inside `BEGIN IMMEDIATE`, a process that keeps the write lock for as long as the test wants,
/// so the outcome does not depend on when `SIGSTOP` lands.
@Suite(.serialized, .scratchDirectory)
struct QuietStopTests {
    /// A process that keeps a database's write lock through the whole timeout is never left frozen: the stop throws,
    /// and the process runs and still holds the lock (a plain `SIGSTOP` would return with it frozen inside the
    /// transaction).
    @Test(.timeLimit(.minutes(1)))
    func holderThatKeepsTheWriteLockIsNeverLeftFrozen() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "quiet-stop-kept")
        let holder = try await WriteLockHolder.start(in: folder)
        let locks = HostLocks(databases: [holder.database], roleLock: folder.appending(path: "app.lock", directoryHint: .notDirectory))

        // Act
        let stop = await StopAttempt.run { try await QuietStop.stop(holder.controller, holdingNone: locks, timeout: .seconds(2)) }
        let status = ProcessStatus.of(holder.controller.process.processIdentifier)
        let stillHeld = try DatabaseWriteLock.writeIsRefused(holder.database)
        _ = try await holder.controller.kill()

        // Assert
        #expect(stop == .timedOut)
        #expect(status == .running)
        #expect(stillHeld)
    }

    /// A process that releases the write lock while the stop retries is frozen once it no longer holds it: the stop
    /// returns with the process stopped and every lock free.
    @Test(.timeLimit(.minutes(2)))
    func holderIsFrozenOnlyAfterItReleasesTheWriteLock() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "quiet-stop-released")
        let holder = try await WriteLockHolder.start(in: folder)
        let locks = HostLocks(databases: [holder.database], roleLock: folder.appending(path: "app.lock", directoryHint: .notDirectory))
        let heldBefore = try DatabaseWriteLock.writeIsRefused(holder.database)

        // Act
        let stopping = Task { try await QuietStop.stop(holder.controller, holdingNone: locks, timeout: .seconds(60)) }
        try holder.controller.process.send(line: "ROLLBACK;")
        try await stopping.value
        let status = ProcessStatus.of(holder.controller.process.processIdentifier)
        let freeWhileFrozen = try QuietStop.noneHeld(locks)
        _ = try await holder.controller.kill()

        // Assert
        #expect(heldBefore)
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
        let locks = HostLocks(databases: [], roleLock: roleLock)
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
}

/// The system's `sqlite3` holding the write lock of a fresh database (`BEGIN IMMEDIATE`) until it reads `ROLLBACK;` or
/// is killed, under a controller the test can stop and resume.
private struct WriteLockHolder {
    /// The `sqlite3` process.
    let controller: ProcessController
    /// The database whose write lock it holds.
    let database: URL

    /// Creates a database in `folder` and starts `sqlite3` holding its write lock, returning once a second `sqlite3`
    /// is refused a write transaction.
    static func start(in folder: URL) async throws -> WriteLockHolder {
        let database = folder.appending(path: "held.sqlite", directoryHint: .notDirectory)
        let controller = try ProcessController.launch(
            ProcessSpec(
                name: "sqlite3-holder", executable: URL(filePath: "/usr/bin/sqlite3"), arguments: [database.path(percentEncoded: false)],
                logFile: folder.appending(path: "sqlite3-holder.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        try controller.process.send(line: "PRAGMA journal_mode = WAL;")
        try controller.process.send(line: "CREATE TABLE IF NOT EXISTS t (x);")
        try controller.process.send(line: "BEGIN IMMEDIATE;")
        try await eventually("sqlite3 holds the write lock", timeout: .seconds(30)) {
            try DatabaseWriteLock.writeIsRefused(database)
        }
        return WriteLockHolder(controller: controller, database: database)
    }
}

/// How a `QuietStop.stop` call ended.
private enum StopAttempt: Equatable {
    /// It returned with the process frozen.
    case stopped
    /// It gave up with the harness's timeout failure.
    case timedOut
    /// It failed otherwise (described).
    case failed(String)

    /// Runs `stop` and names how it ended.
    static func run(_ stop: () async throws -> Void) async -> StopAttempt {
        do {
            try await stop()
            return .stopped
        } catch let failure as HarnessFailure {
            guard case .timedOut = failure else {
                return .failed(String(describing: failure))
            }
            return .timedOut
        } catch {
            return .failed(String(describing: error))
        }
    }
}
