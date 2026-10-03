internal import CryptoKit
internal import Foundation

/// Where a projection runs; a projection reads only primary data and earlier stages (backbone 2.3).
package enum ProjectionStage: Int, Sendable, Comparable, CaseIterable {
    /// Per-event derived data (relations, effective content).
    case perEvent = 1
    /// Per-room aggregates (summary, unread counts, call state).
    case perRoom = 2
    /// Cross-room (notification ledger, room-list order, space graph).
    case crossRoom = 3
    /// Durable marks for deferred work (search indexing).
    case deferredMarks = 4

    /// Orders stages.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A derived value maintained in the same transaction as its inputs (Law 4, backbone 2.3).
///
/// `apply` is incremental and bounded by its dirty scopes; `rebuild` recomputes a scope from primary data
/// for repair and the audit; `digest` and `storedDigest` let the audit (BB-A9) compare a recomputation made
/// off the writer with the stored rows without writing anything unless they differ.
package protocol Projection: Sendable {
    /// Stable name, used in logs and audits.
    static var name: ProjectionName { get }
    /// Pipeline stage.
    static var stage: ProjectionStage { get }
    /// Inputs that invalidate it.
    static var inputs: Set<InputKind> { get }
    /// The derived kind it writes, so later stages and subscribers see it.
    static var output: InputKind { get }
    /// Recomputes for the dirty scopes; O(changed rows), never O(account).
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure)
    /// Recomputes a scope from primary data only (repair and the projection audit).
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure)
    /// The digest of what `rebuild` would write for `scope`, computed from primary data in a snapshot.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest
    /// The digest of the rows stored for `scope` in a snapshot.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
}

/// A SHA-256 digest of one projection scope's rows, compared by the projection audit.
package struct ProjectionDigest: Sendable, Hashable {
    /// The 32 digest bytes.
    package let bytes: [UInt8]

    /// Wraps digest bytes.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// Builds a `ProjectionDigest` from a sequence of values, each length-prefixed so that no two different
/// sequences of values can produce the same input to the hash.
///
/// ```swift
/// var digester = ProjectionDigester()
/// rows.forEach { digester.add($0.room); digester.add($0.total) }
/// return digester.finish()
/// ```
package struct ProjectionDigester: Sendable {
    /// The running hash.
    private var hasher = SHA256()

    /// An empty digester.
    package init() {}

    /// Adds an integer.
    package mutating func add(_ value: Int64) {
        absorb(tag: 1, Self.bigEndian(UInt64(bitPattern: value)))
    }

    /// Adds text by its UTF-8 bytes.
    package mutating func add(_ value: String) {
        absorb(tag: 2, Array(value.utf8))
    }

    /// Adds bytes.
    package mutating func add(_ value: [UInt8]) {
        absorb(tag: 3, value)
    }

    /// The digest of everything added.
    package func finish() -> ProjectionDigest {
        ProjectionDigest(bytes: Array(hasher.finalize()))
    }

    /// Feeds a type tag, the length and the bytes of one value.
    private mutating func absorb(tag: UInt8, _ bytes: [UInt8]) {
        hasher.update(data: [tag] + Self.bigEndian(UInt64(bytes.count)) + bytes)
    }

    /// The eight big-endian bytes of `value`.
    private static func bigEndian(_ value: UInt64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
    }
}
