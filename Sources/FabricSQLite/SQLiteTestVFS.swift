package import Foundation
internal import SQLite3
internal import Synchronization

/// The SQLite VFS of test processes (docs/TESTING.md "Stores", ES 1.13): a shim over the unix VFS registered as
/// the process's default, so every connection opened with no VFS name (all of Fabric's, `SQLiteConnection.init`)
/// runs on it while the pragmas stay exactly as production sets them.
///
/// It forwards every call to the unix VFS (real files, real WAL index, real POSIX locks) except `xSync`, which it
/// does not flush: on a shared machine every `F_FULLFSYNC` queues behind every other process's flushes, so real
/// syncs made store tests slow and their times load-dependent. Durability is proven instead through the sync
/// ledger of a world (`SQLiteTestWorld`): which file was synced, how hard, after which writes. A world also
/// numbers its writes, truncates, syncs and deletes (I/O ordinals), injects faults by ordinal (kill, disk full,
/// I/O error) and builds power-loss images.
///
/// Test-only. FabricTestStore installs it (`TestStorage`); in debug builds `SQLiteConnection.init` installs it
/// first in a process that loaded a test bundle, and FabricStore's `ConnectionOpener` refuses a test-process
/// connection that runs on another VFS. A release build never installs it.
///
/// ```swift
/// let vfs = try SQLiteTestVFS.installAsDefault()
/// let world = vfs.world(at: root, tracking: .off)
/// ```
///
/// Safety: each open file's shim context and wrapped unix file lie in the `szOsFile` bytes SQLite allocates for that
/// file, which registration sizes as the shim's header plus the unix VFS's own `szOsFile`, and every callback reaches
/// them only through the `sqlite3_file` SQLite passes for that file.
@safe package final class SQLiteTestVFS: Sendable {
    /// The name the VFS is registered under.
    package static let name = "fabric-test"

    /// The VFS, registered once per process on first use; the C callbacks reach the world registry through it.
    fileprivate static let installation = Result { () throws(SQLiteFailure) -> SQLiteTestVFS in try SQLiteTestVFS() }

    /// Installs the VFS as the process's default (once; later calls return the same instance).
    package static func installAsDefault() throws(SQLiteFailure) -> SQLiteTestVFS {
        try installation.get()
    }

    /// Whether this process loaded a test bundle (`*.xctest`, which both XCTest and Swift Testing run from): the
    /// processes whose connections must run on the test VFS. Spawned hosts and the app are not test processes.
    package static let processRunsTests = loadedTestBundle()

    /// Whether any image the process loaded lies inside a `.xctest` bundle.
    private static func loadedTestBundle() -> Bool {
        let images = _dyld_image_count()
        for index in 0..<images {
            guard let name = unsafe _dyld_get_image_name(index) else {
                continue
            }
            if unsafe String(cString: name).contains(".xctest/") {
                return true
            }
        }
        return false
    }

    /// Installs the VFS when this process runs tests; does nothing in any other process.
    static func installInTestProcess() {
        guard processRunsTests else {
            return
        }
        _ = try? installAsDefault()
    }

    /// The registered worlds, newest last.
    private let worlds: Mutex<[WorldRegistration]>

    /// Builds the shim over the unix VFS and registers it as the default. The `sqlite3_vfs`, its I/O methods and
    /// the context its `pAppData` points to live for the life of the process: SQLite keeps the pointers.
    private init() throws(SQLiteFailure) {
        worlds = Mutex([])
        guard let unix = unsafe sqlite3_vfs_find("unix") else {
            throw SQLiteFailure(extendedCode: SQLITE_ERROR, systemError: .none, message: "SQLite has no unix VFS")
        }
        let shim = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        unsafe shim.initialize(to: unix.pointee)
        unsafe shim.pointee.zName = UnsafePointer(strdup(Self.name))
        unsafe shim.pointee.pNext = nil
        unsafe shim.pointee.szOsFile = Int32(truncatingIfNeeded: ShimLayout.innerOffset) &+ unix.pointee.szOsFile
        unsafe shim.pointee.xOpen = shimOpen
        unsafe shim.pointee.xDelete = shimDelete
        let methods = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        unsafe methods.initialize(
            to: sqlite3_io_methods(
                iVersion: 3, xClose: shimClose, xRead: shimRead, xWrite: shimWrite, xTruncate: shimTruncate,
                xSync: shimSync, xFileSize: shimFileSize, xLock: shimLock, xUnlock: shimUnlock,
                xCheckReservedLock: shimCheckReservedLock, xFileControl: shimFileControl, xSectorSize: shimSectorSize,
                xDeviceCharacteristics: shimDeviceCharacteristics, xShmMap: shimShmMap, xShmLock: shimShmLock,
                xShmBarrier: shimShmBarrier, xShmUnmap: shimShmUnmap, xFetch: shimFetch, xUnfetch: shimUnfetch))
        let context = UnsafeMutablePointer<ShimContext>.allocate(capacity: 1)
        unsafe context.initialize(to: ShimContext(unix: unix, methods: methods))
        unsafe shim.pointee.pAppData = UnsafeMutableRawPointer(context)
        let status = unsafe sqlite3_vfs_register(shim, 1)
        guard status == SQLITE_OK else {
            throw SQLiteFailure(extendedCode: status, systemError: .none, message: "sqlite3_vfs_register failed")
        }
    }

    /// A world over the files under `root`. Files SQLite opens there from now on are counted, faulted and
    /// tracked by it; keep the world referenced for as long as the test opens files under it (the VFS holds it
    /// weakly, so a released world stops collecting new files).
    package func world(at root: URL, tracking: PowerLossTracking) -> SQLiteTestWorld {
        let world = SQLiteTestWorld(root: root, tracking: tracking)
        worlds.withLock { registrations in
            registrations.removeAll { $0.world == nil }
            registrations.append(WorldRegistration(world: world))
        }
        return world
    }

    /// The world that holds `path`, when the test VFS is installed and a test registered one: how a change made
    /// outside SQLite (the sealed-page layer's rename, DC 2.8.9) is counted with the world's other calls.
    static func installedWorld(owning path: String) -> SQLiteTestWorld? {
        guard case .success(let owner) = installation else {
            return nil
        }
        return owner.world(owning: path)
    }

    /// The newest registered world whose root holds `path`.
    private func world(owning path: String) -> SQLiteTestWorld? {
        worlds.withLock { registrations in
            for registration in registrations.reversed() {
                if let world = registration.world, world.relativePath(of: path) != nil {
                    return world
                }
            }
            return nil
        }
    }

    /// `xOpen`: opens the file through the unix VFS into the inner part of `file` and attaches its context.
    fileprivate func open(
        _ context: ShimContext, _ name: sqlite3_filename?, _ file: UnsafeMutablePointer<sqlite3_file>, _ flags: Int32,
        _ outFlags: UnsafeMutablePointer<Int32>?
    ) -> Int32 {
        let unix = unsafe context.unix
        let raw = UnsafeMutableRawPointer(file)
        unsafe file.pointee.pMethods = nil
        unsafe raw.storeBytes(of: nil, toByteOffset: ShimLayout.contextOffset, as: UnsafeMutableRawPointer?.self)
        let inner = unsafe (raw + ShimLayout.innerOffset).assumingMemoryBound(to: sqlite3_file.self)
        guard let open = unsafe unix.pointee.xOpen else {
            return SQLITE_CANTOPEN
        }
        let code = unsafe open(unix, name, inner, flags, outFlags)
        guard unsafe inner.pointee.pMethods != nil else {
            return code
        }
        let opened = OpenFile(membership: unsafe membership(of: name, flags: flags))
        unsafe raw.storeBytes(
            of: Unmanaged.passRetained(opened).toOpaque(), toByteOffset: ShimLayout.contextOffset,
            as: UnsafeMutableRawPointer?.self)
        unsafe file.pointee.pMethods = UnsafePointer(context.methods)
        return code
    }

    /// The world a file joins, read from its name and open flags.
    private func membership(of name: sqlite3_filename?, flags: Int32) -> FileMembership {
        guard let name = unsafe name else {
            return .unwatched
        }
        let path = unsafe String(cString: name)
        guard let world = world(owning: path), let relative = world.relativePath(of: path) else {
            return .unwatched
        }
        let role = SQLiteFileRole(openFlags: flags)
        let createsEntry =
            flags & SQLITE_OPEN_CREATE != 0 && [SQLiteFileRole.wal, .journal, .superJournal].contains(role)
        return .world(
            world, WorldFile(absolutePath: path, relativePath: relative, role: role),
            createsEntry ? .pending(Self.folder(of: relative)) : .notNeeded)
    }

    /// `xDelete`: deletes through the unix VFS without its directory sync (a real flush), recording the sync it
    /// was asked for in the ledger of the file's world.
    fileprivate func delete(_ context: ShimContext, _ name: UnsafePointer<CChar>, syncDirectory: Int32) -> Int32 {
        let unix = unsafe context.unix
        guard let delete = unsafe unix.pointee.xDelete else {
            return IOErrorCode.delete
        }
        let path = unsafe String(cString: name)
        guard let world = world(owning: path), let relative = world.relativePath(of: path) else {
            return unsafe delete(unix, name, 0)
        }
        let file = WorldFile(absolutePath: path, relativePath: relative, role: Self.role(ofDeleted: relative))
        return world.count(.delete, file: file) {
            let code = unsafe delete(unix, name, 0)
            let folder: ImpliedDirectorySync = syncDirectory != 0 ? .directory(Self.folder(of: relative)) : .none
            return ForwardedCall(code: code, change: nil, directorySync: folder)
        }
    }

    /// The folder of a root-relative path (`""` for the root itself).
    private static func folder(of relative: String) -> String {
        guard let slash = relative.lastIndex(of: "/") else {
            return ""
        }
        return String(relative[..<slash])
    }

    /// The role of a file deleted by name: SQLite's own suffixes say which.
    private static func role(ofDeleted relative: String) -> SQLiteFileRole {
        if relative.hasSuffix("-wal") {
            .wal
        } else if relative.hasSuffix("-journal") {
            .journal
        } else if relative.contains("-mj") {
            .superJournal
        } else {
            .main
        }
    }
}

