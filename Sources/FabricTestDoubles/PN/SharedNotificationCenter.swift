package import FabricCore
internal import FabricJSON
package import FabricNotify
package import Foundation
internal import Synchronization

/// The one notification center of a test root: the bundle's delivered list and its one permission, shared by every
/// `RecordingPresenter` over it, as both roles of the one bundle share them (PN 4.4; F-PN12, F-PN21).
///
/// In memory it serves the presenters of one process; over a file it serves several `FabricHost` processes, which
/// append JSON lines under an exclusive `flock`. `state()` folds the whole journal, for test assertions; the
/// presenters read `listing()`, which folds only what was appended since its last read (the journal is append-only). Either way the state is
/// the fold of the journal: adds replace by identifier, removals and dismissals take identifiers out, and the
/// permission is the last one set (initially `authorized`). The journal also answers what tests assert: every add
/// with its sound and interruption, every removal, which presenter did it.
///
/// ```swift
/// let center = SharedNotificationCenter()                       // one process
/// let center = SharedNotificationCenter(file: root.appending(path: "notification-center.jsonl"))   // FabricHost
/// let app = RecordingPresenter(center: center, build: build, label: "app")
/// ```
package final class SharedNotificationCenter: Sendable {
    /// Where the journal lives.
    private let storage: CenterStorage

    /// A center in memory.
    package init() {
        storage = .memory(MemoryJournal())
    }

    /// A center over the journal file at `file`, created on first write.
    package init(file: URL) {
        storage = .file(FileJournal(url: file))
    }

    /// Appends `entry`.
    package func append(_ entry: CenterEntry) throws(CenterJournalError) {
        switch storage {
        case .memory(let journal):
            journal.entries.withLock { $0.append(entry) }
        case .file(let file):
            try CenterFile.locked(file.url) { handle throws(CenterJournalError) in
                do {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data(entry.jsonValue.encoded() + [UInt8(ascii: "\n")]))
                } catch {
                    throw .fileUnavailable
                }
            }
        }
    }

    /// Every entry so far, oldest first.
    package func journal() throws(CenterJournalError) -> [CenterEntry] {
        switch storage {
        case .memory(let journal):
            return journal.entries.withLock { $0 }
        case .file(let file):
            return try CenterFile.locked(file.url) { handle throws(CenterJournalError) in try CenterFile.entries(of: handle) }
        }
    }

    /// The delivered notifications and the permission now, folding only the entries appended since the last call.
    package func listing() throws(CenterJournalError) -> CenterListing {
        switch storage {
        case .memory(let journal):
            return journal.listing()
        case .file(let file):
            return try file.listing()
        }
    }

    /// The center's state now.
    package func state() throws(CenterJournalError) -> CenterState {
        CenterState(journal: try journal())
    }

    /// The user removes `identifier` (PN-S12a, PN-S18: `RecordingPresenter.dismiss`).
    package func dismiss(_ identifier: NotificationIdentifier) throws(CenterJournalError) {
        try append(.dismiss(identifier))
    }

    /// The permission becomes `value`.
    package func setAuthorization(_ value: PresenterAuthorization) throws(CenterJournalError) {
        try append(.authorization(value))
    }
}

/// The fold of a journal.
package struct CenterState: Sendable, Equatable {
    /// The delivered notifications, in the order they were first added.
    package let delivered: [CenterNotification]
    /// The permission.
    package let authorization: PresenterAuthorization
    /// Every add, oldest first.
    package let adds: [CenterAdd]
    /// Every identifier a presenter removed, oldest first.
    package let removals: [NotificationIdentifier]
    /// How many permission requests presenters made.
    package let requests: Int

    /// Folds `journal`.
    init(journal: [CenterEntry]) {
        var delivered: [NotificationIdentifier: CenterNotification] = [:]
        var order: [NotificationIdentifier] = []
        var authorization = PresenterAuthorization.authorized
        var adds: [CenterAdd] = []
        var removals: [NotificationIdentifier] = []
        var requests = 0
        for entry in journal {
            switch entry {
            case .add(let request, let build, let presenter):
                if delivered[request.identifier] == nil {
                    order.append(request.identifier)
                }
                delivered[request.identifier] = CenterNotification(request: request, build: build)
                adds.append(CenterAdd(request: request, build: build, presenter: presenter))
            case .remove(let identifiers, _):
                removals += identifiers
                identifiers.forEach { delivered[$0] = nil }
            case .dismiss(let identifier):
                delivered[identifier] = nil
            case .authorization(let value):
                authorization = value
            case .request:
                requests += 1
            }
        }
        self.delivered = order.compactMap { delivered[$0] }
        self.authorization = authorization
        self.adds = adds
        self.removals = removals
        self.requests = requests
    }

    /// The adds of `identifier`, oldest first.
    package func adds(of identifier: NotificationIdentifier) -> [CenterAdd] {
        adds.filter { $0.request.identifier == identifier }
    }

    /// Whether `identifier` is delivered.
    package func isDelivered(_ identifier: NotificationIdentifier) -> Bool {
        delivered.contains { $0.request.identifier == identifier }
    }
}

/// One delivered notification and the build that added it.
package struct CenterNotification: Sendable, Equatable {
    /// The request as added.
    package let request: PresenterRequest
    /// The adding build.
    package let build: BuildStamp
}

