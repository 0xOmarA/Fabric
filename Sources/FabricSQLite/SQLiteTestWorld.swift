package import Foundation
internal import SQLite3
internal import Synchronization

/// A fault the test VFS injects at one I/O ordinal of a world (docs/TESTING.md "Crash injection": disk full, I/O
/// errors and power loss are TestVFS faults by I/O ordinal).
package enum SQLiteIOFault: Sendable, Hashable {
    /// The world dies at this call: the call does not reach the file, the world's kill handler runs at that
    /// instant under the world's I/O lock (a crash world clones its root there), and every later counted call of
    /// the world is dropped with an I/O error, so nothing the doomed composition does afterwards reaches the disk.
    case kill
    /// The disk is full at this instant: the first write or truncate at or after this call fails with
    /// `SQLITE_FULL`; later ones succeed (the space came back).
    case full
    /// The disk is full from this call on: every write and truncate fails with `SQLITE_FULL` until
    /// `SQLiteTestWorld.releaseFull()`. Syncs and deletes still succeed, as on a real full disk.
    case fullUntilReleased
    /// This call fails with its I/O error (`SQLITE_IOERR_WRITE`, `_TRUNCATE`, `_FSYNC` or `_DELETE`) and does not
    /// reach the file.
    case ioError
}

/// One armed fault: what happens at which counted call.
package struct SQLiteFaultRule: Sendable, Hashable {
    /// The call, counted over the world's writes, truncates, syncs and deletes.
    package let ordinal: SQLiteIOOrdinal
    /// The fault.
    package let fault: SQLiteIOFault

    /// A rule injecting `fault` at `ordinal`.
    package init(at ordinal: SQLiteIOOrdinal, _ fault: SQLiteIOFault) {
        self.ordinal = ordinal
        self.fault = fault
    }
}

/// Whether a world still writes.
package enum SQLiteWorldLiveness: Sendable, Hashable {
    /// Its calls reach the files.
    case alive
    /// A `kill` fault fired at this ordinal; later calls are dropped.
    case killedAt(SQLiteIOOrdinal)
    /// `SQLiteTestWorld.kill(_:)` or `cutPower(_:into:)` killed it between calls.
    case killedBetweenCalls
}

