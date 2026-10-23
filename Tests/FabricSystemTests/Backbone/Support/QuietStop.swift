import FabricCore
import FabricTestHarness
import Foundation

/// Freezing a host with `SIGSTOP` at a moment it holds no lock another process of the root needs (BB-A3), so the
/// test decides what the frozen host does before and after the other process acts, whatever work it has in hand.
///
/// A host frozen inside a write transaction would keep the database's write lock, and the next host's first
/// transaction would end `busy`; a host frozen inside its momentary `flock(app.lock, LOCK_SH)` probe (backbone 3.3)
/// would make an app's `LOCK_EX` fail as a duplicate launch; a host frozen inside the shared host keychain's `flock`
/// (the owner's custody mirror writes the sealing item after commits that advance the watermark) would leave the next
/// host's sealing-key read pending for good, so it never passes custody. Each window is short but load decides whether
/// `SIGSTOP` lands in one, so the stop is checked and repeated until it lands outside them.
///
/// ```swift
/// try await agent.stopHoldingNoLock(QuietStop.locks(of: account, in: scenario))
/// ```
enum QuietStop {
    /// The locks a frozen owner of `account` must not hold while another host of `scenario`'s root starts and takes
    /// the account over (`locks(of:root:)`).
    static func locks(of account: SystemAccount, in scenario: SystemScenario) -> HostLocks {
        locks(of: account.key, root: scenario.root)
    }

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
        for database in locks.databases where FileManager.default.fileExists(atPath: database.path(percentEncoded: false)) {
            if try DatabaseWriteLock.writeIsRefused(database) {
                return false
            }
        }
        return locks.fileLocks.allSatisfy(fileLockIsFree)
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
    /// Freezes the process of `controller` with `SIGSTOP` at a moment it holds none of `locks`: a stop that finds one
    /// held lets the process run again, so it finishes that transaction or probe, and stops it anew. A process that
    /// keeps a lock past `timeout` is left running and the call throws, so no caller goes on with a frozen holder.
    static func stop(_ controller: ProcessController, holdingNone locks: HostLocks, timeout: Duration = .seconds(60)) async throws {
        try await eventually("\(controller.process.name) stops holding no lock", timeout: timeout, interval: .milliseconds(1)) {
            try await controller.stop()
            if try noneHeld(locks) {
                return true
            }
            try await controller.resume()
            return false
        }
    }
}

extension SystemHost {
    /// Freezes the host with `SIGSTOP` at a moment it holds none of `locks` (`QuietStop.stop`), so a host started next
    /// on the root never meets a write lock, `app.lock` probe or keychain file lock the frozen host would keep.
    func stopHoldingNoLock(_ locks: HostLocks, timeout: Duration = .seconds(60)) async throws {
        try await QuietStop.stop(controller, holdingNone: locks, timeout: timeout)
    }
}
