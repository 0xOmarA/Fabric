package import Foundation
internal import SQLite3
internal import Synchronization

/// The sealed-page file layer (DC 2.8): a SQLite VFS over the process's default one that seals every page of a
/// registered file with AES-GCM (`SealedFile`, `PageCipher`), passes the registered store file it is attached to through
/// unchanged, and refuses every other file: temporary files, `VACUUM INTO`, backups, super-journals, unregistered paths.
///
/// A connection that attaches a sealed file opens its own main database on this VFS (`SQLiteFileSystem.sealedPages`),
/// so every file it opens passes here. In a test process the layer wraps the test VFS, whose world counts, faults and
/// images what the layer writes.
///
/// ```swift
/// try SealedPageVFS.registerClear(file: storeURL)
/// try SealedPageVFS.register(file: searchURL, key: key, sealedBefore: 0)
/// let connection = try SQLiteConnection(path: storeURL.path, mode: .createIfMissing, fileSystem: .sealedPages)
/// try connection.execute("ATTACH '\(searchPath)' AS search")
/// ```
///
/// Safety: each open file's context pointer and wrapped base file lie in the `szOsFile` bytes SQLite allocates for that
/// file, which registration sizes as the layer's header plus the base VFS's own `szOsFile`, and every callback reaches
/// them only through the `sqlite3_file` SQLite passes for that file. Every buffer SQLite passes is used only for the
/// `amount` bytes SQLite states, and every array handed to the base VFS is passed with its own count. The VFS, its I/O
/// methods and its context are allocated once and live for the process, as SQLite keeps the pointers.
@safe package enum SealedPageVFS {
    /// The name the layer is registered under.
    package static let name = "fabric-sealed"

    /// The registered files, by the resolved path SQLite opens them by.
    fileprivate static let registry = SealedRegistry()

    /// The layer, registered with SQLite on first use over the default VFS of that moment (the test VFS in a test
    /// process, installed first, so a power-loss test sees every write the layer makes).
    fileprivate static let installation = Result { () throws(SealedPageRegistrationError) -> SealedInstallation in
        try SealedInstallation()
    }

    /// The name of the VFS the layer forwards to: `fabric-test` in a test process, `unix` otherwise.
    package static var baseFileSystemName: String? {
        guard case .success(let installation) = installation else {
            return nil
        }
        return installation.baseName
    }

    /// Installs the layer in SQLite (once); a connection on `sealedPages` calls it before it opens.
    package static func install() throws(SealedPageRegistrationError) {
        _ = try installation.get()
    }

    /// Registers `file` as sealed under `key` before its first open; `sealedBefore` is the count of writes already
    /// sealed under this key, as the owner stored it, and `budget` the thresholds of DC 2.8.4. Registering it again
    /// with the same key keeps the registration and its work, and raises its total to `sealedBefore` when that is
    /// higher; no registration ever lowers it. Refuses a path that is a link, not a regular file, has
    /// another link, or is the same file as a registered store file (DC 2.8.6, finding 1).
    package static func register(
        file: URL, key: PageKey, sealedBefore: UInt64, budget: SealedWriteBudget = .standard
    ) throws(SealedPageRegistrationError) {
        try install()
        let path = resolvedPath(file)
        try registry.add(path, .sealed(SealedFile(path: path, key: key, sealedBefore: sealedBefore, budget: budget)))
    }

    /// Registers `file`, a store file a connection opens on the layer, to be passed through unchanged; refuses the
    /// same file as a registered sealed one.
    package static func registerClear(file: URL) throws(SealedPageRegistrationError) {
        try install()
        try registry.add(resolvedPath(file), .clear)
    }

    /// Forgets `file`: no new open of it succeeds. Handles already open keep their registration until they close.
    package static func forget(file: URL) {
        registry.remove(resolvedPath(file))
    }

    /// The work done for the sealed file `file` since it was registered; nil when it is not registered sealed.
    package static func work(file: URL) -> SealedPageWork? {
        registry.sealed(resolvedPath(file))?.work
    }

    /// Where the sealed file `file` stands against its key's budget; nil when it is not registered sealed.
    package static func writeState(file: URL) -> SealedWriteState? {
        registry.sealed(resolvedPath(file))?.writeState
    }

    /// Whether the sealed file `file` is closed to changes after a page failed to authenticate (DC 2.8.7).
    package static func refusesChanges(file: URL) -> Bool? {
        registry.sealed(resolvedPath(file))?.refusesChanges
    }

    /// Hands every whole WAL frame written to the sealed file `file` on as a header then a page, as stock SQLite writes
    /// them, so a test runs that order on this build (DC 2.8.12, finding 10).
    package static func splitFrameWrites(file: URL) {
        registry.sealed(resolvedPath(file))?.splitsFrameWrites = true
    }

    /// Opens refused since the process started: nameless and temporary files, unregistered paths, journals of sealed
    /// files, super-journals, links and files that are not their own. Process-wide, so it moves with every test of the
    /// process; a refusal that names a sealed file is also counted in that file's own work (`SealedPageWork.refusedOpens`).
    package static var refusedOpens: Int64 {
        registry.refusedOpens
    }

    /// Deletes `file` through the base VFS, as SQLite would (so a test world counts it); true when it is gone.
    package static func delete(file: URL) -> Bool {
        guard case .success(let installation) = installation, let base = unsafe sqlite3_vfs_find(installation.baseName),
            let delete = unsafe base.pointee.xDelete
        else {
            return false
        }
        let path = file.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) || FileIdentity.of(path) != nil else {
            return true
        }
        return unsafe delete(base, path, 1) == SQLITE_OK
    }

    /// Renames `next` over `current` in one step (`rename(2)`: the name points at the old file or the new one, never at
    /// neither) and then syncs their folder with `F_FULLFSYNC` (DC 2.8.9). Refused while `current`'s WAL or shared
    /// memory exists (a connection may still have it open). In a test process the rename and the folder sync are
    /// counted calls of the world that holds the folder, so a power cut can fall between them and lose the rename.
    package static func replace(_ current: URL, with next: URL) -> Bool {
        let target = resolvedPath(current)
        let source = resolvedPath(next)
        guard !FileManager.default.fileExists(atPath: target + "-wal"), !FileManager.default.fileExists(atPath: target + "-shm")
        else {
            return false
        }
        let folder = (target as NSString).deletingLastPathComponent
        let perform = { unsafe rename(source, target) == 0 }
        var renamed: Bool?
        #if DEBUG
            if let world = SQLiteTestVFS.installedWorld(owning: target) {
                let done = world.countRename(source, to: target, perform: perform)
                if done {
                    world.countFolderSync(folder)
                }
                renamed = done
            }
        #endif
        let succeeded = renamed ?? perform()
        let descriptor = unsafe open(folder, O_RDONLY)
        if descriptor >= 0 {
            _ = fcntl(descriptor, F_FULLFSYNC)
            _ = close(descriptor)
        }
        return succeeded
    }

    /// The path SQLite's unix VFS opens `file` by. Resolve the directory with realpath because Foundation can
    /// shorten `/private/tmp` back to the symlink `/tmp`. Keep the filename for SQLite's NOFOLLOW check.
    package static func resolvedPath(_ file: URL) -> String {
        unsafe file.deletingLastPathComponent().withUnsafeFileSystemRepresentation { path in
            guard let path = unsafe path, let resolved = unsafe realpath(path, nil) else {
                return file.path(percentEncoded: false)
            }
            defer { unsafe free(resolved) }
            let folder = unsafe String(cString: resolved)
            return folder + (folder == "/" ? "" : "/") + file.lastPathComponent
        }
    }

    /// What an open of `path` with `flags` is, or nil when the layer refuses it (counted).
    fileprivate static func membership(of path: String, flags: Int32) -> SealedMembership? {
        let found = registry.membership(path: path, flags: flags)
        if found == nil {
            registry.countRefusal()
        }
        return found
    }

    /// Counts a refused open.
    fileprivate static func countRefusal() {
        registry.countRefusal()
    }
}