/// What the shim's C callbacks need besides the world registry, kept where the shim's `pAppData` points.
@unsafe private struct ShimContext {
    /// The unix VFS every call is forwarded to.
    let unix: UnsafeMutablePointer<sqlite3_vfs>
    /// The I/O methods of every file the shim opens.
    let methods: UnsafeMutablePointer<sqlite3_io_methods>
}

/// A weak entry of the world registry.
private struct WorldRegistration: Sendable {
    /// The world, while a test holds it.
    weak var world: SQLiteTestWorld?
}

/// Where the parts of a shim file live in the memory SQLite allocates for it (`szOsFile` bytes): the
/// `sqlite3_file` header SQLite reads, a pointer to the file's `OpenFile`, then the unix VFS's own file.
private enum ShimLayout {
    /// The offset of the context pointer.
    static let contextOffset = unsafe MemoryLayout<sqlite3_file>.stride
    /// The offset of the wrapped unix file (8-byte aligned, as the unix file needs).
    static let innerOffset = unsafe contextOffset + MemoryLayout<UnsafeMutableRawPointer>.stride
}

/// Which world, if any, a file belongs to.
private enum FileMembership: Sendable {
    /// None: the file is forwarded and its syncs skipped, nothing is counted.
    case unwatched
    /// The world, the file as it names it, and whether its first sync also syncs its folder.
    case world(SQLiteTestWorld, WorldFile, PendingDirectorySync)
}

