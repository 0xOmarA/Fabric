internal import CryptoKit
package import FabricCore
package import FabricStore
internal import Foundation

/// One change the writer makes to the search file.
enum SearchFileChange: Sendable, Equatable {
    /// Write a record and its tokens, unless its content version and analysis are stored already.
    case upsert(AnalyzedRecord)
    /// Remove a message's record and tokens (redaction, a message that lost its text).
    case remove(EventId)
    /// Remove every record of a forgotten conversation.
    case removeConversation(RoomId)
}

/// What the writer did, without any content: what a test and a log line read (`SearchWriterCounters`).
package struct SearchWriteCounts: Sendable, Hashable {
    /// New records written.
    package var written: Int64 = 0
    /// Records whose content was replaced (an edit, a late decryption, a new analysis).
    package var replaced: Int64 = 0
    /// Records removed (redaction, lost text, a forgotten conversation).
    package var removed: Int64 = 0
    /// Records whose kinds alone changed.
    package var kindsChanged: Int64 = 0
    /// Upserts that found the same content stored already.
    package var unchanged: Int64 = 0
    /// Outbox rows applied again at open, after a crash lost the search file's commit.
    package var redone: Int64 = 0
    /// Messages examined that are encrypted and have no key yet.
    package var waitingForKey: Int64 = 0

    /// Nothing done.
    package init() {}

    /// Adds `other`'s counts.
    package mutating func add(_ other: SearchWriteCounts) {
        written += other.written
        replaced += other.replaced
        removed += other.removed
        kindsChanged += other.kindsChanged
        unchanged += other.unchanged
        redone += other.redone
        waitingForKey += other.waitingForKey
    }
}

