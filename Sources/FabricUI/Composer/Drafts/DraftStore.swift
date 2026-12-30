package import FabricCore
package import FabricRichText
package import FabricStore
package import Foundation

/// The composer's drafts in `ui.sqlite` (ES 1.8.6 rule 8, 1.8.14): an actor over the crash-safe file, off the main
/// actor, so saving a draft never touches the keystroke path.
///
/// A draft is the composer's document as HTML (Fabric's subset round-trips losslessly, pills as matrix.to links),
/// sealed with its own account's sealing key because it is user text (`DraftSealingKeys`), whichever account the
/// window shows when the save runs, keyed by account, room and thread. A draft larger than 256 KiB is not saved (the
/// previous one stays), and saving an empty document deletes the draft. A sealing key that is not available makes a
/// save fail with nothing written and a read fail rather than report no draft (C29).
///
/// ```swift
/// try await drafts.save(document, for: TimelineKey(account: key, room: room, thread: .main))
/// if case .saved(let document) = try await drafts.draft(for: draftKey).read { composer.setDocument(document) }
/// ```
package actor DraftStore: DraftStoring {
    /// `ui.sqlite`, opened by the composition root with every module of the file, its rows sealed with their own keys
    /// (`DatabaseSealing.perRowKeys`).
    let database: SharedDatabase
    /// The sealing key of each draft's account.
    let keys: DraftSealingKeys
    /// This Mac's wall clock in Unix milliseconds, which stamps each save.
    let now: @Sendable () -> Int64

    /// A store over the open `ui.sqlite` whose drafts are sealed with `keys`, each with its own account's key, each save
    /// stamped with `now`.
    package init(database: SharedDatabase, keys: DraftSealingKeys, now: @escaping @Sendable () -> Int64 = DraftStore.wallClock) {
        self.database = database
        self.keys = keys
        self.now = now
    }

    /// This Mac's wall clock in Unix milliseconds.
    package static let wallClock: @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1_000).rounded()) }

    /// Opens `url` with only the drafts module, every account's drafts sealed with `sealing` (the composer's tests; the
    /// app opens `ui.sqlite` with all its modules).
    package static func open(
        _ url: URL, sealing: any SealingKeyProvider, now: @escaping @Sendable () -> Int64 = DraftStore.wallClock
    ) async throws(StoreFailure) -> DraftStore {
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.uiDrafts
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "draft module set: \(error)"))
        }
        let opening = try await SharedDatabase.open(url, kind: .uiState, modules: modules, profile: .app, sealing: .perRowKeys)
        return DraftStore(database: opening.database, keys: DraftSealingKeys { _ in sealing }, now: now)
    }

    /// Saves the draft. Only a box with neither text nor attachments removes the previous draft.
    package func save(_ document: RichDocument, position: DraftEditingPosition? = nil, for key: TimelineKey) async throws(DraftStoreFailure) {
        guard !document.blocks.isEmpty || position?.hasContent == true else {
            do {
                try await delete(key)
            } catch {
                throw .storage(error)
            }
            return
        }
        try await store(document, position: position, sending: nil, for: key)
    }

    /// Saves `document` as the draft of `key` with the record that its send under `transaction` begins, in one
    /// transaction, before the send is submitted: a kill between the send's record in the inbox and the draft's deletion
    /// leaves a draft the next restore recognises as sent (`DraftRead.sending`).
    package func markSending(_ document: RichDocument, position: DraftEditingPosition? = nil, as transaction: TransactionId, for key: TimelineKey) async throws(DraftStoreFailure) {
        try await store(document, position: position, sending: transaction, for: key)
    }

    private func store(
        _ document: RichDocument, position: DraftEditingPosition?, sending transaction: TransactionId?, for key: TimelineKey
    ) async throws(DraftStoreFailure) {
        let html = HTMLSerializer.draft(document)
        let header = position?.header ?? ""
        guard html.utf8.count <= ComposerLimits.draftCap, header.utf8.count <= ComposerLimits.draftCap else {
            throw .tooLarge(bytes: html.utf8.count + header.utf8.count)
        }
        let value = Array((header + html).utf8)
        let row = key.row
        let sealing = keys.key(for: key.account)
        let savedAt = now()
        do {
            try await database.write { txn throws(StoreFailure) in
                let sealed = try txn.seal(value, column: DraftModule.documentColumn, rowKey: row.sealingKey, with: sealing)
                try txn.execute(DraftStatement.upsert, DraftBindings(key: row, document: .sealed(sealed, savedAt: savedAt)))
                if let transaction {
                    try txn.execute(DraftSentStatement.upsert, DraftSentBindings(key: row, send: .sent(transaction, sealed)))
                } else {
                    try txn.execute(DraftSentStatement.delete, DraftSentBindings(key: row, send: .none))
                }
            }
        } catch {
            throw .storage(error)
        }
    }

    /// The draft of `key`: `sending` while the draft still holds exactly what a send that began took.
    package func draft(for key: TimelineKey) async throws(StoreFailure) -> PositionedDraftRead {
        let row = key.row
        let sealing = keys.key(for: key.account)
        let read: (html: [UInt8], sent: TransactionId?)? = try await database.read { txn throws(StoreFailure) in
            guard let stored = try txn.query(DraftSQL.document, DraftBindings(key: row, document: .none)).first else {
                return nil
            }
            let html = try txn.unseal(stored.document, column: DraftModule.documentColumn, rowKey: row.sealingKey, with: sealing)
            let send = try txn.query(DraftSQL.sent, DraftSentBindings(key: row, send: .none)).first
            guard let send, send.document == stored.document, let transaction = try? TransactionId(send.transaction) else {
                return (html, nil)
            }
            return (html, transaction)
        }
        guard let read else {
            return (.none, nil)
        }
        let (html, position) = DraftEditingPosition.unpack(String(decoding: read.html, as: UTF8.self))
        let document = RichContent.draft(html: html)
        guard let sent = read.sent else {
            return (.saved(document), position)
        }
        return (.sending(document, sent), position)
    }

    /// Deletes every draft of every account but `accounts` (the accounts signed in or signing in on this Mac): a draft
    /// names its room in clear, so nothing of an account that left stays in `ui.sqlite`. Returns how many accounts' drafts
    /// went.
    @discardableResult
    package func keepOnly(_ accounts: Set<AccountKey>) async throws(StoreFailure) -> Int {
        let kept = Set(accounts.map { Array($0.rawValue.utf8) })
        return try await database.write { txn throws(StoreFailure) in
            let departed = try txn.query(DraftSQL.accounts, NoBindings()).filter { !kept.contains($0) }
            for account in departed {
                try txn.execute(DraftAccountStatement.deleteAll, DraftAccountBinding(account: account))
                try txn.execute(DraftAccountStatement.deleteSends, DraftAccountBinding(account: account))
            }
            return departed.count
        }
    }

    /// The accounts that have drafts (tests and diagnostics); a row whose account does not decode is left out.
    package func accountsWithDrafts() async throws(StoreFailure) -> Set<AccountKey> {
        let rows = try await database.read { txn throws(StoreFailure) in
            try txn.query(DraftSQL.accounts, NoBindings())
        }
        return Set(rows.compactMap { try? AccountKey(String(decoding: $0, as: UTF8.self)) })
    }

    /// The rooms of `account` holding an unsent draft in the room or one of its threads (C-241); a room ID that no longer
    /// parses is left out.
    package func roomsWithDrafts(of account: AccountKey) async throws(StoreFailure) -> Set<RoomId> {
        let binding = DraftAccountBinding(account: Array(account.rawValue.utf8))
        let rows = try await database.read { txn throws(StoreFailure) in
            try txn.query(DraftSQL.rooms, binding)
        }
        return Set(rows.compactMap { try? RoomId($0) })
    }

    /// Every unsent draft of `account` with its text and when it was saved, the newest first; a draft whose room or
    /// thread no longer parses, or whose text does not open, is left out.
    package func drafts(of account: AccountKey) async throws(StoreFailure) -> [DraftListing] {
        let binding = DraftAccountBinding(account: Array(account.rawValue.utf8))
        let sealing = keys.key(for: account)
        let rows = try await database.read { txn throws(StoreFailure) -> [(TimelineKey, [UInt8], Int64)] in
            var found: [(TimelineKey, [UInt8], Int64)] = []
            for row in try txn.query(DraftSQL.list, binding) {
                guard let room = try? RoomId(row.room), let thread = TimelineKey.thread(row.thread) else {
                    continue
                }
                let key = TimelineKey(account: account, room: room, thread: thread)
                guard let html = try? txn.unseal(row.document, column: DraftModule.documentColumn, rowKey: key.row.sealingKey, with: sealing) else {
                    continue
                }
                found.append((key, html, row.savedAt))
            }
            return found
        }
        return rows.map { key, html, savedAt in
            let (body, position) = DraftEditingPosition.unpack(String(decoding: html, as: UTF8.self))
            var draft = DraftListing(key: key, document: RichContent.draft(html: body), savedAt: savedAt, position: position)
            draft.storedBytes = html.count
            return draft
        }
    }

    /// Deletes the draft of `key` and the record of its send.
    package func delete(_ key: TimelineKey) async throws(StoreFailure) {
        let row = key.row
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(DraftStatement.delete, DraftBindings(key: row, document: .none))
            try txn.execute(DraftSentStatement.delete, DraftSentBindings(key: row, send: .none))
        }
    }
}