/// Whether the unix VFS would sync a file's folder on its first sync (a journal or log it created).
private enum PendingDirectorySync: Sendable {
    /// The folder at this root-relative path is synced with the file's first sync.
    case pending(String)
    /// No folder sync is due.
    case notNeeded
}

/// The context of one open shim file.
private final class OpenFile: Sendable {
    /// Its world.
    let membership: FileMembership
    /// Whether the folder sync is still due.
    private let directorySync: Mutex<PendingDirectorySync>

    /// A context for a file with `membership`.
    init(membership: FileMembership) {
        self.membership = membership
        switch membership {
        case .unwatched: directorySync = Mutex(.notNeeded)
        case .world(_, _, let pending): directorySync = Mutex(pending)
        }
    }

    /// The folder sync this sync carries, once.
    func takeDirectorySync() -> ImpliedDirectorySync {
        directorySync.withLock { pending in
            switch pending {
            case .pending(let folder):
                pending = .notNeeded
                return .directory(folder)
            case .notNeeded:
                return .none
            }
        }
    }
}

/// A shim file's parts, read from the pointer SQLite passes.
@unsafe private struct ShimFile {
    /// The unix VFS's file.
    let inner: UnsafeMutablePointer<sqlite3_file>
    /// Its methods.
    let methods: sqlite3_io_methods
    /// The context.
    let context: OpenFile

