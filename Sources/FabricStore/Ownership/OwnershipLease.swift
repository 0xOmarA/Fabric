package import FabricCore
package import Foundation
internal import Synchronization

/// Which process kind holds a lock or lease (holder records, `ownership.holder_role`, backbone 3.2). Never
/// parsed from process arguments: the bundled executable's role is `LaunchRole` (1.4.1).
package enum ProcessRole: String, Sendable, Hashable {
    /// The Fabric app.
    case app
    /// The background agent.
    case agent
    /// The headless test host.
    case host
}

/// The account store a lease, writer or reader pool covers.
package struct StoreLocation: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// The account's files.
    package let paths: AccountPaths

    /// The store of `account` under `root`.
    package init(root: FabricPaths, account: AccountKey) {
        self.account = account
        paths = root.account(account)
    }
}

/// Proof that this process owns one fenced store. Not copyable; consumed by `FencedWriter` (backbone 3.2).
///
/// Releasing it (deinit, or the writer's `release()`) unlocks and closes the lock descriptor.
/// Only `FileLeaseAcquirer` creates leases, after it has bumped the generation.
package struct OwnershipLease: ~Copyable, Sendable {
    /// The store it covers.
    package let store: StoreLocation
    /// The generation this acquisition wrote.
    package let generation: OwnershipGeneration
    /// The process role that holds it.
    package let role: ProcessRole
    /// The open, locked `owner.lock`.
    let lock: LockDescriptor

    /// A lease over a held lock.
    init(store: StoreLocation, generation: OwnershipGeneration, role: ProcessRole, lock: LockDescriptor) {
        self.store = store
        self.generation = generation
        self.role = role
        self.lock = lock
    }

    /// Releases the lock unless it was released already.
    deinit {
        lock.release()
    }
}

/// An open lock file holding a `flock`; closing it releases the lock (backbone F1).
///
/// A class so that the lease, the writer and an acquisition in flight can share one descriptor and close it
/// exactly once, whichever lets go first.
final class LockDescriptor: Sendable {
    /// The lock file while open.
    private let state: Mutex<LockDescriptorState>
    /// The lock file's path, as the process's `OwnerLockBook` lists it.
    private let path: String
    /// Who holds it.
    private let holder: ProcessIdentity

    /// Takes ownership of an open lock file at `path` whose descriptor holds the lock for `holder`, booked as held in the
    /// `OwnerLockBook` the build keeps (a debug build's); in a debug build the calling task's crash world records it, so
    /// abandoning that world (an in-process rig member that is gone) releases it as a dead process's lock is released.
    init(_ handle: FileHandle, path: String, holder: ProcessIdentity) {
        state = Mutex(.open(handle))
        self.path = path
        self.holder = holder
        OwnerLockBook.kept?.held(path, by: holder)
        #if DEBUG
            CrashPoints.scope?.hold(self)
        #endif
    }

    /// Whether this descriptor still holds the lock on `lockFile` (a `WriteGrant`'s check before a read-write open).
    func holds(_ lockFile: URL) -> Bool {
        URL(filePath: path).standardizedFileURL.path(percentEncoded: false) == lockFile.standardizedFileURL.path(percentEncoded: false)
            && isHeldInWorld
    }

    /// Unlocks and closes the file once; later calls do nothing. The unlock is explicit (see `LockFile.unlock`),
    /// so a child process spawned while the file was open never keeps the store locked after its owner let go.
    func release() {
        let handle: FileHandle? = state.withLock { state in
            guard case .open(let handle) = state else {
                return nil
            }
            state = .closed
            return handle
        }
        if let handle {
            OwnerLockBook.kept?.released(path)
            LockFile.unlock(handle)
        }
    }

    /// Moves the open lock into a new descriptor without unlocking it, leaving this one closed, so its later
    /// `release()` (and the lease's deinit) do nothing; absent when this descriptor was already released (change
    /// record of W9.1: `FencedWriter.releaseRetainingLock()`).
    func transferred() -> LockDescriptor? {
        let handle: FileHandle? = state.withLock { state in
            guard case .open(let handle) = state else {
                return nil
            }
            state = .closed
            return handle
        }
        return handle.map { LockDescriptor($0, path: path, holder: holder) }
    }

    /// Unlocks and closes the file if nobody released it.
    deinit {
        release()
    }
}

extension LockDescriptor: WorldHeldLock {
    /// Whether the file is still open and locked.
    var isHeldInWorld: Bool {
        state.withLock { state in
            guard case .open = state else {
                return false
            }
            return true
        }
    }

    /// Releases the lock as `release()` does: the world that took it was abandoned.
    func releaseWithWorld() {
        release()
    }
}

/// Whether a lock file is still open.
private enum LockDescriptorState: Sendable {
    /// Open.
    case open(FileHandle)
    /// Closed.
    case closed
}
