package import FabricCore
package import FabricStore

// The decoded rows of the room-state statements (`RoomStateStatements.swift`). Every decoder reports a
// value its type refuses as `corruptRow` at its column, never as a default (DC 2.2).

/// A one-column commit counter.
struct CommitRow: Sendable, SQLRowDecodable {
    /// The commit.
    let commit: CommitSeq

    /// Decodes the counter; a negative value is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        commit = try StoredCommit.decode(row, 0)
    }
}

/// The bookkeeping of one stored state key.
struct StateRowRecord: Sendable, SQLRowDecodable {
    /// How the row was written.
    let source: StateSource
    /// The commit that wrote it.
    let writtenCommit: CommitSeq
    /// The event in effect.
    let event: EventNid
    /// Whether its content is usable.
    let validity: StateContentValidity

    /// Decodes `source, written_commit, event_nid, validity`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        source = try row.code(StateSource.self, 0)
        writtenCommit = try StoredCommit.decode(row, 1)
        event = try StoredNid.event(row, 2)
        validity = try row.code(StateContentValidity.self, 3)
    }
}

/// One stored state key with its event's bytes.
struct StateContentRow: Sendable, SQLRowDecodable {
    /// Whether the content is usable.
    let validity: StateContentValidity
    /// The event in effect.
    let event: EventNid
    /// The event's stored bytes (its redacted form once redacted).
    let raw: [UInt8]

    /// Decodes `validity, event_nid, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        validity = try row.code(StateContentValidity.self, 0)
        event = try StoredNid.event(row, 1)
        raw = try row.blob(2)
    }
}

/// A one-column membership code.
struct MembershipRow: Sendable, SQLRowDecodable {
    /// The membership.
    let membership: Membership

    /// Decodes the code.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        membership = try row.code(Membership.self, 0)
    }
}

/// One member of a room's index.
package struct MemberRecord: Sendable, Hashable, SQLRowDecodable {
    /// The member.
    package let user: UserId
    /// The membership its current member event states.
    package let membership: Membership

    /// A member from its parts.
    package init(user: UserId, membership: Membership) {
        self.user = user
        self.membership = membership
    }

    /// Decodes `user_id, membership`; stored text that is no longer a user ID is `corruptRow(.outOfRange)`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        do {
            user = try UserId(text)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        membership = try row.code(Membership.self, 1)
    }
}

/// Decoding of stored commit counters.
enum StoredCommit {
    /// The commit at `index`; a negative value is `corruptRow(.outOfRange)`.
    static func decode(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> CommitSeq {
        let raw = try row.int64(index)
        do {
            return try CommitSeq(raw)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }
}

/// Decoding of stored interned integers.
enum StoredNid {
    /// The event integer at `index`; a non-positive value is `corruptRow(.outOfRange)`.
    static func event(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> EventNid {
        let raw = try row.int64(index)
        do {
            return try EventNid(raw)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }
}
