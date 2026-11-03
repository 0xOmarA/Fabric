package import FabricCore
internal import FabricJSON
package import FabricNotify
package import Foundation
internal import Synchronization

/// The one notification center of a test root: the bundle's delivered list and its one permission, shared by every
/// `RecordingPresenter` over it, as both roles of the one bundle share them (PN 4.4; F-PN12, F-PN21).
///
/// In memory it serves the presenters of one process; over a file it serves several `FabricHost` processes, which
/// append JSON lines under an exclusive `flock` and read without it: an append writes one whole line, and a reader
/// folds only complete lines, so a reader never waits for an append or makes one wait, as the system's notification
/// center serves both roles at once. (When readers took the lock, the app's first listing at launch parsed the whole
/// journal of a large catch-up under it and the yielding agent's last adds waited behind it: backbone 9.1 handover,
/// BB-A22.) Either way the state is the fold of the journal: adds replace by
/// identifier, removals and dismissals take identifiers out, and the permission is the last one set (initially
/// `authorized`). The journal also answers what tests assert (`state()` folds all of it): every add with its sound
/// and interruption, every removal, which presenter did it. Presenters read `listing()` instead, which each center
/// instance folds incrementally from the entries appended since its last read.
///
/// The center outlives the processes that write to it, so an instance opened for a crash world (a `HostRig` member's,
/// docs/TESTING.md 2 "Crash injection") refuses the writes of that world once it is dead (`CenterJournalError.writerDead`),
/// as a process that died writes nothing more. The check is made under the journal's lock, so a write either landed
/// before the death or never lands.
///
/// ```swift
/// let center = SharedNotificationCenter()                       // one process
/// let center = SharedNotificationCenter(file: root.appending(path: "notification-center.jsonl"))   // FabricHost
/// let app = RecordingPresenter(center: center, build: build, label: "app")
/// ```
package final class SharedNotificationCenter: Sendable {
    /// Where the journal lives.
    private let storage: CenterStorage
    /// The listing folded so far and how much of the journal it covers.
    private let cache = Mutex(ListingCache())
    /// The crash world whose incarnation writes through this instance, absent for a process of its own (which the
    /// kernel ends) and for a test's own reads and writes.
    private let world: CrashScope?

    /// A center in memory.
    package init() {
        storage = .memory(MemoryJournal())
        world = nil
    }

    /// A center over the journal file at `file`, created on first write; the writes of `world`'s incarnation are
    /// refused once that world is dead.
    package init(file: URL, world: CrashScope? = nil) {
        storage = .file(file)
        self.world = world
    }

    /// The delivered list and the permission now, folding only the entries appended since this instance's last
    /// listing (a journal file that became shorter, so was replaced, is folded again from its start).
    package func listing() throws(CenterJournalError) -> CenterListing {
        try folded { $0.listing }
    }

    /// The identifiers among `identifiers` that are delivered now, folded as `listing()` folds; a presenter that
    /// removes only what is listed asks this instead of listing every delivered notification.
    package func delivered(among identifiers: [NotificationIdentifier]) throws(CenterJournalError) -> [NotificationIdentifier] {
        try folded { $0.delivered(among: identifiers) }
    }

    /// `read` over the fold after folding the entries appended since this instance's last read.
    private func folded<Value>(_ read: (ListingFold) -> Value) throws(CenterJournalError) -> Value {
        try cache.withLock { cache throws(CenterJournalError) in
            switch storage {
            case .memory(let journal):
                let fresh = journal.entries.withLock { Array($0.dropFirst(cache.consumed)) }
                fresh.forEach { cache.fold.apply(ListingEntry($0)) }
                cache.consumed += fresh.count
            case .file(let url):
                let tail = try CenterFile.reading(url) { handle throws(CenterJournalError) in try CenterFile.tail(of: handle, after: cache.consumed) }
                if case .restarted = tail.start {
                    cache = ListingCache()
                }
                tail.entries.forEach { cache.fold.apply($0) }
                cache.consumed = tail.end
            }
            return read(cache.fold)
        }
    }

    /// Appends `entry`, unless the writing crash world is dead.
    package func append(_ entry: CenterEntry) throws(CenterJournalError) {
        switch storage {
        case .memory(let journal):
            journal.entries.withLock { $0.append(entry) }
        case .file(let url):
            let world = world
            try CenterFile.locked(url) { handle throws(CenterJournalError) in
                if let world, world.life != .alive {
                    throw .writerDead
                }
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
            return try CenterFile.reading(url) { handle throws(CenterJournalError) in try CenterFile.entries(of: handle) }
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
    /// The delivered notifications, in the order they were first added since they were last taken out.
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
        var delivered = OrderedDelivery<CenterNotification>()
        var authorization = PresenterAuthorization.authorized
        var adds: [CenterAdd] = []
        var removals: [NotificationIdentifier] = []
        var requests = 0
        for entry in journal {
            switch entry {
            case .add(let request, let build, let presenter):
                delivered.add(CenterNotification(request: request, build: build), for: request.identifier)
                adds.append(CenterAdd(request: request, build: build, presenter: presenter))
            case .remove(let identifiers, _):
                removals += identifiers
                delivered.take(identifiers)
            case .dismiss(let identifier):
                delivered.take([identifier])
            case .authorization(let value):
                authorization = value
            case .request:
                requests += 1
            }
        }
        self.delivered = delivered.values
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

/// What `listing()` folded so far.
private struct ListingCache: Sendable {
    /// The entries (in memory) or bytes (in a file) of the journal already folded.
    var consumed = 0
    /// Their fold.
    var fold = ListingFold()
}

/// The journal lines appended after a known length, reduced to what the listing needs.
private struct JournalTail: Sendable {
    /// Whether the lines follow the folded ones or the file was replaced and is read from its start.
    let start: TailStart
    /// The entries of the complete lines read.
    let entries: [ListingEntry]
    /// The journal length the fold covers after them.
    let end: Int
}

/// Where a journal tail starts.
private enum TailStart: Sendable {
    /// After the bytes already folded.
    case continued
    /// At the start of a file shorter than what was folded.
    case restarted
}

/// A journal held in this process.
private final class MemoryJournal: Sendable {
    /// The entries, oldest first.
    let entries = Mutex<[CenterEntry]>([])
}

/// The file journal's locking and reading.
private enum CenterFile {
    /// Runs `body` with the journal open for reading, taking no lock (see `SharedNotificationCenter`); a journal not
    /// written yet is absent (`nil`).
    static func reading<Value>(_ url: URL, _ body: (FileHandle?) throws(CenterJournalError) -> Value) throws(CenterJournalError) -> Value {
        let outcome: Result<Value, CenterJournalError> = autoreleasepool {
            do throws(CenterJournalError) {
                guard FileManager.default.fileExists(atPath: url.path) else {
                    return .success(try body(nil))
                }
                let handle: FileHandle
                do {
                    handle = try FileHandle(forReadingFrom: url)
                } catch {
                    throw CenterJournalError.fileUnavailable
                }
                defer { try? handle.close() }
                return .success(try body(handle))
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }

    /// Runs `body` with the journal open for reading and writing under an exclusive `flock` (appends only).
    static func locked<Value>(_ url: URL, _ body: (FileHandle) throws(CenterJournalError) -> Value) throws(CenterJournalError) -> Value {
        let outcome: Result<Value, CenterJournalError> = autoreleasepool {
            do throws(CenterJournalError) {
                return .success(try lockedInPool(url, body))
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }

    /// `locked` inside the caller's autorelease pool.
    private static func lockedInPool<Value>(_ url: URL, _ body: (FileHandle) throws(CenterJournalError) -> Value) throws(CenterJournalError) -> Value {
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

    /// The complete lines of the open journal after its first `consumed` bytes (all of them when the file is
    /// shorter than that), with the length they end at; an absent journal has none (and restarts the fold when
    /// something was folded).
    static func tail(of handle: FileHandle?, after consumed: Int) throws(CenterJournalError) -> JournalTail {
        guard let handle else {
            return JournalTail(start: consumed > 0 ? .restarted : .continued, entries: [], end: 0)
        }
        let bytes: [UInt8]
        let start: TailStart
        let offset: Int
        do {
            let length = Int(clamping: try handle.seekToEnd())
            start = length < consumed ? .restarted : .continued
            offset = length < consumed ? 0 : consumed
            try handle.seek(toOffset: UInt64(offset))
            bytes = Array(try handle.readToEnd() ?? Data())
        } catch {
            throw .fileUnavailable
        }
        guard let lastNewline = bytes.lastIndex(of: UInt8(ascii: "\n")) else {
            return JournalTail(start: start, entries: [], end: offset)
        }
        let entries = try bytes[...lastNewline].split(separator: UInt8(ascii: "\n")).map { line throws(CenterJournalError) in
            do {
                return try ListingEntry(json: try JSONDocument.parse(Array(line)).root)
            } catch let error as CenterJournalError {
                throw error
            } catch {
                throw .malformedLine
            }
        }
        return JournalTail(start: start, entries: entries, end: offset + lastNewline + 1)
    }

    /// The entries of the open journal's complete lines (an append in progress ends in a partial line, which is left
    /// out); an absent journal has none.
    static func entries(of handle: FileHandle?) throws(CenterJournalError) -> [CenterEntry] {
        guard let handle else {
            return []
        }
        let data: Data
        do {
            try handle.seek(toOffset: 0)
            data = try handle.readToEnd() ?? Data()
        } catch {
            throw .fileUnavailable
        }
        let bytes = Array(data)
        guard let lastNewline = bytes.lastIndex(of: UInt8(ascii: "\n")) else {
            return []
        }
        return try bytes[...lastNewline].split(separator: UInt8(ascii: "\n")).map { line throws(CenterJournalError) in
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