/// One add of the journal.
package struct CenterAdd: Sendable, Equatable {
    /// The request.
    package let request: PresenterRequest
    /// The adding build.
    package let build: BuildStamp
    /// The adding presenter's label.
    package let presenter: String
}

/// Where a center's journal lives.
private enum CenterStorage: Sendable {
    /// In this process.
    case memory(MemoryJournal)
    /// In a file shared by processes.
    case file(FileJournal)
}

/// A journal held in this process.
private final class MemoryJournal: Sendable {
    /// The entries, oldest first.
    let entries = Mutex<[CenterEntry]>([])
    /// The listing's fold and how many entries it has folded.
    private let fold = Mutex(MemoryFold())

    /// The listing, folding the entries appended since the last call.
    func listing() -> CenterListing {
        fold.withLock { fold in
            let fresh = entries.withLock { entries in Array(entries.dropFirst(fold.folded)) }
            fresh.forEach { fold.fold.apply($0) }
            fold.folded += fresh.count
            return fold.fold.listing
        }
    }
}

/// The listing fold of an in-memory journal.
private struct MemoryFold: Sendable {
    /// The fold.
    var fold = ListingFold()
    /// How many entries it has folded.
    var folded = 0
}

/// A journal in a file shared by processes, with this process's listing fold.
private final class FileJournal: Sendable {
    /// The file.
    let url: URL
    /// The listing's fold and the bytes of the file it has folded.
    private let fold = Mutex(FileFold())

    /// A journal over `url`.
    init(url: URL) {
        self.url = url
    }

    /// The listing, folding the lines appended since the last call; a file that became shorter than what was folded
    /// (a test replaced it) is folded again from its start. The new bytes are read in chunks of `chunkSize`, so a
    /// first read of a long journal holds one chunk and the fold, never the whole file.
    func listing() throws(CenterJournalError) -> CenterListing {
        try fold.withLock { fold throws(CenterJournalError) in
            try CenterFile.locked(url) { handle throws(CenterJournalError) in
                do {
                    if try handle.seekToEnd() < fold.offset {
                        fold = FileFold()
                    }
                    try handle.seek(toOffset: fold.offset)
                } catch {
                    throw .fileUnavailable
                }
                try Self.foldLines(of: handle, into: &fold)
            }
            return fold.fold.listing
        }
    }

    /// The most bytes one read of `listing()` takes.
    static let chunkSize = 1 << 20

    /// Folds every whole line from the handle's position to the end, advancing the fold's offset past each.
    private static func foldLines(of handle: FileHandle, into fold: inout FileFold) throws(CenterJournalError) {
        var carried: [UInt8] = []
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: chunkSize) ?? Data()
            } catch {
                throw .fileUnavailable
            }
            guard !chunk.isEmpty else {
                return
            }
            carried.append(contentsOf: chunk)
            guard let lastBreak = carried.lastIndex(of: UInt8(ascii: "\n")) else {
                continue
            }
            for entry in try CenterFile.entries(in: carried[...lastBreak]) {
                fold.fold.apply(entry)
            }
            fold.offset += UInt64(lastBreak + 1)
            carried.removeSubrange(...lastBreak)
        }
    }
}

/// The listing fold of a journal file.
private struct FileFold: Sendable {
    /// The fold.
    var fold = ListingFold()
    /// How many bytes of the file it has folded.
    var offset: UInt64 = 0
}

/// The file journal's locking and reading.
private enum CenterFile {
    /// Runs `body` with the journal open for reading and writing under an exclusive `flock`.
    static func locked<Value>(_ url: URL, _ body: (FileHandle) throws(CenterJournalError) -> Value) throws(CenterJournalError) -> Value {
        let handle: FileHandle
        do {
            if !FileManager.default.fileExists(atPath: url.path) {
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                    throw CenterJournalError.fileUnavailable
                }
            }
            handle = try FileHandle(forUpdating: url)
        } catch {
            throw .fileUnavailable
        }
        defer { try? handle.close() }
        guard flock(handle.fileDescriptor, LOCK_EX) == 0 else {
            throw .fileUnavailable
        }
        defer { flock(handle.fileDescriptor, LOCK_UN) }
        return try body(handle)
    }

    /// The entries of the open journal.
    static func entries(of handle: FileHandle) throws(CenterJournalError) -> [CenterEntry] {
        let data: Data
        do {
            try handle.seek(toOffset: 0)
            data = try handle.readToEnd() ?? Data()
        } catch {
            throw .fileUnavailable
        }
        return try entries(in: data)
    }

    /// The entries of whole journal lines.
    static func entries(in data: Data) throws(CenterJournalError) -> [CenterEntry] {
        try entries(in: Array(data)[...])
    }

    /// The entries of whole journal lines.
    static func entries(in bytes: ArraySlice<UInt8>) throws(CenterJournalError) -> [CenterEntry] {
        try bytes.split(separator: UInt8(ascii: "\n")).map { line throws(CenterJournalError) in
            do {
                return try CenterEntry(json: try JSONDocument.parse(Array(line)).root)
            } catch let error as CenterJournalError {
                throw error
            } catch {
                throw .malformedLine
            }
        }
    }
}
