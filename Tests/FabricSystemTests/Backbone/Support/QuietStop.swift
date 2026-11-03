import FabricCore
import FabricTestHarness
import Foundation

/// Freezing a host with `SIGSTOP` only at a moment it holds no lock another process of the root needs (BB-A2, BB-A3,
/// PN-S34), so a host started or resumed next on the root never meets a lock the frozen one keeps.
///
/// A host frozen inside a write transaction would keep the database's write lock, and the next host's first
/// transaction would end `busy`; a host frozen inside its momentary `flock(app.lock, LOCK_SH)` probe (backbone 3.3)
/// would make an app's `LOCK_EX` fail as a duplicate launch; a host frozen inside the shared host keychain's `flock`
/// (the owner's custody mirror writes the sealing item after commits that advance the watermark) would leave the next
/// host's sealing-key read pending for good. A settled `ProcessRig` host runs none of its tracked tasks, but work off
/// them can still hold a database for a moment (a store's background checkpoint pass runs on its own dispatch queue),
/// so the stop checks the locks right after the kernel reports the process stopped; a holder found holding a
/// database's write lock is let run, the stop waits until that lock is free (a `sqlite3` that takes and drops it,
/// returning when the holder let go: an event, not a deadline) and stops it again. A holder found holding a lock file
/// is let run and stopped again at once. A holder that still holds one after `attempts` stops is left running and the
/// stop fails (`QuietStopFailure`), so no caller goes on with a frozen holder.
///
/// ```swift
/// try await rig.settle()
/// try await rig.stop(agent, holdingNone: QuietStop.locks(of: account.key, root: rig.root))
/// ```
enum QuietStop {
    /// The locks a frozen owner of `account` must not hold while another host of the data root `root` starts and takes
    /// the account over: the write locks of the root's databases and of the account's, the app's role lock, and the
    /// `flock` of the keychain file every host of the root shares (`HostKeychain`'s `host-keychain.json.lock`).
    static func locks(of account: AccountKey, root: URL) -> HostLocks {
        let accountFolder = root.appending(path: "accounts/\(account.rawValue)", directoryHint: .isDirectory)
        return HostLocks(
            databases: [
                root.appending(path: "registry.sqlite", directoryHint: .notDirectory),
                root.appending(path: "agent.sqlite", directoryHint: .notDirectory),
                accountFolder.appending(path: "store.sqlite", directoryHint: .notDirectory),
                accountFolder.appending(path: "inbox.sqlite", directoryHint: .notDirectory),
            ],
            fileLocks: [
                root.appending(path: "app.lock", directoryHint: .notDirectory),
                root.appending(path: "host-keychain.json.lock", directoryHint: .notDirectory),
            ])
    }

    /// Whether no process holds any of `locks` now: each existing database grants a second `sqlite3`, waiting for no
    /// lock, a write transaction, and each lock file grants an exclusive `flock` without waiting. A file that does not
    /// exist holds no lock and is not created.
    static func noneHeld(_ locks: HostLocks) throws -> Bool {
        try held(locks) == nil
    }

    /// The first of `locks` some process holds now, `nil` when none is (`noneHeld(_:)`).
    static func held(_ locks: HostLocks) throws -> URL? {
        for database in locks.databases where FileManager.default.fileExists(atPath: database.path(percentEncoded: false)) {
            if try DatabaseWriteLock.writeIsRefused(database) {
                return database
            }
        }
        return locks.fileLocks.first { !fileLockIsFree($0) }
    }

    /// Whether an exclusive `flock` on `file` is granted at once (released right away); `true` when it does not exist.
    private static func fileLockIsFree(_ file: URL) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: file.path(percentEncoded: false)) else {
            return true
        }
        defer { try? handle.close() }
        guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            return false
        }
        flock(handle.fileDescriptor, LOCK_UN)
        return true
    }
}

/// The lock files and databases a frozen host must not hold (`QuietStop`).
struct HostLocks: Sendable {
    /// SQLite databases whose write lock must be free.
    let databases: [URL]
    /// The lock files nobody may hold a `flock` on (the role lock, the shared host keychain's lock).
    let fileLocks: [URL]
}

extension QuietStop {
    /// Freezes the process of `controller` with `SIGSTOP` at a moment it holds none of `locks`, and returns with it
    /// stopped. Each stop that finds a lock held resumes the process, waits for a held database's write lock to be let go
    /// (`waitUntilFree(_:folder:)`, in `folder`), and stops it again; after `attempts` stops that each found one held the
    /// process runs on and the call throws `QuietStopFailure.holdsLock`.
    ///
    /// `onHeld` is told each lock a stop found held, once the process runs again (a test's sync point).
    static func stop(
        _ controller: ProcessController, holdingNone locks: HostLocks, folder: URL, attempts: Int = 20, onHeld: @Sendable (URL) -> Void = { _ in }
    ) async throws {
        var lastHeld: URL?
        for _ in 0..<attempts {
            try await controller.stop()
            guard let lock = try held(locks) else {
                return
            }
            lastHeld = lock
            try await controller.resume()
            onHeld(lock)
            if locks.databases.contains(lock) {
                try await waitUntilFree(lock, folder: folder)
            }
        }
        throw QuietStopFailure.holdsLock(controller.process.name, lastHeld?.lastPathComponent ?? "")
    }

    /// Returns once `database`'s write lock is free: a `sqlite3` asks for it with SQLite's busy handler (the wait is in
    /// that process, inside SQLite, until the holder commits or rolls back), takes it and lets it go at once.
    static func waitUntilFree(_ database: URL, folder: URL) async throws {
        let waiter = try ManagedProcess.launch(
            ProcessSpec(
                name: "sqlite3-free-\(database.lastPathComponent)", executable: URL(filePath: "/usr/bin/sqlite3"),
                arguments: ["-bail", database.path(percentEncoded: false), "PRAGMA busy_timeout = 2147483647; BEGIN IMMEDIATE; ROLLBACK;"],
                logFile: folder.appending(path: "sqlite3-free.log", directoryHint: .notDirectory), input: .commands, output: .log))
        waiter.closeInput()
        let exit = await waiter.exited()
        guard exit == .exited(EXIT_SUCCESS) else {
            throw HarnessFailure.processExited(name: waiter.name, exit: exit, logTail: waiter.logTail(lines: 20))
        }
    }
}

/// Why `QuietStop` refused to leave a process frozen.
enum QuietStopFailure: Error, Equatable {
    /// The named process held the named lock of the root (a database's write lock or a lock file) at every stop; it
    /// runs again.
    case holdsLock(String, String)
}

extension ProcessRig {
    /// Stops `host` with `SIGSTOP` as `stop(_:)` does, and only at a moment it holds none of `locks` (`QuietStop`); a host
    /// that keeps holding one runs on, still on the timeline, and the call throws.
    func stop(_ host: ProcessRigHost, holdingNone locks: HostLocks) async throws {
        try await timeline.stopped(host.member)
        do {
            try await QuietStop.stop(host.system.controller, holdingNone: locks, folder: folder)
        } catch {
            try await timeline.resumed(host.member)
            throw error
        }
    }
}