/// Writes records and their FTS postings together. Replaying an outbox row
/// preserves the key and skips unchanged content.
package enum SearchFileWriter {
    /// How many earlier milliseconds a new key may move to when its own is full (65,536 records in one millisecond).
    static let fallbackMilliseconds = 64
    /// Most records one statement of a conversation's removal reads.
    static let removalChunk: Int64 = 512

    static func apply(
        _ changes: [SearchFileChange], in txn: inout DatabaseTransaction
    ) throws(StoreFailure) -> SearchWriteCounts {
        var counts = SearchWriteCounts()
        for change in changes {
            switch change {
            case .upsert(let analyzed):
                try upsert(analyzed, counts: &counts, in: &txn)
            case .remove(let event):
                try remove(event, counts: &counts, in: &txn)
            case .removeConversation(let room):
                try removeConversation(room, counts: &counts, in: &txn)
            }
        }
        return counts
    }

    /// The last account-store commit the file holds, 0 for a new file.
    package static func appliedCommit(
        in txn: borrowing DatabaseTransaction
    ) throws(StoreFailure) -> Int64 {
        try txn.query(SearchFileSQL.metaInteger, SearchMetaKey.appliedCommit.rawValue).first ?? 0
    }

    // MARK: - Records

    /// Writes one record: new, replaced, or left as it is.
    /// An edit keeps the original document key. Delete the old contentless
    /// FTS row before replacing it in the same transaction as the record.
    private static func upsert(
        _ analyzed: AnalyzedRecord, counts: inout SearchWriteCounts, in txn: inout DatabaseTransaction
    ) throws(StoreFailure) {
        let record = analyzed.record
        let key: SearchDocKey
        if let stored = try txn.query(SearchFileSQL.recordByEvent, record.event).first {
            let sameVersion = stored.contentVersion == record.contentVersion && stored.analysis == analyzed.revision
            if sameVersion && stored.kinds == record.kinds {
                counts.unchanged += 1
                return
            }
            key = stored.key
            try txn.execute(SearchFileSQL.deleteTokens, key.rawValue)
            if sameVersion { counts.kindsChanged += 1 } else { counts.replaced += 1 }
        } else {
            guard let available = try freeKey(near: record.key, for: record.event, in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "search_record.doc_id: no free key near the message time"))
            }
            key = available
            counts.written += 1
        }
        try txn.execute(SearchFileSQL.putRecord, Parameters(
            key.rawValue, record.event, record.room, record.sender, record.threadRoot, record.kinds.rawValue,
            record.contentVersion, SearchTextAccess.characters(of: record.text), analyzed.revision))
        let text: String
        do {
            text = try SearchTextColumns.text(analyzed.tokens)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "search_text column refused: \(error)"))
        }
        try txn.execute(SearchFileSQL.insertTokens, Parameters(
            key.rawValue, text, SearchTextColumns.fields(fields(of: record))))
    }

    private static func remove(
        _ event: EventId, counts: inout SearchWriteCounts, in txn: inout DatabaseTransaction
    ) throws(StoreFailure) {
        guard let stored = try txn.query(SearchFileSQL.recordByEvent, event).first else {
            return
        }
        try txn.execute(SearchFileSQL.deleteTokens, stored.key.rawValue)
        try txn.execute(SearchFileSQL.deleteRecord, stored.key.rawValue)
        counts.removed += 1
    }

    /// Removes every record of `room`, a chunk of keys at a time inside the one transaction.
    private static func removeConversation(
        _ room: RoomId, counts: inout SearchWriteCounts, in txn: inout DatabaseTransaction
    ) throws(StoreFailure) {
        while true {
            let keys = try txn.query(SearchFileSQL.roomKeys, Parameters(room, Self.removalChunk))
            guard !keys.isEmpty else {
                return
            }
            for raw in keys {
                try txn.execute(SearchFileSQL.deleteTokens, raw)
                try txn.execute(SearchFileSQL.deleteRecord, raw)
                counts.removed += 1
            }
        }
    }

    /// The key of `event` in `wanted`'s millisecond: the tie is a function of the event alone (`tie(of:)`), so a file
    /// written live and one the move rebuilds give every message the same key whatever order its messages arrived in.
    /// Only when two messages of one millisecond share their tie (about 1 in 65,536 for a pair) does the second take
    /// the next free tie upward, wrapping; a millisecond with no free tie gives way to the earlier one.
    private static func freeKey(
        near wanted: SearchDocKey, for event: EventId, in txn: borrowing DatabaseTransaction
    ) throws(StoreFailure) -> SearchDocKey? {
        let tie = Self.tie(of: event)
        var milliseconds = wanted.milliseconds
        for _ in 0...Self.fallbackMilliseconds where milliseconds >= 0 {
            let first = SearchDocKey(rawValue: milliseconds << 16)
            let preferred = SearchDocKey(rawValue: (milliseconds << 16) | tie)
            let last = SearchDocKey(rawValue: (milliseconds << 16) | SearchDocKey.tieLimit)
            if try txn.query(SearchFileSQL.keyTaken, preferred.rawValue).isEmpty {
                return preferred
            }
            if let gap = try txn.query(SearchFileSQL.firstGap, Parameters(preferred.rawValue, last.rawValue)).first {
                return SearchDocKey(rawValue: gap)
            }
            if try txn.query(SearchFileSQL.keyTaken, first.rawValue).isEmpty {
                return first
            }
            if let gap = try txn.query(SearchFileSQL.firstGap, Parameters(first.rawValue, preferred.rawValue)).first {
                return SearchDocKey(rawValue: gap)
            }
            milliseconds -= 1
        }
        return nil
    }

    /// The tie of `event`'s key: the first 16 bits of SHA-256 of its ID.
    static func tie(of event: EventId) -> Int64 {
        let digest = Array(SHA256.hash(data: Data(event.rawValue.utf8)).prefix(2))
        return (Int64(digest[0]) << 8) | Int64(digest[1])
    }

    /// The field tokens of a record: its conversation, its sender, each kind and its thread.
    package static func fields(of record: SearchRecord) -> [FieldToken] {
        var fields: [FieldToken] = [.conversation(record.room), .sender(record.sender)]
        fields += record.kinds.kinds.map(FieldToken.kind)
        if let root = record.threadRoot {
            fields.append(.thread(root))
        }
        return fields
    }

    /// The kinds the analysis decides rather than the plan: `cut`, when the analyser stopped before the end of the text
    /// or shortened a token (`AnalyzedDocument.cut`), so the results page can count the messages it cannot search to
    /// their end.
    static let analysisKinds = SearchMessageKinds([.cut])

    /// `record` analysed by `analyzer`: its tokens, and the kind `cut` set exactly when the analyser cut its text.
    static func analysed(_ record: SearchRecord, by analyzer: any SearchAnalyzing, revision: Int64) -> AnalyzedRecord {
        let document = analyzer.analyzedDocument(record.text)
        let kinds = document.cut.isEmpty ? record.kinds.subtracting(analysisKinds) : record.kinds.union(analysisKinds)
        let marked = SearchRecord(
            key: record.key, event: record.event, room: record.room, sender: record.sender, threadRoot: record.threadRoot,
            kinds: kinds, contentVersion: record.contentVersion, text: record.text)
        return AnalyzedRecord(record: marked, tokens: document.tokens, revision: revision)
    }
}