/// Where the composer keeps drafts; `DraftStore` in the app, a double in tests that need to control timing.
nonisolated package protocol DraftStoring: Sendable {
    /// Saves the draft. Only a box with neither text nor attachments removes the previous draft.
    func save(_ document: RichDocument, position: DraftEditingPosition?, for key: TimelineKey) async throws(DraftStoreFailure)
    /// Saves `document` as the draft of `key` with the record that its send under `transaction` begins (ES 1.8.6 rule 8);
    /// a store that keeps no file ignores it.
    func markSending(_ document: RichDocument, position: DraftEditingPosition?, as transaction: TransactionId, for key: TimelineKey) async throws(DraftStoreFailure)
    /// Read the document and its caret together so the position always refers to this revision.
    func draft(for key: TimelineKey) async throws(StoreFailure) -> PositionedDraftRead
    /// Deletes the draft of `key`.
    func delete(_ key: TimelineKey) async throws(StoreFailure)
    /// The rooms of `account` holding an unsent draft in the room or one of its threads, for the sidebar's draft mark.
    func roomsWithDrafts(of account: AccountKey) async throws(StoreFailure) -> Set<RoomId>
    /// Every unsent draft of `account`, the most recently saved first (the Drafts & sent page).
    func drafts(of account: AccountKey) async throws(StoreFailure) -> [DraftListing]
    /// Takes `document` as the draft of `key` now, in memory, and saves it, trying again at a growing pace on `time`'s
    /// clock while it cannot be saved: a composer about to be let go (another conversation shown, the window closed,
    /// the account handed over) hands its text here, so nothing typed goes with it (`DraftKeeper`). A store that keeps
    /// nothing in memory ignores it.
    @MainActor func hold(_ document: RichDocument, position: DraftEditingPosition?, for key: TimelineKey, retryingOn time: TimeSource)
    /// Calls `body` once the draft of `key` that could not be saved is saved; never for a store that does not retry.
    @MainActor func whenSaved(_ key: TimelineKey, _ body: @escaping @MainActor () -> Void)
}

