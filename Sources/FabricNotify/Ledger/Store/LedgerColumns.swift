internal import FabricCore
internal import FabricStore

/// Typed column readers the ledger's row decoders share: an interned integer that is not positive, or an
/// identifier of the wrong length, is `corruptRow(.outOfRange)` at the column it was read from.
extension RowCursor {
    /// The room nid at `index`.
    func roomNid(_ index: Int32) throws(StoreFailure) -> RoomNid {
        let raw = try int64(index)
        do {
            return try RoomNid(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// The user nid at `index`.
    func userNid(_ index: Int32) throws(StoreFailure) -> UserNid {
        let raw = try int64(index)
        do {
            return try UserNid(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// The event nid at `index`, when the column is not `NULL`.
    func optionalEventNid(_ index: Int32) throws(StoreFailure) -> EventNid? {
        guard let raw = try optionalInt64(index) else {
            return nil
        }
        do {
            return try EventNid(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// The intent ID at `index`.
    func intentID(_ index: Int32) throws(StoreFailure) -> IntentID {
        let bytes = try blob(index)
        do {
            return try IntentID(bytes: bytes)
        } catch {
            throw failure(index, .outOfRange)
        }
    }
}