extension SealedPageVFS {
    /// Whether the files `path` names are the ones `membership` says (finding 1): a sealed file's own names are no link
    /// and have one link (the database file's `-wal` and `-shm` too) and none is a registered store file; a store file
    /// is no registered sealed file.
    fileprivate static func identityAdmits(_ path: String, _ membership: SealedMembership) -> Bool {
        let others = registry.paths(other: membership)
        switch membership {
        case .clear:
            return others.allSatisfy { !FileIdentity.same(path, $0) }
        case .sealed(_, let role):
            let names = role == .database ? [path, path + "-wal", path + "-shm"] : [path]
            return names.allSatisfy(FileIdentity.ownFile) && others.allSatisfy { !FileIdentity.same(path, $0) }
        }
    }

    /// The first frame of the WAL beside the database file at `path` (the 4120 bytes after its header), nil when the
    /// WAL holds none.
    fileprivate static func firstFrame(ofLogBeside path: String) -> [UInt8]? {
        guard let handle = FileHandle(forReadingAtPath: path + "-wal") else {
            return nil
        }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(SealedLayout.walHeader))) != nil,
            let frame = try? handle.read(upToCount: SealedLayout.frame), frame.count == SealedLayout.frame
        else {
            return nil
        }
        return Array(frame)
    }
}

/// A registration.
enum SealedRegistration: Sendable {
    /// Passed through unchanged.
    case clear
    /// Sealed.
    case sealed(SealedFile)
}

/// What an open file of the layer is.
enum SealedMembership: Sendable {
    /// A store file, passed through.
    case clear
    /// A sealed database's file of `role`.
    case sealed(SealedFile, SealedRole)
}