/// The SQLite files under one root folder, seen through the test VFS: the unit of the sync ledger, of I/O
/// ordinals, of faults and of power loss (a crash test's *world*, the root its `CrashScope` owns).
///
/// Files join the world the test VFS opens under its root while the world is registered (`SQLiteTestVFS.world`);
/// files opened before registration, or outside the root, are counted by nobody. Every counted call runs under the
/// world's lock, and so do kills and clones, so a clone sees the files exactly between two calls.
package final class SQLiteTestWorld: Sendable {
    /// The root folder.
    package let root: URL
    /// The root's path with a trailing slash, as the paths SQLite opens are compared with it.
    let rootPrefix: String
    /// Whether the world keeps pre-images for power cuts.
    package let tracking: PowerLossTracking
    /// Everything that changes, under the world's I/O lock.
    private let state: Mutex<WorldState>
    /// Whether the medium refuses reads now (`refuseReads()`); read on every lock of a WAL index, so kept apart from the
    /// I/O lock.
    private let readsRefused = Atomic<Bool>(false)

    /// A world over `root`; the VFS registers it.
    init(root: URL, tracking: PowerLossTracking) {
        self.root = root
        let resolved = Self.realPath(of: root)
        rootPrefix = resolved.hasSuffix("/") ? resolved : resolved + "/"
        self.tracking = tracking
        state = Mutex(WorldState())
    }

    /// The path SQLite names `root`'s files by: symbolic links resolved and `/private` kept (`/tmp/x` is
    /// `/private/tmp/x`), as SQLite's own full path is. Foundation's resolution strips a leading `/private` whenever the
    /// shorter path exists, so a world under `/tmp` or `/var/folders` matched no file (N28F-10); the prefix it took off
    /// is put back when the `/private` path exists.
    static func realPath(of root: URL) -> String {
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let kept = "/private" + resolved
        guard !resolved.hasPrefix("/private/"), FileManager.default.fileExists(atPath: kept) else {
            return resolved
        }
        return kept
    }

    /// Every counted call so far.
    package var ledger: SQLiteSyncLedger {
        state.withLock { SQLiteSyncLedger(events: $0.events) }
    }

    /// Whether the world still writes.
    package var liveness: SQLiteWorldLiveness {
        state.withLock { $0.liveness }
    }

    /// Arms `rules` (replacing earlier ones) and sets what runs when a `kill` rule fires. The handler runs on the
    /// thread of the killing call while the world's lock is held, so it sees the files exactly as they were
    /// before that call; it must not call back into this world (`ledger`, `kill`, ...), which would deadlock.
    package func arm(_ rules: [SQLiteFaultRule], onKill: @escaping @Sendable (SQLiteWorldInstant) -> Void = { _ in }) {
        state.withLock { state in
            state.rules = Dictionary(rules.map { ($0.ordinal, $0.fault) }, uniquingKeysWith: { _, last in last })
            state.onKill = onKill
        }
    }

    /// Fills the disk now: every write and truncate of the world's files fails with `SQLITE_FULL` until `releaseFull()`,
    /// whatever its ordinal. Arming `fullUntilReleased` at the next ordinal misses when another call takes that ordinal
    /// between reading the ledger and arming.
    package func fillDisk() {
        state.withLock { $0.space = .fullUntilReleased }
    }

    /// Frees the disk a `fullUntilReleased` fault (or a pending `full`) filled.
    package func releaseFull() {
        state.withLock { $0.space = .available }
    }

    /// The store under the root cannot be read from now until `allowReads()`: every lock a connection of the world asks
    /// of a WAL index fails with `SQLITE_IOERR_SHMLOCK` (`errno` `EIO`), so no transaction can begin, not even one whose
    /// pages a reader still caches, and the connection's statement fails as an I/O error. Releasing a lock still
    /// succeeds. Reads are not counted calls, so they have no ordinal to arm a fault at: a test that needs a store that
    /// could not be read refuses reads over the one step it drives, while the rest of the composition is at rest.
    package func refuseReads() {
        readsRefused.store(true, ordering: .sequentiallyConsistent)
    }

    /// The next `count` writes to files of the world whose path ends with `name` (`inbox.sqlite-journal`) each fail
    /// with an I/O error, whatever their ordinals: a store whose first opens fail, where the ordinal of an open is not
    /// known beforehand (a composition's own sign-in writes first). Later writes to the file go through.
    package func failNextWrites(_ count: Int = 1, toFileNamed name: String) {
        state.withLock { state in
            state.failingWrite = count > 0 ? (name, count) : nil
        }
    }

    /// Ends `refuseReads()`: the next transaction reads as before.
    package func allowReads() {
        readsRefused.store(false, ordering: .sequentiallyConsistent)
    }

    /// Whether a lock of a WAL index of the world fails now (`refuseReads()`).
    var refusesReads: Bool {
        readsRefused.load(ordering: .sequentiallyConsistent)
    }

    /// Kills the world now, between two calls, and runs `body` at that instant under the world's lock: the crash
    /// world's halt clones the root here. Later counted calls of the world are dropped.
    package func kill<Result, Failure: Error>(
        _ body: (SQLiteWorldInstant) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try state.withLock { state throws(Failure) -> Result in
            if case .alive = state.liveness {
                state.liveness = .killedBetweenCalls
            }
            return try body(SQLiteWorldInstant(root: rootPrefix, unsynced: state.unsynced, tracking: tracking))
        }
    }

    /// Runs `body` now, between two calls, under the world's lock, without killing the world: what it copies is the
    /// root as a kill at this instant would leave it, and the world goes on writing afterwards. A power-cut matrix
    /// images the instant after an operation's last call this way (`PowerCutMatrix`, CR-W13-44).
    package func snapshot<Result, Failure: Error>(
        _ body: (SQLiteWorldInstant) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try state.withLock { state throws(Failure) -> Result in
            try body(SQLiteWorldInstant(root: rootPrefix, unsynced: state.unsynced, tracking: tracking))
        }
    }

    /// Runs `observer` just before each call whose ordinal is in `ordinals`, on that call's thread under the world's
    /// lock, with the world as it is before the call, and then lets the call go on (replacing earlier observers).
    /// One run of an operation then yields the image of every instant a kill there would leave, instead of one run
    /// per kill (`PowerCutMatrix`, CR-W13-44). Like a kill handler, `observer` must not call back into this world.
    package func observe(
        _ ordinals: Set<SQLiteIOOrdinal>, _ observer: @escaping @Sendable (SQLiteIOOrdinal, SQLiteWorldInstant) -> Void
    ) {
        state.withLock { state in
            state.observed = ordinals
            state.observer = observer
        }
    }

    /// Cuts the power now: kills the world and copies its root into `destination` as the medium holds it under
    /// `model` (unsynced writes lost, a seeded subset of them lost, or one torn). The successor opens
    /// `destination`.
    package func cutPower(_ model: PowerLossModel, into destination: URL) throws(PowerLossFailure) {
        try kill { instant throws(PowerLossFailure) in try instant.image(model, into: destination) }
    }

    /// Runs one counted call of a file of this world: numbers it, applies the world's faults, and performs it with
    /// `perform` (which forwards it to the unix VFS and returns its code and the change it made) when it may
    /// reach the file. Returns the code SQLite sees.
    ///
    /// A refused or dropped call also sets the calling thread's `errno` as the failed system call would have
    /// (`ENOSPC` for a full disk, `EIO` for an I/O error): SQLite reads `errno` through `xGetLastError` for an
    /// `SQLITE_IOERR`, and FabricStore classifies an I/O error whose system error is `ENOSPC` as `diskFull`, so a stale
    /// `errno` left on the thread by an earlier call would otherwise decide the class of an injected fault (CR-W13-74).
    func count(
        _ operation: SQLiteIOOperation, file: WorldFile, perform: () -> ForwardedCall
    ) -> Int32 {
        state.withLock { state in
            let ordinal = state.nextOrdinal
            state.nextOrdinal = ordinal.next
            if state.observed.contains(ordinal) {
                state.observer(ordinal, SQLiteWorldInstant(root: rootPrefix, unsynced: state.unsynced, tracking: tracking))
            }
            if case .write = operation, let (name, left) = state.failingWrite, file.relativePath.hasSuffix(name) {
                state.failingWrite = left > 1 ? (name, left - 1) : nil
                state.events.append(SQLiteIOEvent(
                    ordinal: ordinal, file: file.relativePath, role: file.role, operation: operation, outcome: .failed(code: operation.ioErrorCode)))
                errno = EIO
                return operation.ioErrorCode
            }
            switch state.decide(operation, at: ordinal) {
            case .kill:
                state.liveness = .killedAt(ordinal)
                state.onKill(SQLiteWorldInstant(root: rootPrefix, unsynced: state.unsynced, tracking: tracking))
                state.events.append(SQLiteIOEvent(
                    ordinal: ordinal, file: file.relativePath, role: file.role, operation: operation, outcome: .dropped))
                errno = EIO
                return operation.ioErrorCode
            case .refuse(let code, let outcome):
                state.events.append(SQLiteIOEvent(
                    ordinal: ordinal, file: file.relativePath, role: file.role, operation: operation, outcome: outcome))
                errno = code == SQLITE_FULL ? ENOSPC : EIO
                return code
            case .perform:
                break
            }
            let call = perform()
            let outcome: SQLiteIOOutcome = call.code == SQLITE_OK ? .performed : .failed(code: call.code)
            state.events.append(SQLiteIOEvent(
                ordinal: ordinal, file: file.relativePath, role: file.role, operation: operation, outcome: outcome))
            guard call.code == SQLITE_OK else {
                return call.code
            }
            switch operation {
            case .write, .truncate:
                if let change = call.change {
                    state.unsynced.record(change)
                }
            case .sync:
                state.unsynced.synced(file.absolutePath)
            case .delete:
                state.unsynced.deleted(file.absolutePath)
            case .rename:
                if let change = call.change {
                    state.unsynced.record(change)
                }
            }
            if case .directory(let folder) = call.directorySync {
                let flags = SQLiteSyncFlags(strength: .normal, scope: .dataAndMetadata)
                state.events.append(SQLiteIOEvent(
                    ordinal: ordinal, file: folder, role: .directory, operation: .sync(flags), outcome: .performed))
            }
            return call.code
        }
    }

    /// Counts the rename of `source` to `destination` (absolute paths under the root), which `perform` makes, as one
    /// call: the search file's key change (DC 2.8.9) renames outside SQLite, which a power cut would otherwise never
    /// reach. The rename is an unsynced change until a sync of its folder (`countFolderSync`); a power cut that loses it
    /// puts `source` back and `destination` as it was. Returns what `perform` returned.
    package func countRename(_ source: String, to destination: String, perform: () -> Bool) -> Bool {
        guard let relative = relativePath(of: destination), let sourceRelative = relativePath(of: source) else {
            return perform()
        }
        let file = WorldFile(absolutePath: destination, relativePath: relative, role: .main)
        let code = count(.rename(source: sourceRelative), file: file) {
            let replaced = FileManager.default.contents(atPath: destination)
            guard perform() else {
                return ForwardedCall(code: IOErrorCode.delete, change: nil, directorySync: .none)
            }
            let change = UnsyncedChange(path: destination, kind: .rename(source: source, replaced: replaced), sizeBefore: 0)
            return ForwardedCall(code: SQLITE_OK, change: change, directorySync: .none)
        }
        return code == SQLITE_OK
    }

    /// Counts a full sync of `folder` (absolute, under the root), which covers the renames into it.
    package func countFolderSync(_ folder: String) {
        let relative = relativePath(of: folder) ?? ""
        let file = WorldFile(absolutePath: folder, relativePath: relative, role: .directory)
        _ = count(.sync(SQLiteSyncFlags(strength: .full, scope: .dataAndMetadata)), file: file) {
            ForwardedCall(code: SQLITE_OK, change: nil, directorySync: .none)
        }
    }

    /// The path of `path` relative to the root, when the root holds it.
    func relativePath(of path: String) -> String? {
        guard path.hasPrefix(rootPrefix), path.count > rootPrefix.count else {
            return nil
        }
        return String(path.dropFirst(rootPrefix.count))
    }
}

