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
/// for repair. The audit compares derived rows against primary data inside a single snapshot.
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
    /// Compare only the fields determined by this snapshot, without writing or retaining a copy.
    func matchesRebuild(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool
}

/// Stable length-prefixed SHA-256 encoding used for stored content versions and notification IDs.
package struct ContentDigester: Sendable {
    /// The running hash.
    private var hasher = SHA256()

    /// An empty digester.
    package init() {}

    /// Adds an integer.
    package mutating func add(_ value: Int64) {
        absorb(tag: 1, Self.bigEndian(UInt64(bitPattern: value)))
    }

    /// Adds bytes.
    package mutating func add(_ value: [UInt8]) {
        absorb(tag: 3, value)
    }

    /// The digest of everything added.
    package func finish() -> [UInt8] {
        Array(hasher.finalize())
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
