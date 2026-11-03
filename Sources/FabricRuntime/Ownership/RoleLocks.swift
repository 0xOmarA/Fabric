package import FabricCore
package import FabricStore
package import Foundation
internal import Synchronization
internal import os

/// The role locks of backbone 3.1 and 3.3, over `flock` (F1): `app.lock`, held exclusively by the running UI role
/// for its life and probed with `LOCK_SH` by the agent, and `agent.lock`, the agent singleton's. A lock binds to its
/// open file description, so it holds across `SIGSTOP` and the kernel releases it when its holder dies; blocking
/// waits run on a dedicated thread, never the cooperative pool (backbone 6.1), and are external waits of the activity
/// (backbone 3.7). A non-blocking attempt returns at once, so it runs on the calling task, and the app lock's retries
/// sleep on the injected continuous clock: a test on a manual clock moves through the retry window by advancing it.
/// `flock` takes integers only, so no `unsafe` code is needed.
///
/// ```swift
/// switch await RoleLock.acquireApp(paths, retryFor: .milliseconds(500), time: time) { ... }   // the UI role's instanceLock
/// if RoleLock.isAppRunning(paths) { yield() }                                     // the agent, at every boundary
/// await RoleLock.waitForAppToQuit(paths)                                          // the agent's standby
/// ```
package enum RoleLock {
    /// How long a held `app.lock` waits between two attempts.
    package static let appRetryInterval: Duration = .milliseconds(20)

    /// Takes `app.lock` exclusively, retrying for `retryFor` of `time`'s continuous clock (the agent probes it with
    /// `LOCK_SH`, PN 1.13); a lock still held after that means another UI instance runs.
    ///
    /// It tries at once and then every `appRetryInterval`, and once more exactly when `retryFor` has passed, so a holder
    /// that quits within the window is always found gone. A cancelled caller stops retrying and is told the lock is held,
    /// which it was at the last attempt.
    package static func acquireApp(_ paths: FabricPaths, retryFor: Duration, time: TimeSource) async -> RoleLockAttempt {
        let clock = OpenedClock.continuous(of: time)
        let deadline = clock.now.advanced(by: retryFor)
        while true {
            switch lock(paths.appLock, operation: LOCK_EX | LOCK_NB) {
            case .locked(let handle):
                return .acquired(HeldRoleLock(handle: handle))
            case .held:
                guard clock.now < deadline else {
                    return .heldByAnotherInstance
                }
                do {
                    try await clock.sleep(until: min(clock.now.advanced(by: appRetryInterval), deadline))
                } catch {
                    return .heldByAnotherInstance
                }
            case .failed(let code):
                return .failed(errno: code)
            }
        }
    }

    /// Takes `agent.lock` exclusively without waiting (PN 1.2.4: a second agent instance exits).
    package static func acquireAgent(_ paths: FabricPaths) async -> RoleLockAttempt {
        switch lock(paths.agentLock, operation: LOCK_EX | LOCK_NB) {
        case .locked(let handle): .acquired(HeldRoleLock(handle: handle))
        case .held: .heldByAnotherInstance
        case .failed(let code): .failed(errno: code)
        }
    }

    /// Whether a UI role holds `app.lock` now: a non-blocking shared lock fails while it does (backbone 3.3, the
    /// agent's check before every request and at every segment boundary).
    package static func isAppRunning(_ paths: FabricPaths) -> AppPresence {
        switch lock(paths.appLock, operation: LOCK_SH | LOCK_NB) {
        case .locked(let handle):
            unlock(handle)
            return .notRunning
        case .held:
            return .running
        case .failed:
            return .notRunning
        }
    }

    /// Whether any process (this one included, through another descriptor) holds `store`'s `owner.lock` now, probed
    /// with a non-blocking exclusive lock that is released at once; a missing lock file is free, since nobody can hold
    /// it, and nothing is created (the salvage of a retired store, PLAN W12.5 build note d).
    package static func probeOwnerLock(of store: StoreLocation) -> OwnerLockProbe {
        let path = store.paths.ownerLock.path(percentEncoded: false)
        switch FilePresence.of(store.paths.ownerLock) {
        case .present: break
        case .absent: return .free
        case .unknown: return .unknown
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return .unknown
        }
        defer { try? handle.close() }
        while flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) != 0 {
            switch errno {
            case EINTR: continue
            case EWOULDBLOCK: return .held
            default: return .unknown
            }
        }
        _ = flock(handle.fileDescriptor, LOCK_UN)
        return .free
    }

    /// The source the agent's standby is listed under in an activity snapshot while a UI role holds `app.lock`: a wait
    /// only another process ends, by quitting, so a manual host settles while a task stands by (backbone 3.7, PN 4.4).
    package static let appStandbyWaitSource = "runtime.appStandby"

    /// Returns once no UI role holds `app.lock` (the agent's standby, backbone 3.3). A non-blocking attempt on the
    /// calling task returns at once when none does (or the lock cannot be taken at all); otherwise a dedicated thread
    /// blocks in `flock(app.lock, LOCK_SH)` (zero CPU) until the holder lets go and releases it at once, awaited as the
    /// external wait `appStandbyWaitSource`, which only the holder's quit ends.
    package static func waitForAppToQuit(_ paths: FabricPaths) async {
        switch lock(paths.appLock, operation: LOCK_SH | LOCK_NB) {
        case .locked(let handle):
            unlock(handle)
            return
        case .failed:
            return
        case .held:
            break
        }
        await DedicatedLockThread.run {
            if case .locked(let handle) = lock(paths.appLock, operation: LOCK_SH) {
                unlock(handle)
            }
        }
    }

    /// Opens (creating) `url` and applies `operation`, retrying interrupted calls.
    private static func lock(_ url: URL, operation: Int32) -> FlockResult {
        let path = url.path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failed(EIO)
        }
        if !FileManager.default.fileExists(atPath: path) {
            _ = FileManager.default.createFile(atPath: path, contents: Data(), attributes: [.posixPermissions: 0o600])
        }
        guard let handle = FileHandle(forUpdatingAtPath: path) else {
            return .failed(EACCES)
        }
        _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
        while flock(handle.fileDescriptor, operation) != 0 {
            let failure = errno
            switch failure {
            case EINTR:
                continue
            case EWOULDBLOCK:
                try? handle.close()
                return .held
            default:
                try? handle.close()
                return .failed(failure)
            }
        }
        #if DEBUG
            /* A task of an abandoned crash world (an in-process rig member standing for a process that died,
               `CrashScope.abandon()`) takes no lock: a dead process holds nothing, so the lock goes back at once. */
            if CrashPoints.scope?.life == .abandoned {
                unlock(handle)
                return .failed(ENOLCK)
            }
        #endif
        return .locked(handle)
    }

    /// Unlocks and closes `handle`.
    fileprivate static func unlock(_ handle: FileHandle) {
        _ = flock(handle.fileDescriptor, LOCK_UN)
        try? handle.close()
    }
}

