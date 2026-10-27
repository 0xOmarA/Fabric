import Darwin
import FabricCore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `QuietStop`, which PN-S34, BB-A2, BB-A3, BB-A11 and C55 use to freeze an owner before another host of the root
/// starts: a process frozen inside a write transaction would make that host's first transaction (or its startup's
/// open of `agent.sqlite`) end `busy`, so the stop must never leave a lock holder frozen. The holder here is the
/// system's `sqlite3` inside `BEGIN IMMEDIATE`, a process that keeps the write lock for as long as the test wants,
/// so the outcome does not depend on when `SIGSTOP` lands; it waits out the probes that watch it, so it never misses
/// the lock under load.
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
        let locks = HostLocks(databases: [holder.database], fileLocks: [folder.appending(path: "app.lock", directoryHint: .notDirectory)])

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
        let locks = HostLocks(databases: [holder.database], fileLocks: [folder.appending(path: "app.lock", directoryHint: .notDirectory)])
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

    /// The holder waits out a write lock another process holds when it asks for its own (as the probes that watch it
    /// do for a moment) and then takes the lock, instead of failing its `BEGIN IMMEDIATE` and never holding it.
    @Test(.timeLimit(.minutes(1)))
    func holderTakesTheWriteLockOnceAnotherWriterLetsGo() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "quiet-stop-contended")
        let holder = try WriteLockHolder.launch(in: folder)
        let otherWriter = try await DatabaseWriteLock.take(holder.database, folder: folder)
        try holder.report("asking")
        try holder.requestWriteLock()
        try await eventually("sqlite3 asks for the write lock", timeout: .seconds(30)) { holder.reached("asking") }

        // Act
        await otherWriter.release()
        try await holder.awaitWriteLock()
        let heldAfter = try DatabaseWriteLock.writeIsRefused(holder.database)
        _ = try await holder.controller.kill()

        // Assert
        #expect(heldAfter)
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

/// The system's `sqlite3` holding the write lock of a fresh database (`BEGIN IMMEDIATE`) until it reads `ROLLBACK;` or
/// is killed, under a controller the test can stop and resume.
///
/// The probes that see the lock (`DatabaseWriteLock.writeIsRefused`) take the write lock themselves for a moment, so
/// the holder must wait out a probe instead of failing: it waits up to 30 s for a busy lock (`busy_timeout`, which
/// SQLite honours for `BEGIN IMMEDIATE` on a WAL database), and the database is put in WAL mode with its table by a
/// separate `sqlite3` run beforehand, because switching the journal mode upgrades a read lock, which SQLite refuses at
/// once (without calling the busy handler) while a probe writes. `-bail` ends the holder at its first failed statement,
/// so a holder that could not take the lock is seen gone at once instead of after the wait's timeout.
private struct WriteLockHolder {
    /// The `sqlite3` process.
    let controller: ProcessController
    /// The database whose write lock it holds.
    let database: URL
    /// The folder its step markers are written to.
    let folder: URL

    /// Creates a database in `folder` and starts `sqlite3` holding its write lock, returning once a second `sqlite3`
    /// is refused a write transaction.
    static func start(in folder: URL) async throws -> WriteLockHolder {
        let holder = try launch(in: folder)
        try holder.requestWriteLock()
        try await holder.awaitWriteLock()
        return holder
    }

    /// Creates a WAL database with one table in `folder` and starts `sqlite3` on it, waiting for busy locks, holding
    /// no lock yet.
    static func launch(in folder: URL) throws -> WriteLockHolder {
        let database = folder.appending(path: "held.sqlite", directoryHint: .notDirectory)
        try prepare(database)
        let controller = try ProcessController.launch(
            ProcessSpec(
                name: "sqlite3-holder", executable: URL(filePath: "/usr/bin/sqlite3"),
                arguments: ["-bail", database.path(percentEncoded: false)],
                logFile: folder.appending(path: "sqlite3-holder.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        try controller.process.send(line: "PRAGMA busy_timeout = 30000;")
        return WriteLockHolder(controller: controller, database: database, folder: folder)
    }

    /// Puts `database` in WAL mode with a table, by a `sqlite3` run that ends before the holder starts.
    private static func prepare(_ database: URL) throws {
        let setup = Process()
        setup.executableURL = URL(filePath: "/usr/bin/sqlite3")
        setup.arguments = ["-bail", database.path(percentEncoded: false), "PRAGMA journal_mode = WAL; CREATE TABLE IF NOT EXISTS t (x);"]
        setup.standardOutput = FileHandle.nullDevice
        setup.standardError = FileHandle.nullDevice
        try setup.run()
        setup.waitUntilExit()
        guard setup.terminationStatus == 0 else {
            throw HarnessFailure.malformed(what: "sqlite3 setup of \(database.lastPathComponent)", reason: "exit status \(setup.terminationStatus)")
        }
    }

    /// Asks the holder to take the write lock (`BEGIN IMMEDIATE`), waiting for it while another process holds it.
    func requestWriteLock() throws {
        try controller.process.send(line: "BEGIN IMMEDIATE;")
    }

    /// Returns once a second `sqlite3` is refused a write transaction (the holder holds the lock, provided nobody else
    /// does); throws at once when the holder ended (`-bail`: one of its statements failed).
    func awaitWriteLock() async throws {
        try await eventually("sqlite3 holds the write lock", timeout: .seconds(30)) {
            if let exit = controller.process.exit {
                throw HarnessFailure.processExited(name: controller.process.name, exit: exit, logTail: controller.process.logTail(lines: 20))
            }
            return try DatabaseWriteLock.writeIsRefused(database)
        }
    }

    /// Has the holder write `step` to a marker file of its own once it has run every statement sent before, so the test
    /// knows how far the holder got (its standard output is buffered and is no signal).
    func report(_ step: String) throws {
        try controller.process.send(line: ".once \"\(marker(step).path(percentEncoded: false))\"")
        try controller.process.send(line: "SELECT '\(step)';")
    }

    /// Whether the holder has written the marker of `step` (`report`).
    func reached(_ step: String) -> Bool {
        guard let text = try? String(contentsOf: marker(step), encoding: .utf8) else {
            return false
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == step
    }

    /// The marker file of `step`.
    private func marker(_ step: String) -> URL {
        folder.appending(path: "sqlite3-holder.\(step)", directoryHint: .notDirectory)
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