/// The registered files.
private final class SealedRegistry: Sendable {
    /// Registrations by path.
    private let files = Mutex<[String: SealedRegistration]>([:])
    /// Refused opens.
    private let refusals = Atomic<Int64>(0)

    /// Adds `registration` at `path`; the same sealed key or a second clear registration keeps what is there. A
    /// sealed path must be the file's own (no link, one link) and no registered store file; a store file must not be
    /// a registered sealed file.
    func add(_ path: String, _ registration: SealedRegistration) throws(SealedPageRegistrationError) {
        if case .sealed = registration, !FileIdentity.ownFile(path) {
            throw .notOwnFile(path: path)
        }
        let outcome = files.withLock { files -> SealedPageRegistrationError? in
            let others = files.filter { $0.key != path }
            switch registration {
            case .sealed:
                for (other, kind) in others {
                    if case .clear = kind, FileIdentity.same(path, other) {
                        return .notOwnFile(path: path)
                    }
                }
            case .clear:
                for (other, kind) in others {
                    if case .sealed = kind, FileIdentity.same(path, other) {
                        return .notOwnFile(path: path)
                    }
                }
            }
            switch (files[path], registration) {
            case (nil, _):
                files[path] = registration
                return nil
            case (.clear, .clear):
                return nil
            case (.sealed(let existing), .sealed(let new)):
                guard existing.key.sameKey(as: new.key) else {
                    return .registeredDifferently(path: path)
                }
                // The same key again: the registration and its work stay, and a higher stored count takes effect.
                existing.raiseCount(to: new.total)
                return nil
            case (.clear, .sealed), (.sealed, .clear):
                return .registeredDifferently(path: path)
            }
        }
        if let outcome {
            throw outcome
        }
    }

    /// Removes `path`.
    func remove(_ path: String) {
        files.withLock { _ = $0.removeValue(forKey: path) }
    }

    /// The sealed registration of `path`.
    func sealed(_ path: String) -> SealedFile? {
        files.withLock { files in
            if case .sealed(let file) = files[path] { file } else { nil }
        }
    }

    /// The sealed registration `path` names: the file itself or its WAL, journal or shared memory.
    func sealedFile(naming path: String) -> SealedFile? {
        for suffix in ["", "-wal", "-journal", "-shm"] where path.hasSuffix(suffix) {
            if let file = sealed(String(path.dropLast(suffix.count))) {
                return file
            }
        }
        return nil
    }

    /// The sealed registration whose WAL or journal `path` names, with the suffix's role.
    func owner(of path: String, suffix: String) -> SealedFile? {
        guard path.hasSuffix(suffix) else {
            return nil
        }
        return sealed(String(path.dropLast(suffix.count)))
    }

    /// The paths of every registration of the other kind than `membership`.
    func paths(other membership: SealedMembership) -> [String] {
        files.withLock { files in
            files.compactMap { path, kind in
                switch (membership, kind) {
                case (.clear, .sealed), (.sealed, .clear): path
                case (.clear, .clear), (.sealed, .sealed): nil
                }
            }
        }
    }

    /// What an open of `path` with `flags` is: a registered file or its WAL, or a store file's journal; nil for
    /// anything else (temporary, super-journal, a sealed file's journal, unregistered).
    func membership(path: String, flags: Int32) -> SealedMembership? {
        let candidates: [(suffix: String, flag: Int32, role: SealedRole?)] = [
            ("", SQLITE_OPEN_MAIN_DB, .database), ("-wal", SQLITE_OPEN_WAL, .wal), ("-journal", SQLITE_OPEN_MAIN_JOURNAL, nil),
        ]
        guard let match = candidates.first(where: { flags & $0.flag != 0 }), path.hasSuffix(match.suffix) else {
            return nil
        }
        let owner = String(path.dropLast(match.suffix.count))
        return files.withLock { files -> SealedMembership? in
            switch files[owner] {
            case nil: nil
            case .clear: .clear
            case .sealed(let file): match.role.map { .sealed(file, $0) }
            }
        }
    }

    /// Counts a refused open.
    func countRefusal() {
        refusals.add(1, ordering: .relaxed)
    }

    /// Refused opens.
    var refusedOpens: Int64 {
        refusals.load(ordering: .relaxed)
    }
}

/// The installed layer: the `sqlite3_vfs` SQLite holds, its I/O methods and the base VFS. Allocated once, never freed.
private final class SealedInstallation: Sendable {
    /// The base VFS's name.
    let baseName: String