/// The world at one instant, handed to a kill handler or to `kill(_:)` while the world's lock holds every file
/// still: what it copies is exactly the state between two calls.
package struct SQLiteWorldInstant: Sendable {
    /// The world's root path, with a trailing slash.
    let root: String
    /// The changes no sync covered yet.
    let unsynced: UnsyncedChanges
    /// Whether pre-images were kept.
    let tracking: PowerLossTracking

    /// Copies the root into `destination` (which must not exist) as a process kill leaves it: every write that
    /// returned is in the page cache, so it survives. `-shm` files are left out: SQLite rebuilds the index of a
    /// log whose first opener holds it exclusively, which is what the next opener after a real kill does.
    package func clone(into destination: URL) throws(PowerLossFailure) {
        let source = URL(filePath: root, directoryHint: .isDirectory)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw .fileSystem(path: destination.path(percentEncoded: false), reason: String(describing: error))
        }
        try Self.removeSharedMemoryFiles(under: destination)
    }

    /// What a power cut under `model` leaves of the unsynced changes at this instant; equal outcomes build equal
    /// images.
    package func outcome(of model: PowerLossModel) -> PowerLossOutcome {
        PowerLossOutcome(fates: unsynced.fates(under: model))
    }

    /// Copies the root into `destination` as a power cut leaves the medium under `model`.
    package func image(_ model: PowerLossModel, into destination: URL) throws(PowerLossFailure) {
        guard case .unsyncedWrites = tracking else {
            throw .notTracked
        }
        try clone(into: destination)
        try unsynced.apply(model, root: root, image: destination)
    }

    /// Deletes every `-shm` file under `folder`.
    private static func removeSharedMemoryFiles(under folder: URL) throws(PowerLossFailure) {
        let manager = FileManager.default
        guard let walker = manager.enumerator(at: folder, includingPropertiesForKeys: nil) else {
            return
        }
        for case let file as URL in walker where file.lastPathComponent.hasSuffix("-shm") {
            do {
                try manager.removeItem(at: file)
            } catch {
                throw .fileSystem(path: file.path(percentEncoded: false), reason: String(describing: error))
            }
        }
    }
}