extension DraftStoring {
    /// A store that keeps no file lists no drafts.
    package func roomsWithDrafts(of account: AccountKey) async throws(StoreFailure) -> Set<RoomId> { [] }

    /// A store that keeps no file lists no drafts.
    package func drafts(of account: AccountKey) async throws(StoreFailure) -> [DraftListing] { [] }

    /// A store that keeps no file records no send.
    package func markSending(_ document: RichDocument, position: DraftEditingPosition? = nil, as transaction: TransactionId, for key: TimelineKey) async throws(DraftStoreFailure) {}

    /// A store that keeps nothing in memory: nothing is held.
    @MainActor package func hold(_ document: RichDocument, position: DraftEditingPosition?, for key: TimelineKey, retryingOn time: TimeSource) {}

    /// A store that does not retry never reports a late save.
    @MainActor package func whenSaved(_ key: TimelineKey, _ body: @escaping @MainActor () -> Void) {}
}

/// The sealing key of each account's drafts (ES 1.8.14): a draft is sealed and opened with the key of the account it
/// belongs to (`TimelineKey.account`), never with the key of whichever account the window shows, so a save that runs after
/// the window moved to another account still seals with its own account's key.
///
/// ```swift
/// let keys = DraftSealingKeys { account in custodian.sealingKey(for: account) }
/// ```
nonisolated package struct DraftSealingKeys: Sendable {
    /// The key of an account.
    private let provider: @Sendable (AccountKey) -> any SealingKeyProvider

    /// The keys `provider` gives for each account.
    package init(_ provider: @escaping @Sendable (AccountKey) -> any SealingKeyProvider) {
        self.provider = provider
    }

    /// The sealing key of `account`'s drafts.
    package func key(for account: AccountKey) -> any SealingKeyProvider {
        provider(account)
    }
}

