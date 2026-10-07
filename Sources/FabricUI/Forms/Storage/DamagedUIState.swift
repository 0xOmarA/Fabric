package import FabricCore
package import Foundation

/// A damaged `ui.sqlite` that Fabric renamed aside and kept (`ui.sqlite.corrupt-<n>`, ES 1.8.14): never deleted
/// automatically, listed in Settings → Storage until the user recovers its drafts or removes it.
nonisolated package struct DamagedUIFile: Sendable, Equatable {
    /// The file.
    package let url: URL
    /// Its name, which carries the number of the damage.
    package let name: String
    /// Its size in bytes.
    package let byteCount: Int64

    /// A kept file.
    package init(url: URL, name: String, byteCount: Int64) {
        self.url = url
        self.name = name
        self.byteCount = byteCount
    }
}

/// Which composer a draft belonged to (`draft.thread`: `main` or `thread:<root event ID>`).
nonisolated package enum DraftThread: Sendable, Equatable {
    /// The room's main timeline.
    case main
    /// A thread, by its root event ID text.
    case thread(rootEvent: String)
}

/// One draft row read from a damaged file: where it belonged and its sealed document, exactly as stored. The document
/// is sealed with the account's key, so only the account's own code can read it (`DraftRestoring`).
nonisolated package struct SalvagedDraft: Sendable, Equatable {
    /// The account the draft belongs to.
    package let account: AccountKey
    /// The room, as the row stores it.
    package let room: String
    /// The composer.
    package let thread: DraftThread
    /// The sealed document.
    package let sealedDocument: [UInt8]

    /// A draft from its parts.
    package init(account: AccountKey, room: String, thread: DraftThread, sealedDocument: [UInt8]) {
        self.account = account
        self.room = room
        self.thread = thread
        self.sealedDocument = sealedDocument
    }
}

/// What a read-only pass over a damaged file found.
nonisolated package struct DraftSalvage: Sendable, Equatable {
    /// The drafts that could be read.
    package let drafts: [SalvagedDraft]
    /// Rows that were read but are not drafts Fabric understands (a key or a thread that does not parse).
    package let skippedRows: Int
    /// Whether the pass reached the end of the table; `false` when damage stopped it.
    package let readToTheEnd: Bool

    /// A salvage of its parts.
    package init(drafts: [SalvagedDraft], skippedRows: Int, readToTheEnd: Bool) {
        self.drafts = drafts
        self.skippedRows = skippedRows
        self.readToTheEnd = readToTheEnd
    }
}

/// How restoring one salvaged draft ended.
nonisolated package enum DraftRestoreOutcome: Sendable, Equatable {
    /// The draft is back in the composer's store.
    case restored
    /// The account's key could not open it, or the account is gone.
    case couldNotUnseal
    /// The new UI database could not take it.
    case couldNotStore
}

/// Puts a salvaged draft back: unseals it with the account's key and writes it to the live UI database (ES 1.8.14).
/// The composer's draft store conforms.
nonisolated package protocol DraftRestoring: Sendable {
    /// Restores `draft` and says how it went.
    func restore(_ draft: SalvagedDraft) async -> DraftRestoreOutcome
}

/// Why the damaged files could not be used.
nonisolated package enum DamagedStateFailure: Error, Sendable, Equatable {
    /// The folder could not be listed.
    case cannotList
    /// The file is not a database SQLite can open at all.
    case notADatabase
    /// The file could not be read.
    case cannotRead
    /// The file could not be removed, or the consent is not for it.
    case cannotRemove
}

/// The damaged files and what can be done with them (ES 1.8.14): list, read the drafts out read-only, remove.
/// `FileDamagedUIStateAccess` is the production conformance; tests use real files too, so the byte-level behaviour is
/// checked rather than assumed.
nonisolated package protocol DamagedUIStateAccess: Sendable {
    /// The kept files, in name order.
    func damagedFiles() async throws(DamagedStateFailure) -> [DamagedUIFile]
    /// Reads the draft rows of `file` without changing it.
    func salvageDrafts(from file: DamagedUIFile) async throws(DamagedStateFailure) -> DraftSalvage
    /// Removes `file` and its companions, only with the user's confirmed consent.
    func remove(_ file: DamagedUIFile, consent: DestructiveConsent) async throws(DamagedStateFailure)
}