    /// Builds the layer over the default VFS and registers it (not as the default).
    init() throws(SealedPageRegistrationError) {
        #if DEBUG
            SQLiteTestVFS.installInTestProcess()
        #endif
        guard let base = unsafe sqlite3_vfs_find(nil), let baseName = unsafe base.pointee.zName else {
            throw .installationFailed(code: SQLITE_ERROR)
        }
        self.baseName = unsafe String(cString: baseName)
        let vfs = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        unsafe vfs.initialize(to: sqlite3_vfs())
        unsafe vfs.pointee.iVersion = 2
        unsafe vfs.pointee.szOsFile = Int32(truncatingIfNeeded: SealedLayoutOfHandle.innerOffset) &+ base.pointee.szOsFile
        unsafe vfs.pointee.mxPathname = base.pointee.mxPathname
        unsafe vfs.pointee.zName = UnsafePointer(strdup(SealedPageVFS.name))
        unsafe vfs.pointee.xOpen = layerOpen
        unsafe vfs.pointee.xDelete = layerDelete
        unsafe vfs.pointee.xAccess = layerAccess
        unsafe vfs.pointee.xFullPathname = layerFullPathname
        unsafe vfs.pointee.xRandomness = layerRandomness
        unsafe vfs.pointee.xSleep = layerSleep
        unsafe vfs.pointee.xCurrentTime = layerCurrentTime
        unsafe vfs.pointee.xGetLastError = layerGetLastError
        unsafe vfs.pointee.xCurrentTimeInt64 = layerCurrentTimeInt64
        let methods = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        unsafe methods.initialize(
            to: sqlite3_io_methods(
                iVersion: 3, xClose: layerClose, xRead: layerRead, xWrite: layerWrite, xTruncate: layerTruncate,
                xSync: layerSync, xFileSize: layerFileSize, xLock: layerLock, xUnlock: layerUnlock,
                xCheckReservedLock: layerCheckReservedLock, xFileControl: layerFileControl, xSectorSize: layerSectorSize,
                xDeviceCharacteristics: layerDeviceCharacteristics, xShmMap: layerShmMap, xShmLock: layerShmLock,
                xShmBarrier: layerShmBarrier, xShmUnmap: layerShmUnmap, xFetch: layerFetch, xUnfetch: layerUnfetch))
        let context = UnsafeMutablePointer<LayerContext>.allocate(capacity: 1)
        unsafe context.initialize(to: LayerContext(base: base, methods: methods))
        unsafe vfs.pointee.pAppData = UnsafeMutableRawPointer(context)
        let status = unsafe sqlite3_vfs_register(vfs, 0)
        guard status == SQLITE_OK else {
            throw .installationFailed(code: status)
        }
    }
}

/// What the callbacks need: the base VFS and the layer's I/O methods, where the layer's `pAppData` points.
@unsafe private struct LayerContext {
    /// The base VFS every call is forwarded to.
    let base: UnsafeMutablePointer<sqlite3_vfs>
    /// The I/O methods of every file the layer opens.
    let methods: UnsafeMutablePointer<sqlite3_io_methods>
}

/// Where the parts of a layer file live in the `szOsFile` bytes SQLite allocates: the `sqlite3_file` header SQLite
/// reads, a pointer to the file's `LayerOpenFile`, then the base VFS's own file.
private enum SealedLayoutOfHandle {
    /// The offset of the context pointer.
    static let contextOffset = unsafe MemoryLayout<sqlite3_file>.stride
    /// The offset of the wrapped base file (8-byte aligned, as the base file needs).
    static let innerOffset = unsafe contextOffset + MemoryLayout<UnsafeMutableRawPointer>.stride
}

/// The context of one open layer file, retained by the handle from open to close.
private final class LayerOpenFile: Sendable {
    /// What the file is.
    let membership: SealedMembership

    /// A context for `membership`.
    init(membership: SealedMembership) {
        self.membership = membership
    }
}

/// A layer file's parts, read from the pointer SQLite passes.
@unsafe private struct LayerFile {
    /// The base VFS's file.
    let inner: UnsafeMutablePointer<sqlite3_file>
    /// Its methods.
    let methods: sqlite3_io_methods
    /// The context.
    let context: LayerOpenFile

    /// The parts of `file`; nil for a pointer that is not an open layer file.
    init?(_ file: UnsafeMutablePointer<sqlite3_file>?) {
        guard let file = unsafe file else {
            return nil
        }
        let raw = UnsafeMutableRawPointer(file)
        guard
            let context = unsafe raw.load(
                fromByteOffset: SealedLayoutOfHandle.contextOffset, as: UnsafeMutableRawPointer?.self)
        else {
            return nil
        }
        let inner = unsafe (raw + SealedLayoutOfHandle.innerOffset).assumingMemoryBound(to: sqlite3_file.self)
        guard let methods = unsafe inner.pointee.pMethods else {
            return nil
        }
        unsafe self.inner = inner
        unsafe self.methods = methods.pointee
        unsafe self.context = Unmanaged<LayerOpenFile>.fromOpaque(context).takeUnretainedValue()
    }