/// A file of a world as its counted calls name it.
struct WorldFile: Sendable {
    /// Its absolute path.
    let absolutePath: String
    /// Its path relative to the world's root.
    let relativePath: String
    /// Its role.
    let role: SQLiteFileRole
}

/// What forwarding a call to the unix VFS did.
struct ForwardedCall {
    /// The code the unix VFS returned (`SQLITE_OK` for a sync, which is never forwarded).
    let code: Int32
    /// The change with its pre-image, when the world tracks power loss.
    let change: UnsyncedChange?
    /// The directory sync the call implies (a journal's first sync, a delete with `syncDir`).
    let directorySync: ImpliedDirectorySync
}

/// Whether a call also synced its folder.
enum ImpliedDirectorySync {
    /// It did not.
    case none
    /// It synced this folder (relative to the world's root).
    case directory(String)
}

/// Whether the world's disk has room.
enum DiskSpace {
    /// Writes succeed.
    case available
    /// The next write or truncate fails with `SQLITE_FULL`, then space is back.
    case fullOnce
    /// Every write and truncate fails with `SQLITE_FULL` until released.
    case fullUntilReleased
}

/// What the world decided for one call.
enum CallDecision {
    /// Forward it.
    case perform
    /// Kill the world at this call.
    case kill
    /// Answer `code` without touching the file, recorded with `outcome`.
    case refuse(code: Int32, outcome: SQLiteIOOutcome)
}

