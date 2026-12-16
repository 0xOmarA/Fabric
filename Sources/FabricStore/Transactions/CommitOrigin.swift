package import FabricCore

/// Why a transaction runs; projections read it, logs carry it (backbone 2.3).
///
/// The origin never decides whether an event can notify: eligibility is first placement after the room's
/// notification horizon, whatever the origin (PN 1.7.3); the origin only supplies classification evidence
/// and focus context.
package enum CommitOrigin: Sendable, Equatable {
    /// One segment of one sync response: whether it is the final segment (`BatchSegment`) and the request's
    /// `SyncPositionDigest` (its `since`, or for a skeleton the continuity epoch it starts), which key the
    /// ledger's catch-up episode (2.2, PN 1.7.5).
    case syncBatch(TraceID, SyncBatchKind, BatchSegment, position: SyncPositionDigest)
    /// One back- or forward-pagination page, `/context` island or `/relations` page.
    case pagination(TraceID, PaginationPurpose)
    /// Commands moved from the inbox into intents.
    case commandImport(TraceID)
    /// A step of an intent, or the record of its remote outcome.
    case intent(IntentID, TraceID)
    /// A chunk of deferred work (re-decryption, indexing, migration job, bootstrap chunk).
    case job(JobName, TraceID)
    /// Ownership acquisition (generation bump).
    case ownership
    /// A coarse record published by `CrossProcessCommitWatcher` in a process that only reads the store: some
    /// other process committed, and nothing more is known (backbone 2.5).
    ///
    /// Not in backbone 2.3's frozen list: 2.5's coarse record needs an origin and the design names none, so
    /// this case is a pending backbone 10.5 change request. Never the origin of a write: `FencedWriter.write`
    /// refuses it with a `storeInvariant` constraint before it begins a transaction.
    case otherProcess
}

/// Which part of a segmented response a transaction applies (backbone 2.2); `final` is the final-segment flag.
package enum BatchSegment: Sendable, Equatable {
    /// A head or room segment that does not advance the position.
    case partial(index: Int)
    /// The last segment; advances the position.
    case final(index: Int)
}

/// Identity of one intent; equal to the command ID for command-born intents (backbone 4.3).
///
/// Declared in FabricStore because `CommitOrigin.intent` carries it and FabricStore sits below FabricWork,
/// which uses this type rather than a copy of its own.
package struct IntentID: Sendable, Hashable, PublicLogValue {
    /// Sixteen random bytes.
    package let bytes: [UInt8]

    /// Validates sixteen bytes read from storage.
    package init(bytes: [UInt8]) throws(IdentifierLengthError) {
        guard bytes.count == 16 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// An ID read from an existing payload or reason column.
    package init?(storedHex text: String) {
        guard text.utf8.count == 32, let bytes = Hexadecimal.decodeStoredPairs(text) else { return nil }
        self.init(validated: bytes)
    }

    /// A new random intent ID.
    package static func random() -> IntentID {
        IntentID(validated: RandomBytes.sixteen())
    }

    /// The intent ID a command-born intent takes: the command's own ID (backbone 4.2, 7.4).
    package init(_ command: CommandID) {
        bytes = command.bytes
    }

    /// The 32 lower-case hex digits; Fabric-generated, logged `.public` (7.2).
    package var description: String { Hexadecimal.encode(bytes) }

    /// Wraps bytes known to be valid.
    private init(validated bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// The stable name of a deferred job, used for marks, logs and `CommitOrigin.job` (DC 5.5).
package struct JobName: Sendable, Hashable, CustomStringConvertible {
    /// The name, such as `recount`.
    package let rawValue: String

    /// A job name.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// Schema steps run by the migrator (backbone 3.8).
    package static let schemaMigration = JobName("schemaMigration")
    /// Repairs written by the projection audit (backbone 2.3).
    package static let projectionAudit = JobName("projectionAudit")

    /// The name itself; job names are Fabric constants and log `.public`.
    package var description: String { rawValue }
}

/// Random identifier bytes.
enum RandomBytes {
    /// Sixteen bytes from the system generator.
    static func sixteen() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }
}

/// Why a fixed-length random identifier was refused.
package enum IdentifierLengthError: Error, Sendable, Equatable {
    /// The identifier had this many bytes instead of sixteen.
    case wrongLength(Int)
}