    /// The base file as the safe core reads it: each read into a Swift array of exactly `count` bytes, which the base
    /// VFS fills (zero-filling past the end on a short read) and never writes past.
    var base: BaseFile {
        let inner = unsafe inner
        let methods = unsafe methods
        return BaseFile(
            read: { offset, count in
                var bytes = [UInt8](repeating: 0, count: count)
                guard count > 0, let read = unsafe methods.xRead else {
                    return BaseRead(bytes: bytes, code: count > 0 ? SealedCode.read : SQLITE_OK)
                }
                let code = bytes.withUnsafeMutableBytes { buffer in
                    unsafe read(inner, buffer.baseAddress, Int32(clamping: buffer.count), offset)
                }
                return BaseRead(bytes: bytes, code: code)
            },
            size: {
                guard let fileSize = unsafe methods.xFileSize else {
                    return nil
                }
                var size: sqlite3_int64 = 0
                return unsafe fileSize(inner, &size) == SQLITE_OK ? size : nil
            })
    }

    /// Writes `bytes` at `offset` through the base file; the pointer covers exactly the array's own count.
    func write(_ bytes: [UInt8], at offset: Int64) -> Int32 {
        guard let write = unsafe methods.xWrite else {
            return SealedCode.write
        }
        return bytes.withUnsafeBytes { buffer in
            unsafe write(inner, buffer.baseAddress, Int32(clamping: buffer.count), offset)
        }
    }
}

/// Zeroing of buffers that held opened pages (DC 2.8.8), by `memset_s`, which the compiler may not remove.
enum SealedBuffer {
    /// Zeroes every byte of `bytes`.
    static func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else {
                return
            }
            _ = unsafe memset_s(address, buffer.count, 0, buffer.count)
        }
    }
}

// MARK: VFS callbacks

/// The context behind `vfs`, or nil.
private func layerContext(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?) -> LayerContext? {
    guard let vfs = unsafe vfs, let appData = unsafe vfs.pointee.pAppData else {
        return nil
    }
    return unsafe appData.assumingMemoryBound(to: LayerContext.self).pointee
}

/// `xOpen`: opens a registered file (or its WAL, or a store file's journal) through the base VFS into the inner part of
/// `file`, and refuses everything else (DC 2.8.6). A sealed file's open also checks that its names are its own (no link,
/// one link) and no store file; a store file's, that it is no sealed file (finding 1). The open of a sealed database
/// file first deletes a journal found beside it, unread (finding 2), and then checks page 1, or the WAL's first frame
/// while the file has no pages, under the registered key before SQLite reads anything (finding 4).
private func layerOpen(
    _ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ name: sqlite3_filename?, _ file: UnsafeMutablePointer<sqlite3_file>?,
    _ flags: Int32, _ outFlags: UnsafeMutablePointer<Int32>?
) -> Int32 {
    guard let context = unsafe layerContext(vfs), let file = unsafe file, let open = unsafe context.base.pointee.xOpen else {
        return SQLITE_CANTOPEN
    }
    let raw = UnsafeMutableRawPointer(file)
    unsafe file.pointee.pMethods = nil
    unsafe raw.storeBytes(of: nil, toByteOffset: SealedLayoutOfHandle.contextOffset, as: UnsafeMutableRawPointer?.self)
    guard let name = unsafe name else {
        SealedPageVFS.countRefusal()
        return SQLITE_CANTOPEN
    }
    let path = unsafe String(cString: name)
    guard let membership = SealedPageVFS.membership(of: path, flags: flags), SealedPageVFS.identityAdmits(path, membership)
    else {
        SealedPageVFS.countRefusal()
        SealedPageVFS.registry.sealedFile(naming: path)?.countRefusedOpen()
        return SQLITE_CANTOPEN
    }
    if case .sealed(let sealed, .database) = membership, FileIdentity.of(path + "-journal") != nil,
        let delete = unsafe context.base.pointee.xDelete
    {
        _ = unsafe delete(context.base, path + "-journal", 1)
        sealed.countJournalDeleted()
    }
    let inner = unsafe (raw + SealedLayoutOfHandle.innerOffset).assumingMemoryBound(to: sqlite3_file.self)
    let code = unsafe open(context.base, name, inner, flags, outFlags)
    guard unsafe inner.pointee.pMethods != nil else {
        return code
    }
    unsafe raw.storeBytes(
        of: Unmanaged.passRetained(LayerOpenFile(membership: membership)).toOpaque(),
        toByteOffset: SealedLayoutOfHandle.contextOffset, as: UnsafeMutableRawPointer?.self)
    unsafe file.pointee.pMethods = UnsafePointer(context.methods)
    if case .sealed(let sealed, .database) = membership, let layer = unsafe LayerFile(file),
        !sealed.admitsOpening(base: unsafe layer.base, firstFrame: SealedPageVFS.firstFrame(ofLogBeside: path))
    {
        _ = unsafe layerClose(file)
        return SQLITE_CANTOPEN
    }
    return code
}