/// The mutable part of a world.
struct WorldState: ~Copyable {
    /// Every counted call.
    var events: [SQLiteIOEvent] = []
    /// The ordinal the next call gets.
    var nextOrdinal = SQLiteIOOrdinal.first
    /// Armed faults by ordinal.
    var rules: [SQLiteIOOrdinal: SQLiteIOFault] = [:]
    /// The file whose next writes fail, and how many more (`failNextWrites(_:toFileNamed:)`).
    var failingWrite: (name: String, left: Int)?
    /// The kill handler.
    var onKill: @Sendable (SQLiteWorldInstant) -> Void = { _ in }
    /// The calls an observer sees the world before.
    var observed: Set<SQLiteIOOrdinal> = []
    /// The observer of those calls.
    var observer: @Sendable (SQLiteIOOrdinal, SQLiteWorldInstant) -> Void = { _, _ in }
    /// Room on the disk.
    var space = DiskSpace.available
    /// Alive or killed.
    var liveness = SQLiteWorldLiveness.alive
    /// Changes no sync covered.
    var unsynced = UnsyncedChanges()

    /// Applies the world's state and its rule for `ordinal` to a call.
    mutating func decide(_ operation: SQLiteIOOperation, at ordinal: SQLiteIOOrdinal) -> CallDecision {
        guard case .alive = liveness else {
            return .refuse(code: operation.ioErrorCode, outcome: .dropped)
        }
        switch rules[ordinal] {
        case .kill:
            return .kill
        case .ioError:
            return .refuse(code: operation.ioErrorCode, outcome: .failed(code: operation.ioErrorCode))
        case .full:
            if case .available = space {
                space = .fullOnce
            }
        case .fullUntilReleased:
            space = .fullUntilReleased
        case nil:
            break
        }
        guard operation.consumesSpace else {
            return .perform
        }
        switch space {
        case .available:
            return .perform
        case .fullOnce:
            space = .available
            return .refuse(code: SQLITE_FULL, outcome: .failed(code: SQLITE_FULL))
        case .fullUntilReleased:
            return .refuse(code: SQLITE_FULL, outcome: .failed(code: SQLITE_FULL))
        }
    }
}

extension SQLiteIOOperation {
    /// Whether a full disk refuses the call.
    fileprivate var consumesSpace: Bool {
        switch self {
        case .write, .truncate: true
        case .sync, .delete, .rename: false
        }
    }

    /// The extended I/O error the unix VFS reports when this call fails.
    var ioErrorCode: Int32 {
        switch self {
        case .write: IOErrorCode.write
        case .truncate: IOErrorCode.truncate
        case .sync: IOErrorCode.fsync
        case .delete, .rename: IOErrorCode.delete
        }
    }
}

/// The extended `SQLITE_IOERR_*` codes the test VFS returns; the C macros are expressions Swift does not import.
enum IOErrorCode {
    /// `SQLITE_IOERR_READ`.
    static let read = SQLITE_IOERR | (1 << 8)
    /// `SQLITE_IOERR_WRITE`.
    static let write = SQLITE_IOERR | (3 << 8)
    /// `SQLITE_IOERR_FSYNC`.
    static let fsync = SQLITE_IOERR | (4 << 8)
    /// `SQLITE_IOERR_TRUNCATE`.
    static let truncate = SQLITE_IOERR | (6 << 8)
    /// `SQLITE_IOERR_FSTAT`.
    static let fstat = SQLITE_IOERR | (7 << 8)
    /// `SQLITE_IOERR_UNLOCK`.
    static let unlock = SQLITE_IOERR | (8 << 8)
    /// `SQLITE_IOERR_DELETE`.
    static let delete = SQLITE_IOERR | (10 << 8)
    /// `SQLITE_IOERR_CHECKRESERVEDLOCK`.
    static let checkReservedLock = SQLITE_IOERR | (14 << 8)
    /// `SQLITE_IOERR_LOCK`.
    static let lock = SQLITE_IOERR | (15 << 8)
    /// `SQLITE_IOERR_SHMLOCK`.
    static let shmLock = SQLITE_IOERR | (20 << 8)
    /// `SQLITE_IOERR_SHMMAP`.
    static let shmMap = SQLITE_IOERR | (21 << 8)
}