    /// The parts of `file`; nil for a pointer that is not an open shim file.
    init?(_ file: UnsafeMutablePointer<sqlite3_file>?) {
        guard let file = unsafe file else {
            return nil
        }
        let raw = UnsafeMutableRawPointer(file)
        guard
            let context = unsafe raw.load(
                fromByteOffset: ShimLayout.contextOffset, as: UnsafeMutableRawPointer?.self)
        else {
            return nil
        }
        let inner = unsafe (raw + ShimLayout.innerOffset).assumingMemoryBound(to: sqlite3_file.self)
        guard let methods = unsafe inner.pointee.pMethods else {
            return nil
        }
        unsafe self.inner = inner
        unsafe self.methods = methods.pointee
        unsafe self.context = Unmanaged<OpenFile>.fromOpaque(context).takeUnretainedValue()
    }

    /// The bytes now at `offset ..< offset + count` that lie inside the file's current `size`.
    func bytes(at offset: Int64, count: Int, size: Int64) -> Data {
        let available = Int(clamping: max(0, min(Int64(count), size &- offset)))
        guard available > 0, let read = unsafe methods.xRead else {
            return Data()
        }
        var data = Data(count: available)
        let code = unsafe data.withUnsafeMutableBytes { buffer in
            unsafe read(inner, buffer.baseAddress, Int32(clamping: available), offset)
        }
        return code == SQLITE_OK ? data : Data()
    }

    /// The file's current size; 0 when the unix VFS cannot tell.
    func size() -> Int64 {
        guard let fileSize = unsafe methods.xFileSize else {
            return 0
        }
        var size: sqlite3_int64 = 0
        return unsafe fileSize(inner, &size) == SQLITE_OK ? size : 0
    }
}

/// `xOpen` of the shim VFS.
private func shimOpen(
    _ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ name: sqlite3_filename?, _ file: UnsafeMutablePointer<sqlite3_file>?,
    _ flags: Int32, _ outFlags: UnsafeMutablePointer<Int32>?
) -> Int32 {
    guard let vfs = unsafe vfs, let file = unsafe file, let appData = unsafe vfs.pointee.pAppData,
        case .success(let owner) = SQLiteTestVFS.installation
    else {
        return SQLITE_CANTOPEN
    }
    let context = unsafe appData.assumingMemoryBound(to: ShimContext.self).pointee
    return unsafe owner.open(context, name, file, flags, outFlags)
}

/// `xDelete` of the shim VFS.
private func shimDelete(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ name: UnsafePointer<CChar>?, _ syncDir: Int32)
    -> Int32
{
    guard let vfs = unsafe vfs, let name = unsafe name, let appData = unsafe vfs.pointee.pAppData,
        case .success(let owner) = SQLiteTestVFS.installation
    else {
        return IOErrorCode.delete
    }
    let context = unsafe appData.assumingMemoryBound(to: ShimContext.self).pointee
    return unsafe owner.delete(context, name, syncDirectory: syncDir)
}

/// `xClose`: closes the unix file and releases the context.
private func shimClose(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    guard let file = unsafe file else {
        return SQLITE_OK
    }
    let raw = UnsafeMutableRawPointer(file)
    let inner = unsafe (raw + ShimLayout.innerOffset).assumingMemoryBound(to: sqlite3_file.self)
    var code = SQLITE_OK
    if let close = unsafe inner.pointee.pMethods?.pointee.xClose {
        code = unsafe close(inner)
    }
    if let context = unsafe raw.load(fromByteOffset: ShimLayout.contextOffset, as: UnsafeMutableRawPointer?.self) {
        unsafe Unmanaged<OpenFile>.fromOpaque(context).release()
    }
    unsafe raw.storeBytes(of: nil, toByteOffset: ShimLayout.contextOffset, as: UnsafeMutableRawPointer?.self)
    unsafe file.pointee.pMethods = nil
    return code
}