/// `xDelete`: forwarded to the base VFS with its own pointer, except the WAL of a sealed file closed to changes, which
/// stays (DC 2.8.7, finding 4).
private func layerDelete(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ name: UnsafePointer<CChar>?, _ syncDir: Int32) -> Int32 {
    guard let context = unsafe layerContext(vfs), let delete = unsafe context.base.pointee.xDelete, let name = unsafe name else {
        return SealedCode.delete
    }
    if SealedPageVFS.registry.owner(of: unsafe String(cString: name), suffix: "-wal")?.refusesChanges == true {
        return SealedCode.delete
    }
    return unsafe delete(context.base, name, syncDir)
}

/// `xAccess`: forwarded, except that a sealed file's rollback journal is answered as absent, so SQLite never plays a
/// planted journal back into the file (DC 2.8.6, finding 2).
private func layerAccess(
    _ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ name: UnsafePointer<CChar>?, _ flags: Int32,
    _ result: UnsafeMutablePointer<Int32>?
) -> Int32 {
    guard let context = unsafe layerContext(vfs), let access = unsafe context.base.pointee.xAccess, let name = unsafe name else {
        return SQLITE_IOERR | (13 << 8)
    }
    if SealedPageVFS.registry.owner(of: unsafe String(cString: name), suffix: "-journal") != nil {
        unsafe result?.pointee = 0
        return SQLITE_OK
    }
    return unsafe access(context.base, name, flags, result)
}

/// `xFullPathname`: forwarded; the base VFS writes at most `count` bytes, as SQLite sized the buffer.
private func layerFullPathname(
    _ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ name: UnsafePointer<CChar>?, _ count: Int32,
    _ out: UnsafeMutablePointer<CChar>?
) -> Int32 {
    guard let context = unsafe layerContext(vfs), let full = unsafe context.base.pointee.xFullPathname else {
        return SQLITE_CANTOPEN
    }
    return unsafe full(context.base, name, count, out)
}

/// `xRandomness`: forwarded; the base VFS writes at most `count` bytes.
private func layerRandomness(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ count: Int32, _ out: UnsafeMutablePointer<CChar>?)
    -> Int32
{
    guard let context = unsafe layerContext(vfs), let randomness = unsafe context.base.pointee.xRandomness else {
        return 0
    }
    return unsafe randomness(context.base, count, out)
}

/// `xSleep`: forwarded.
private func layerSleep(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ microseconds: Int32) -> Int32 {
    guard let context = unsafe layerContext(vfs), let pause = unsafe context.base.pointee.xSleep else {
        return 0
    }
    return unsafe pause(context.base, microseconds)
}

/// `xCurrentTime`: forwarded.
private func layerCurrentTime(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ time: UnsafeMutablePointer<Double>?) -> Int32 {
    guard let context = unsafe layerContext(vfs), let current = unsafe context.base.pointee.xCurrentTime else {
        return SQLITE_ERROR
    }
    return unsafe current(context.base, time)
}

/// `xGetLastError`: forwarded; the base VFS writes at most `count` bytes.
private func layerGetLastError(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ count: Int32, _ out: UnsafeMutablePointer<CChar>?)
    -> Int32
{
    guard let context = unsafe layerContext(vfs), let last = unsafe context.base.pointee.xGetLastError else {
        return 0
    }
    return unsafe last(context.base, count, out)
}

/// `xCurrentTimeInt64`: forwarded.
private func layerCurrentTimeInt64(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ time: UnsafeMutablePointer<sqlite3_int64>?)
    -> Int32
{
    guard let context = unsafe layerContext(vfs), let current = unsafe context.base.pointee.xCurrentTimeInt64 else {
        return SQLITE_ERROR
    }
    return unsafe current(context.base, time)
}

// MARK: I/O callbacks

/// `xClose`: closes the base file and releases the context.
private func layerClose(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    guard let file = unsafe file else {
        return SQLITE_OK
    }
    let raw = UnsafeMutableRawPointer(file)
    let inner = unsafe (raw + SealedLayoutOfHandle.innerOffset).assumingMemoryBound(to: sqlite3_file.self)
    var code = SQLITE_OK
    if let close = unsafe inner.pointee.pMethods?.pointee.xClose {
        code = unsafe close(inner)
    }
    if let context = unsafe raw.load(fromByteOffset: SealedLayoutOfHandle.contextOffset, as: UnsafeMutableRawPointer?.self) {
        unsafe Unmanaged<LayerOpenFile>.fromOpaque(context).release()
    }
    unsafe raw.storeBytes(of: nil, toByteOffset: SealedLayoutOfHandle.contextOffset, as: UnsafeMutableRawPointer?.self)
    unsafe file.pointee.pMethods = nil
    return code
}

