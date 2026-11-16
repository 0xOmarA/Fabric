internal import Foundation

/// Which writes a simulated power cut loses. Only writes that no `xSync` of their file covered can be lost: a
/// sync returned, so the file's data is on the medium (the trust boundary of DC 20.3: Fabric proves it issues the
/// syncs and orders its files; that `F_FULLFSYNC` reaches the medium is Apple's and SQLite's promise).
///
/// A crash test cuts power at an I/O ordinal and opens the image: a power-safe file must keep every commit whose
/// write returned, a crash-safe file must open holding a prefix of its commits (CR-POWER).
package enum PowerLossModel: Sendable, Hashable {
    /// Every unsynced write and truncate is lost: each file holds what its last sync covered.
    case allUnsyncedWritesLost
    /// Each unsynced write or truncate is lost or kept by a coin the seed decides, independently of the others;
    /// kept ones land in their original order. The same seed loses the same changes.
    case seededSubsetLost(seed: UInt64)
    /// The changes before one unsynced write of more than two bytes (picked by the seed) are kept, the changes
    /// after it are lost, and of that write only a prefix landed, ending inside a 512-byte sector of the file: a
    /// torn sector. With no such write every unsynced change is lost.
    case tornSector(seed: UInt64)
}

/// Whether a world keeps what a power cut would need: the pre-image of every unsynced write. Off, a world only
/// counts and faults its I/O, which costs nothing extra per write.
package enum PowerLossTracking: Sendable, Hashable {
    /// No pre-images; `cutPower` is not available.
    case off
    /// Each write and truncate keeps the bytes it replaced until a sync of its file covers it.
    case unsyncedWrites
}

/// Why building a power-loss image failed.
package enum PowerLossFailure: Error, Sendable, Equatable {
    /// The world does not track unsynced writes (`PowerLossTracking.off`), so it cannot tell what a cut loses.
    case notTracked
    /// Copying the world's root or rewriting a copied file failed.
    case fileSystem(path: String, reason: String)
}

/// One change to a file that no sync covered yet, with what it replaced, so a power cut can undo it.
struct UnsyncedChange: Sendable {
    /// The file's absolute path.
    let path: String
    /// The change.
    let kind: UnsyncedChangeKind
    /// The file's size before the change.
    let sizeBefore: Int64
}

/// A write or a truncate, with the data a power cut needs.
enum UnsyncedChangeKind: Sendable {
    /// `written` at `offset`, which replaced `replaced` (the old bytes inside the old size only).
    case write(offset: Int64, written: Data, replaced: Data)
    /// The file cut or grown to `size`; `removed` holds the bytes a shrink cut off.
    case truncate(size: Int64, removed: Data)
    /// The file renamed here from `source` (absolute); `replaced` holds the file the rename replaced, if any. Undone
    /// by renaming back and restoring `replaced`, until a sync of the folder covers it.
    case rename(source: String, replaced: Data?)
}

/// The unsynced changes of a world in the order they happened, across its files.
struct UnsyncedChanges: Sendable {
    /// The changes.
    private(set) var changes: [UnsyncedChange] = []

    /// Records `change`.
    mutating func record(_ change: UnsyncedChange) {
        changes.append(change)
    }

    /// A sync of `path` covered its changes: they can no longer be lost. A sync of a folder covers the renames into it.
    mutating func synced(_ path: String) {
        changes.removeAll { change in
            if case .rename = change.kind {
                return (change.path as NSString).deletingLastPathComponent == path
            }
            return change.path == path
        }
    }

    /// `path` was deleted: its changes went with it.
    mutating func deleted(_ path: String) {
        changes.removeAll { $0.path == path }
    }

    /// How each change fares under `model`, in change order.
    func fates(under model: PowerLossModel) -> [ChangeFate] {
        switch model {
        case .allUnsyncedWritesLost:
            return changes.map { _ in .lost }
        case .seededSubsetLost(let seed):
            var generator = SplitMix64(seed: seed)
            return changes.map { _ in generator.next() & 1 == 0 ? .lost : .kept }
        case .tornSector(let seed):
            return tornFates(seed: seed)
        }
    }

    /// The fates of the torn-sector model: kept up to the torn write, a prefix of it, nothing after it.
    private func tornFates(seed: UInt64) -> [ChangeFate] {
        let writes = changes.indices.filter { index in
            if case .write(_, let written, _) = changes[index].kind { written.count > 2 } else { false }
        }
        guard !writes.isEmpty else {
            return changes.map { _ in .lost }
        }
        var generator = SplitMix64(seed: seed)
        let torn = writes[Int(truncatingIfNeeded: generator.next() % UInt64(writes.count))]
        guard case .write(let offset, let written, _) = changes[torn].kind else {
            return changes.map { _ in .lost }
        }
        var prefix = 1 + Int(truncatingIfNeeded: generator.next() % UInt64(written.count - 1))
        if (offset &+ Int64(prefix)) % Int64(Self.sectorBytes) == 0 {
            prefix = prefix > 1 ? prefix - 1 : prefix + 1
        }
        return changes.indices.map { index in
            if index < torn {
                .kept
            } else if index == torn {
                .prefix(bytes: prefix)
            } else {
                .lost
            }
        }
    }

