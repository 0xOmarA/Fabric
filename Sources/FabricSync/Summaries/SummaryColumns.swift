internal import FabricCore
internal import FabricStore

/// Reading identifiers and integers from the columns of summary, list and space rows; a stored value its type
/// refuses is `corruptRow(.outOfRange)` at its column, never a default (DC 2.2).
enum SummaryColumns {
    /// The user ID at `index`.
    static func user(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> UserId {
        let text = try row.text(index)
        guard let user = try? UserId(text) else {
            throw row.failure(index, .outOfRange)
        }
        return user
    }

    /// The room ID at `index`.
    static func roomID(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> RoomId {
        let text = try row.text(index)
        guard let room = try? RoomId(text) else {
            throw row.failure(index, .outOfRange)
        }
        return room
    }

    /// The room integer at `index`, or nil for a column whose absence is certain.
    static func optionalRoom(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> RoomNid? {
        guard let raw = try row.optionalInt64(index) else {
            return nil
        }
        guard let room = try? RoomNid(raw) else {
            throw row.failure(index, .outOfRange)
        }
        return room
    }

    /// The user integer at `index`, or nil for a column whose absence is certain.
    static func optionalUser(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> UserNid? {
        guard let raw = try row.optionalInt64(index) else {
            return nil
        }
        guard let user = try? UserNid(raw) else {
            throw row.failure(index, .outOfRange)
        }
        return user
    }
}