/// `xRead`: a clear file or a journal forwarded; a sealed database or WAL read through `SealedFile.read`, whose answer
/// has exactly `amount` bytes and is copied into SQLite's buffer of `amount` bytes.
private func layerRead(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ buffer: UnsafeMutableRawPointer?, _ amount: Int32,
    _ offset: sqlite3_int64
) -> Int32 {
    guard let layer = unsafe LayerFile(file), let read = unsafe layer.methods.xRead else {
        return SealedCode.read
    }
    guard case .sealed(let sealed, let role) = unsafe layer.context.membership else {
        return unsafe read(layer.inner, buffer, amount, offset)
    }
    guard let buffer = unsafe buffer, amount >= 0 else {
        return SealedCode.read
    }
    var answer = unsafe sealed.read(role: role, offset: offset, count: Int(amount), base: layer.base)
    defer { SealedBuffer.wipe(&answer.bytes) }
    guard answer.bytes.count == Int(amount) else {
        return SealedCode.read
    }
    answer.bytes.withUnsafeBytes { source in
        guard let start = source.baseAddress else {
            return
        }
        unsafe buffer.copyMemory(from: start, byteCount: source.count)
    }
    return answer.code
}

/// `xWrite`: a clear file forwarded; a sealed file's write planned by `SealedFile.write` from a copy of SQLite's
/// `amount` bytes, then written array by array.
private func layerWrite(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ data: UnsafeRawPointer?, _ amount: Int32, _ offset: sqlite3_int64
) -> Int32 {
    guard let layer = unsafe LayerFile(file), let write = unsafe layer.methods.xWrite else {
        return SealedCode.write
    }
    guard case .sealed(let sealed, let role) = unsafe layer.context.membership else {
        return unsafe write(layer.inner, data, amount, offset)
    }
    guard let data = unsafe data, amount >= 0 else {
        return SealedCode.write
    }
    var bytes = unsafe Array(UnsafeRawBufferPointer(start: data, count: Int(amount)))
    defer { SealedBuffer.wipe(&bytes) }
    switch unsafe sealed.write(role: role, offset: offset, bytes: bytes, base: layer.base) {
    case .refuse(let code):
        return code
    case .writes(let writes):
        for planned in writes {
            let code = unsafe layer.write(planned.bytes, at: planned.offset)
            guard code == SQLITE_OK else {
                return code
            }
        }
        return SQLITE_OK
    }
}

/// `xTruncate`: forwarded.
private func layerTruncate(_ file: UnsafeMutablePointer<sqlite3_file>?, _ size: sqlite3_int64) -> Int32 {
    guard let layer = unsafe LayerFile(file), let truncate = unsafe layer.methods.xTruncate else {
        return SealedCode.truncate
    }
    if case .sealed(let sealed, let role) = unsafe layer.context.membership {
        guard !sealed.refusesChanges else {
            sealed.countRefusedWrite()
            return SealedCode.truncate
        }
        if role == .wal {
            sealed.forgetPendingFrames()
        }
    }
    return unsafe truncate(layer.inner, size)
}

/// `xSync`: forwarded.
private func layerSync(_ file: UnsafeMutablePointer<sqlite3_file>?, _ flags: Int32) -> Int32 {
    guard let layer = unsafe LayerFile(file), let sync = unsafe layer.methods.xSync else {
        return SealedCode.sync
    }
    if case .sealed(let sealed, _) = unsafe layer.context.membership, sealed.refusesChanges {
        return SealedCode.sync
    }
    return unsafe sync(layer.inner, flags)
}

/// `xFileSize`: forwarded (a sealed page is as long as an open one).
private func layerFileSize(_ file: UnsafeMutablePointer<sqlite3_file>?, _ size: UnsafeMutablePointer<sqlite3_int64>?)
    -> Int32
{
    guard let layer = unsafe LayerFile(file), let fileSize = unsafe layer.methods.xFileSize else {
        return SQLITE_IOERR | (7 << 8)
    }
    return unsafe fileSize(layer.inner, size)
}

/// `xLock`: forwarded.
private func layerLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ level: Int32) -> Int32 {
    guard let layer = unsafe LayerFile(file), let lock = unsafe layer.methods.xLock else {
        return SQLITE_IOERR | (15 << 8)
    }
    return unsafe lock(layer.inner, level)
}

/// `xUnlock`: forwarded.
private func layerUnlock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ level: Int32) -> Int32 {
    guard let layer = unsafe LayerFile(file), let unlock = unsafe layer.methods.xUnlock else {
        return SQLITE_IOERR | (8 << 8)
    }
    return unsafe unlock(layer.inner, level)
}

/// `xCheckReservedLock`: forwarded.
private func layerCheckReservedLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ result: UnsafeMutablePointer<Int32>?)
    -> Int32
{
    guard let layer = unsafe LayerFile(file), let check = unsafe layer.methods.xCheckReservedLock else {
        return SQLITE_IOERR | (14 << 8)
    }
    return unsafe check(layer.inner, result)
}