    /// Rewrites the copies under `image` of the world's files under `root` so they hold what `model` leaves on
    /// the medium: every change is undone newest first, which restores each file to its last synced state, then
    /// the kept changes (and the torn prefix) are applied again oldest first.
    func apply(_ model: PowerLossModel, root: String, image: URL) throws(PowerLossFailure) {
        let fates = fates(under: model)
        try undoLostRenames(fates: fates, root: root, image: image)
        let paths = Set(changes.filter { change in
            if case .rename = change.kind { false } else { true }
        }.map(\.path))
        for path in paths.sorted() {
            guard path.hasPrefix(root) else {
                continue
            }
            let copy = image.appending(path: String(path.dropFirst(root.count))).path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: copy) else {
                continue
            }
            let indices = changes.indices.filter { changes[$0].path == path }
            try Self.rewrite(copy) { file in
                for index in indices.reversed() {
                    try Self.undo(changes[index], in: file)
                }
                for index in indices {
                    try Self.redo(changes[index], fate: fates[index], in: file)
                }
            }
        }
    }

    /// Puts back, newest first, every rename `fates` loses: the renamed file goes back to its source name and the file
    /// it replaced comes back.
    private func undoLostRenames(fates: [ChangeFate], root: String, image: URL) throws(PowerLossFailure) {
        for index in changes.indices.reversed() {
            guard case .rename(let source, let replaced) = changes[index].kind, fates[index] == .lost,
                changes[index].path.hasPrefix(root), source.hasPrefix(root)
            else {
                continue
            }
            let renamed = image.appending(path: String(changes[index].path.dropFirst(root.count)))
            let original = image.appending(path: String(source.dropFirst(root.count)))
            do {
                if FileManager.default.fileExists(atPath: renamed.path(percentEncoded: false)) {
                    try FileManager.default.moveItem(at: renamed, to: original)
                }
                if let replaced {
                    try replaced.write(to: renamed)
                }
            } catch {
                throw .fileSystem(path: renamed.path(percentEncoded: false), reason: String(describing: error))
            }
        }
    }

    /// The sector a torn write tears: SQLite's default sector size on unix.
    static let sectorBytes = 512

    /// Opens `path` for updating, runs `body`, closes it, and reports any failure with the path.
    private static func rewrite(_ path: String, _ body: (FileHandle) throws -> Void) throws(PowerLossFailure) {
        do {
            let file = try FileHandle(forUpdating: URL(filePath: path))
            defer { try? file.close() }
            try body(file)
        } catch {
            throw .fileSystem(path: path, reason: String(describing: error))
        }
    }

    /// Restores what `change` replaced.
    private static func undo(_ change: UnsyncedChange, in file: FileHandle) throws {
        switch change.kind {
        case .write(let offset, _, let replaced):
            if !replaced.isEmpty {
                try file.seek(toOffset: UInt64(clamping: offset))
                try file.write(contentsOf: replaced)
            }
            try file.truncate(atOffset: UInt64(clamping: change.sizeBefore))
        case .truncate(let size, let removed):
            try file.truncate(atOffset: UInt64(clamping: change.sizeBefore))
            if !removed.isEmpty {
                try file.seek(toOffset: UInt64(clamping: size))
                try file.write(contentsOf: removed)
            }
        case .rename:
            break
        }
    }

    /// Applies the part of `change` that `fate` says reached the medium.
    private static func redo(_ change: UnsyncedChange, fate: ChangeFate, in file: FileHandle) throws {
        let landed: Int
        switch fate {
        case .lost:
            return
        case .kept:
            landed = Int.max
        case .prefix(let bytes):
            landed = bytes
        }
        switch change.kind {
        case .write(let offset, let written, _):
            try file.seek(toOffset: UInt64(clamping: offset))
            try file.write(contentsOf: written.prefix(landed))
        case .truncate(let size, _):
            try file.truncate(atOffset: UInt64(clamping: size))
        case .rename:
            break
        }
    }
}

/// What a power cut under one model leaves of a world's unsynced changes at one instant: two models with equal
/// outcomes there build equal images, so a power-cut matrix builds and reads one of them (CR-W13-44).
package struct PowerLossOutcome: Sendable, Hashable {
    /// The fate of each unsynced change, in change order.
    let fates: [ChangeFate]
}

/// What a power cut leaves of one unsynced change.
enum ChangeFate: Sendable, Hashable {
    /// Nothing.
    case lost
    /// All of it.
    case kept
    /// Its first `bytes` bytes (a write torn inside a sector).
    case prefix(bytes: Int)
}

/// A small seeded generator (SplitMix64): the same seed gives the same power cut on every run and machine.
struct SplitMix64 {
    /// The state.
    private var state: UInt64

    /// A generator starting from `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next value.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
