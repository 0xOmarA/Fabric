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
/// host's sealing-key read pending for good. A `ProcessRig` host is stopped only once the rig settled, when none of
/// its tasks runs, so it holds none of them; the stop checks that once, right after the kernel reports the process
/// stopped, and a holder found holding one is let run again and the stop fails at once (`QuietStopFailure`), so no
/// caller goes on with a frozen holder and nothing is retried or waited out.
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
    /// Freezes the process of `controller` with `SIGSTOP` and returns with it stopped when it holds none of `locks`; a
    /// process found holding one is resumed and the call throws `QuietStopFailure.holdsLock`.
    static func stop(_ controller: ProcessController, holdingNone locks: HostLocks) async throws {
        try await controller.stop()
        guard try noneHeld(locks) else {
            try await controller.resume()
            throw QuietStopFailure.holdsLock(controller.process.name)
        }
    }
}

/// Why `QuietStop` refused to leave a process frozen.
enum QuietStopFailure: Error, Equatable {
    /// The named process held a lock of the root when it was stopped; it runs again.
    case holdsLock(String)
}

extension ProcessRig {
    /// Stops `host` with `SIGSTOP` as `stop(_:)` does, and only at a moment it holds none of `locks` (`QuietStop`); a host
    /// holding one runs on, still on the timeline, and the call throws.
    func stop(_ host: ProcessRigHost, holdingNone locks: HostLocks) async throws {
        try await timeline.stopped(host.member)
        do {
            try await QuietStop.stop(host.system.controller, holdingNone: locks)
        } catch {
            try await timeline.resumed(host.member)
            throw error
        }
    }
}