/// `xFileControl`: forwarded, except for a sealed file: its memory-map limit is always set to 0, so SQLite reads its
/// pages through `xRead`, and its WAL is never kept after the last close (DC 2.8.6). The argument of
/// `SQLITE_FCNTL_MMAP_SIZE` is one `sqlite3_int64`, that of `SQLITE_FCNTL_PERSIST_WAL` one `int`.
private func layerFileControl(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ operation: Int32, _ argument: UnsafeMutableRawPointer?
) -> Int32 {
    guard let layer = unsafe LayerFile(file), let control = unsafe layer.methods.xFileControl else {
        return SQLITE_NOTFOUND
    }
    guard case .sealed = unsafe layer.context.membership, let argument = unsafe argument else {
        return unsafe control(layer.inner, operation, argument)
    }
    switch operation {
    case SQLITE_FCNTL_MMAP_SIZE:
        unsafe argument.storeBytes(of: sqlite3_int64(0), as: sqlite3_int64.self)
        return unsafe control(layer.inner, operation, argument)
    case SQLITE_FCNTL_PERSIST_WAL:
        // The WAL and `-shm` go at the last clean close (finding 3): persistence is set off and reported off.
        unsafe argument.storeBytes(of: Int32(0), as: Int32.self)
        let code = unsafe control(layer.inner, operation, argument)
        unsafe argument.storeBytes(of: Int32(0), as: Int32.self)
        return code
    default:
        return unsafe control(layer.inner, operation, argument)
    }
}

/// `xSectorSize`: forwarded.
private func layerSectorSize(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    guard let layer = unsafe LayerFile(file), let sectorSize = unsafe layer.methods.xSectorSize else {
        return 4096
    }
    return unsafe sectorSize(layer.inner)
}

/// `xDeviceCharacteristics`: forwarded; a sealed file also reports power-safe overwrite, so SQLite never pads or
/// splits a WAL frame at the sync point (finding 10).
private func layerDeviceCharacteristics(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    guard let layer = unsafe LayerFile(file), let characteristics = unsafe layer.methods.xDeviceCharacteristics else {
        return 0
    }
    let own = unsafe characteristics(layer.inner)
    guard case .sealed = unsafe layer.context.membership else {
        return own
    }
    return own | SQLITE_IOCAP_POWERSAFE_OVERWRITE
}

/// `xShmMap`: forwarded (the WAL index is the base VFS's shared memory; it holds no page content, DC 2.8.6).
private func layerShmMap(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ region: Int32, _ regionSize: Int32, _ extend: Int32,
    _ address: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    guard let layer = unsafe LayerFile(file), let map = unsafe layer.methods.xShmMap else {
        return SQLITE_IOERR | (21 << 8)
    }
    return unsafe map(layer.inner, region, regionSize, extend, address)
}

/// `xShmLock`: forwarded.
private func layerShmLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ offset: Int32, _ count: Int32, _ flags: Int32)
    -> Int32
{
    guard let layer = unsafe LayerFile(file), let lock = unsafe layer.methods.xShmLock else {
        return SQLITE_IOERR | (20 << 8)
    }
    return unsafe lock(layer.inner, offset, count, flags)
}

/// `xShmBarrier`: forwarded.
private func layerShmBarrier(_ file: UnsafeMutablePointer<sqlite3_file>?) {
    guard let layer = unsafe LayerFile(file), let barrier = unsafe layer.methods.xShmBarrier else {
        return
    }
    unsafe barrier(layer.inner)
}

/// `xShmUnmap`: forwarded.
private func layerShmUnmap(_ file: UnsafeMutablePointer<sqlite3_file>?, _ deleteFlag: Int32) -> Int32 {
    guard let layer = unsafe LayerFile(file), let unmap = unsafe layer.methods.xShmUnmap else {
        return SQLITE_OK
    }
    return unsafe unmap(layer.inner, deleteFlag)
}

/// `xFetch`: a sealed file is never mapped (the answer is "no mapping", so SQLite reads it); a clear file forwarded.
private func layerFetch(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ offset: sqlite3_int64, _ amount: Int32,
    _ pointer: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    guard let layer = unsafe LayerFile(file), case .clear = unsafe layer.context.membership,
        let fetch = unsafe layer.methods.xFetch
    else {
        unsafe pointer?.pointee = nil
        return SQLITE_OK
    }
    return unsafe fetch(layer.inner, offset, amount, pointer)
}

/// `xUnfetch`: nothing for a sealed file, which never maps; a clear file forwarded.
private func layerUnfetch(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ offset: sqlite3_int64, _ pointer: UnsafeMutableRawPointer?
) -> Int32 {
    guard let layer = unsafe LayerFile(file), case .clear = unsafe layer.context.membership,
        let unfetch = unsafe layer.methods.xUnfetch
    else {
        return SQLITE_OK
    }
    return unsafe unfetch(layer.inner, offset, pointer)
}