/// The persistent draft key, including the thread discriminator used to seal the document.
nonisolated extension TimelineKey {
    /// The thread of a stored `thread` column; nil when it does not parse.
    static func thread(_ column: String) -> ThreadSelection? {
        if column == "main" {
            return .main
        }
        guard column.hasPrefix("thread:"), let root = try? EventId(String(column.dropFirst("thread:".count))) else {
            return nil
        }
        return .thread(root: root)
    }

    /// The stored columns.
    var row: DraftRowKey {
        let thread: String =
            switch self.thread {
            case .main: "main"
            case .thread(let root): "thread:" + root.rawValue
            }
        return DraftRowKey(account: Array(account.rawValue.utf8), room: room.rawValue, thread: thread)
    }
}

/// One unsent draft as the Drafts & sent page lists it.
nonisolated package struct DraftListing: Sendable, Equatable {
    /// Its conversation and thread.
    package let key: TimelineKey
    /// Its text.
    package let document: RichDocument
    /// When it was last saved, in Unix milliseconds.
    package let savedAt: Int64
    /// Where editing will resume, read from the same document as the preview.
    let position: DraftEditingPosition?
    /// Size of the encoded text and editing state, known after reading the file.
    fileprivate(set) var storedBytes: Int?

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.savedAt == rhs.savedAt && lhs.document == rhs.document &&
            lhs.position == rhs.position && lhs.files == rhs.files
    }

    /// The live session alone holds the original file selection and pasted bytes.
    package var files: DraftFiles?
    package var fileNames: [String] { files?.names ?? position?.fileNames ?? [] }
    package var poll: ComposerPollDraft? { position?.poll }
    package var hasEarlierMessage: Bool { position?.earlier != nil }
    package var earlierCount: Int { position?.earlier?.count ?? 0 }
    package var needsReview: Bool { position?.needsReview == true }
    package var earlierQuote: UserText? {
        position?.earlier?.read().map { ComposerReplyPreview.excerpt($0.document, files: $0.position?.fileNames ?? []) }
    }
    /// Caret movement is harmless. A different message, held note, choice
    /// of files or poll invalidates actions offered for the earlier card.
    package func stillMatches(_ draft: DraftListing) -> Bool {
        key == draft.key && document == draft.document && position?.earlier == draft.position?.earlier &&
            needsReview == draft.needsReview && poll == draft.poll && files === draft.files && fileNames == draft.fileNames
    }

    package var attachments: [ComposerAttachment] {
        files?.items ?? fileNames.map(ComposerAttachment.missing)
    }

    package init(key: TimelineKey, document: RichDocument, savedAt: Int64, position: DraftEditingPosition? = nil) {
        self.key = key
        self.document = document
        self.savedAt = savedAt
        self.position = position
    }
}

/// One selection shared by the composer, Drafts and the Threads preview. A changed
/// selection gets a new identity so comparing previews never scans image bytes.
nonisolated package final class DraftFiles: Sendable, Equatable {
    /// The exact attachment chips selected for this draft in the current session.
    package let items: [ComposerAttachment]
    /// Display names for Drafts without exposing the underlying file paths.
    package let names: [String]
    /// Time of the selection used to order drafts even when there is no caption.
    let selectedAt: Int64

    /// Keeps the names and selection time together with this particular set of files.
    init(_ items: [ComposerAttachment], selectedAt: Int64) {
        self.items = items
        self.selectedAt = selectedAt
        names = items.map { ComposerChipContent(attachment: $0, size: { _ in nil }).name }
    }

    /// A replacement selection is a new draft state even if the filenames match.
    package static func == (lhs: DraftFiles, rhs: DraftFiles) -> Bool { lhs === rhs }
}

nonisolated package enum DraftRead: Sendable, Equatable {
    /// No draft is saved.
    case none
    case saved(RichDocument)
    /// A document kept in memory that could not be saved yet (`DraftKeeper`): the composer shows it and says so.
    case unsaved(RichDocument)
    /// The document a send under this transaction took, still the draft: the send began and the draft's deletion after
    /// its record never came, so the account may hold the send already.
    case sending(RichDocument, TransactionId)
}

/// Why a draft was not saved.
nonisolated package enum DraftStoreFailure: Error, Sendable, Equatable {
    /// The draft's HTML is larger than the 256 KiB cap; the previous draft stays.
    case tooLarge(bytes: Int)
    /// The file could not be written (disk full, sealing key unavailable, ...); nothing was written.
    case storage(StoreFailure)
}