/// `xRead`: forwarded.
private func shimRead(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ buffer: UnsafeMutableRawPointer?, _ amount: Int32,
    _ offset: sqlite3_int64
) -> Int32 {
    guard let shim = unsafe ShimFile(file), let read = unsafe shim.methods.xRead else {
        return IOErrorCode.read
    }
    return unsafe read(shim.inner, buffer, amount, offset)
}

/// `xWrite`: forwarded; counted, faulted and tracked in the file's world.
private func shimWrite(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ data: UnsafeRawPointer?, _ amount: Int32, _ offset: sqlite3_int64
) -> Int32 {
    guard let shim = unsafe ShimFile(file), let write = unsafe shim.methods.xWrite else {
        return IOErrorCode.write
    }
    guard case .world(let world, let identity, _) = unsafe shim.context.membership else {
        return unsafe write(shim.inner, data, amount, offset)
    }
    return world.count(.write(offset: offset, bytes: Int(amount)), file: identity) {
        var change: UnsyncedChange?
        if case .unsyncedWrites = world.tracking, let data = unsafe data {
            let size = unsafe shim.size()
            let written = unsafe Data(bytes: data, count: Int(amount))
            let replaced = unsafe shim.bytes(at: offset, count: Int(amount), size: size)
            change = UnsyncedChange(
                path: identity.absolutePath, kind: .write(offset: offset, written: written, replaced: replaced),
                sizeBefore: size)
        }
        let code = unsafe write(shim.inner, data, amount, offset)
        return ForwardedCall(code: code, change: change, directorySync: .none)
    }
}

/// `xTruncate`: forwarded; counted, faulted and tracked in the file's world.
private func shimTruncate(_ file: UnsafeMutablePointer<sqlite3_file>?, _ size: sqlite3_int64) -> Int32 {
    guard let shim = unsafe ShimFile(file), let truncate = unsafe shim.methods.xTruncate else {
        return IOErrorCode.truncate
    }
    guard case .world(let world, let identity, _) = unsafe shim.context.membership else {
        return unsafe truncate(shim.inner, size)
    }
    return world.count(.truncate(size: size), file: identity) {
        var change: UnsyncedChange?
        if case .unsyncedWrites = world.tracking {
            let before = unsafe shim.size()
            let removed = unsafe shim.bytes(at: size, count: Int(clamping: before &- size), size: before)
            change = UnsyncedChange(
                path: identity.absolutePath, kind: .truncate(size: size, removed: removed), sizeBefore: before)
        }
        let code = unsafe truncate(shim.inner, size)
        return ForwardedCall(code: code, change: change, directorySync: .none)
    }
}

/// `xSync`: never flushes; recorded in the ledger of the file's world.
private func shimSync(_ file: UnsafeMutablePointer<sqlite3_file>?, _ flags: Int32) -> Int32 {
    guard let shim = unsafe ShimFile(file) else {
        return IOErrorCode.fsync
    }
    guard case .world(let world, let identity, _) = unsafe shim.context.membership else {
        return SQLITE_OK
    }
    let context = unsafe shim.context
    return world.count(.sync(SQLiteSyncFlags(code: flags)), file: identity) {
        ForwardedCall(code: SQLITE_OK, change: nil, directorySync: context.takeDirectorySync())
    }
}

/// `xFileSize`: forwarded.
private func shimFileSize(_ file: UnsafeMutablePointer<sqlite3_file>?, _ size: UnsafeMutablePointer<sqlite3_int64>?)
    -> Int32
{
    guard let shim = unsafe ShimFile(file), let fileSize = unsafe shim.methods.xFileSize else {
        return IOErrorCode.fstat
    }
    return unsafe fileSize(shim.inner, size)
}

/// `xLock`: forwarded.
private func shimLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ level: Int32) -> Int32 {
    guard let shim = unsafe ShimFile(file), let lock = unsafe shim.methods.xLock else {
        return IOErrorCode.lock
    }
    return unsafe lock(shim.inner, level)
}

