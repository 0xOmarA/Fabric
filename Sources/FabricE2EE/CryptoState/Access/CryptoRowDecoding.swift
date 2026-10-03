package import FabricCore
internal import FabricCrypto
internal import FabricStore

/// `row_version` of a crypto-state row: +1 on every write of its state, so a cache keyed by it (the Megolm
/// ratchet cache, EI 1.20) can never serve a superseded state.
package struct RowVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The version, starting at 1 when the row is inserted.
    package let value: Int64

    /// Validates a version read from storage.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 1 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// Orders by value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }

    /// The decimal value.
    package var description: String { String(value) }
}

/// Typed column readers shared by the crypto-state row decoders; each failure is `corruptRow` at the column.
extension RowCursor {
    /// A Curve25519 public key stored as its 32 bytes.
    func curve25519(_ index: Int32) throws(StoreFailure) -> Curve25519PublicKey {
        let bytes = try blob(index)
        do {
            return try Curve25519PublicKey(validating: bytes)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// An Ed25519 public key stored as its 32 bytes.
    func ed25519(_ index: Int32) throws(StoreFailure) -> Ed25519PublicKey {
        let bytes = try blob(index)
        do {
            return try Ed25519PublicKey(validating: bytes)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// A commit counter.
    func commitSeq(_ index: Int32) throws(StoreFailure) -> CommitSeq {
        let raw = try int64(index)
        do {
            return try CommitSeq(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// A row version.
    func rowVersion(_ index: Int32) throws(StoreFailure) -> RowVersion {
        let raw = try int64(index)
        do {
            return try RowVersion(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// A non-negative count.
    func count(_ index: Int32) throws(StoreFailure) -> Int64 {
        let raw = try int64(index)
        guard raw >= 0 else {
            throw failure(index, .outOfRange)
        }
        return raw
    }

    /// An interned room.
    func roomNid(_ index: Int32) throws(StoreFailure) -> RoomNid {
        let raw = try int64(index)
        do {
            return try RoomNid(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// An interned user.
    func userNid(_ index: Int32) throws(StoreFailure) -> UserNid {
        let raw = try int64(index)
        do {
            return try UserNid(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }
}

/// The failure of a write that expected a row the transaction does not hold: a caller bug, never a state
/// to continue from, so the transaction rolls back and no output depends on a write that did not happen.
func missingRow(_ table: String, module: SchemaModuleID = .e2ee) -> StoreFailure {
    .constraint(ConstraintName(kind: .storeInvariant, detail: "\(module).\(table) has no row for this write"))
}