/// What probing an account's `owner.lock` found.
package enum OwnerLockProbe: Sendable, Equatable {
    /// Nobody holds it.
    case free
    /// A process holds it.
    case held
    /// It could not be probed.
    case unknown
}

/// What taking a role lock did.
package enum RoleLockAttempt: Sendable {
    /// Held by this process until released.
    case acquired(HeldRoleLock)
    /// Another process holds it.
    case heldByAnotherInstance
    /// The file could not be opened or locked.
    case failed(errno: Int32)
}

/// Whether an agent owner yields at a boundary of its own when it finds a UI role holding `app.lock` (backbone 3.3:
/// at every commit, and before every sync request): the stand-in for a `yieldRequested` signal it may have lost.
package enum BoundaryYield: Sendable, Equatable {
    /// It yields there, as every composition root's agent does.
    case atBoundaries
    /// It never does: the test host's `--ignore-yields` models an owner whose loop never handles a yield, the signal
    /// or its stand-in, so only the requester's escalation ends its ownership however much the owner still commits
    /// (PN 4.4; PN-S34).
    case never
}

/// Whether a UI role runs.
package enum AppPresence: Sendable, Equatable {
    /// `app.lock` is held.
    case running
    /// It is free.
    case notRunning
}

/// A role lock held by this process; released by `release()` or when the last reference goes.
package final class HeldRoleLock: Sendable {
    /// The open file while held.
    private let state: Mutex<FileHandle?>

    /// A held lock over `handle`; in a debug build the calling task's crash world records it, so abandoning that world
    /// (an in-process rig member that is gone) releases it as a dead process's lock is released.
    fileprivate init(handle: FileHandle) {
        state = Mutex(handle)
        #if DEBUG
            CrashPoints.scope?.hold(self)
        #endif
    }

    /// Unlocks and closes the file once.
    package func release() {
        let handle = state.withLock { held -> FileHandle? in
            let current = held
            held = nil
            return current
        }
        if let handle {
            RoleLock.unlock(handle)
        }
    }

    /// Releases the lock if nobody did.
    deinit {
        release()
    }
}

extension HeldRoleLock: WorldHeldLock {
    /// Whether the file is still open and locked.
    package var isHeldInWorld: Bool {
        state.withLock { $0 != nil }
    }

    /// Releases the lock as `release()` does: the world that took it was abandoned.
    package func releaseWithWorld() {
        release()
    }
}

/// One attempt of `flock`.
private enum FlockResult {
    /// Locked through this file.
    case locked(FileHandle)
    /// Another open file description holds it.
    case held
    /// Opening or locking failed with this `errno`.
    case failed(Int32)
}

/// Blocking lock work on a thread of its own, so `flock` waits never occupy the cooperative pool (backbone 6.1); the
/// caller waits on it as the external wait `RoleLock.appStandbyWaitSource` (backbone 3.7), since only the lock's holder
/// ends it: it runs only once a non-blocking attempt found the lock held.
private enum DedicatedLockThread {
    /// Runs `work` on a new thread and resumes with its result.
    static func run<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await ExternalWait.wait(on: RoleLock.appStandbyWaitSource) { (resumer: TrackedResumer<Result, Never>) in
            let thread = Thread { resumer.resume(returning: work()) }
            thread.name = "app.fabric.runtime.rolelock"
            thread.start()
        }
    }
}