/// `xUnlock`: forwarded.
private func shimUnlock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ level: Int32) -> Int32 {
    guard let shim = unsafe ShimFile(file), let unlock = unsafe shim.methods.xUnlock else {
        return IOErrorCode.unlock
    }
    return unsafe unlock(shim.inner, level)
}

/// `xCheckReservedLock`: forwarded.
private func shimCheckReservedLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ result: UnsafeMutablePointer<Int32>?)
    -> Int32
{
    guard let shim = unsafe ShimFile(file), let check = unsafe shim.methods.xCheckReservedLock else {
        return IOErrorCode.checkReservedLock
    }
    return unsafe check(shim.inner, result)
}

/// `xFileControl`: forwarded.
private func shimFileControl(_ file: UnsafeMutablePointer<sqlite3_file>?, _ operation: Int32, _ argument: UnsafeMutableRawPointer?)
    -> Int32
{
    guard let shim = unsafe ShimFile(file), let control = unsafe shim.methods.xFileControl else {
        return SQLITE_NOTFOUND
    }
    return unsafe control(shim.inner, operation, argument)
}

/// `xSectorSize`: forwarded.
private func shimSectorSize(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    guard let shim = unsafe ShimFile(file), let sectorSize = unsafe shim.methods.xSectorSize else {
        return 4096
    }
    return unsafe sectorSize(shim.inner)
}

/// `xDeviceCharacteristics`: forwarded.
private func shimDeviceCharacteristics(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    guard let shim = unsafe ShimFile(file), let characteristics = unsafe shim.methods.xDeviceCharacteristics else {
        return 0
    }
    return unsafe characteristics(shim.inner)
}

/// `xShmMap`: forwarded (the WAL index is real shared memory).
private func shimShmMap(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ region: Int32, _ regionSize: Int32, _ extend: Int32,
    _ address: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    guard let shim = unsafe ShimFile(file), let map = unsafe shim.methods.xShmMap else {
        return IOErrorCode.shmMap
    }
    return unsafe map(shim.inner, region, regionSize, extend, address)
}

/// `xShmLock`: forwarded, except a lock asked while the file's world refuses reads (`SQLiteTestWorld.refuseReads()`),
/// which fails as an I/O error; an unlock is always forwarded.
private func shimShmLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ offset: Int32, _ count: Int32, _ flags: Int32)
    -> Int32
{
    guard let shim = unsafe ShimFile(file), let lock = unsafe shim.methods.xShmLock else {
        return IOErrorCode.shmLock
    }
    if flags & SQLITE_SHM_LOCK != 0, case .world(let world, _, _) = unsafe shim.context.membership, world.refusesReads {
        errno = EIO
        return IOErrorCode.shmLock
    }
    return unsafe lock(shim.inner, offset, count, flags)
}

/// `xShmBarrier`: forwarded.
private func shimShmBarrier(_ file: UnsafeMutablePointer<sqlite3_file>?) {
    guard let shim = unsafe ShimFile(file), let barrier = unsafe shim.methods.xShmBarrier else {
        return
    }
    unsafe barrier(shim.inner)
}

/// `xShmUnmap`: forwarded.
private func shimShmUnmap(_ file: UnsafeMutablePointer<sqlite3_file>?, _ deleteFlag: Int32) -> Int32 {
    guard let shim = unsafe ShimFile(file), let unmap = unsafe shim.methods.xShmUnmap else {
        return SQLITE_OK
    }
    return unsafe unmap(shim.inner, deleteFlag)
}

/// `xFetch`: forwarded (memory-mapped reads).
private func shimFetch(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ offset: sqlite3_int64, _ amount: Int32,
    _ pointer: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    guard let shim = unsafe ShimFile(file), let fetch = unsafe shim.methods.xFetch else {
        unsafe pointer?.pointee = nil
        return SQLITE_OK
    }
    return unsafe fetch(shim.inner, offset, amount, pointer)
}

/// `xUnfetch`: forwarded.
private func shimUnfetch(_ file: UnsafeMutablePointer<sqlite3_file>?, _ offset: sqlite3_int64, _ pointer: UnsafeMutableRawPointer?)
    -> Int32
{
    guard let shim = unsafe ShimFile(file), let unfetch = unsafe shim.methods.xUnfetch else {
        return SQLITE_OK
    }
    return unsafe unfetch(shim.inner, offset, pointer)
}
