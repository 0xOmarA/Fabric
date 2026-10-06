package import FabricCore
internal import FabricJSON
package import FabricNotify
package import Foundation
internal import Synchronization

/// The one notification center of a test root: the bundle's delivered list and its one permission, shared by every
/// `RecordingPresenter` over it, as both roles of the one bundle share them (PN 4.4; F-PN12, F-PN21).
///
/// In memory it serves the presenters of one process; over a file it serves several `FabricHost` processes, which
/// append JSON lines under an exclusive `flock` and fold the whole journal on every read. Either way the state is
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
        storage = .file(file)
    }

    /// Appends `entry`.
    package func append(_ entry: CenterEntry) throws(CenterJournalError) {
        switch storage {
        case .memory(let journal):
            journal.entries.withLock { $0.append(entry) }
        case .file(let url):
            try CenterFile.locked(url) { handle throws(CenterJournalError) in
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
        case .file(let url):
            return try CenterFile.locked(url) { handle throws(CenterJournalError) in try CenterFile.entries(of: handle) }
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
    case file(URL)
}

/// A journal held in this process.
private final class MemoryJournal: Sendable {
    /// The entries, oldest first.
    let entries = Mutex<[CenterEntry]>([])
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
        return try Array(data).split(separator: UInt8(ascii: "\n")).map { line throws(CenterJournalError) in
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
