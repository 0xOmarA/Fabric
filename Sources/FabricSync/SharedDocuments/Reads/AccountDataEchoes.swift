package import FabricCore
package import FabricStore
internal import FabricJSON
internal import FabricWork

/// The echo of an account-data edit the account made: the stored copy of its document, once a commit after the edit
/// was recorded wrote it (sync storing the server's document stamps `updated_commit`), shows the edit's effect.
///
/// A follower of a `sync.editSharedDocument` edit of account data reads it, as `StateEchoes` serves room state: the
/// kind deletes its succeeded row, so the store's copy is what tells that the server took the edit.
///
/// ```swift
/// let bound = try await readers.read { _ throws(StoreFailure) in }.version.commitSeq
/// // ... record the edit, then at each commit:
/// let landed = try AccountDataEchoes.showsEffect(of: edit, storedAfter: bound, in: snapshot)
/// ```
package enum AccountDataEchoes {
    /// Whether the stored copy of `edit`'s account-data document, written by a commit after `bound`, shows the edit's
    /// effect; false for any other document, and while no such copy is stored.
    package static func showsEffect(of edit: KeyedDocumentEdit, storedAfter bound: CommitSeq, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> Bool
    {
        let bytes: [UInt8]?
        switch edit.key {
        case .globalAccountData(let type):
            bytes = try snapshot.query(GlobalAccountDataAfterQuery.content, Parameters(type.rawValue, bound)).first
        case .roomAccountData(let room, let type):
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return false
            }
            bytes = try snapshot.query(RoomAccountDataAfterQuery.content, Parameters(nid, type.rawValue, bound)).first
        case .state, .pushRule, .roomTags:
            return false
        }
        guard let bytes, let root = try? JSONDocument.parse(bytes).root, let object = try? JSONObject(json: root) else {
            return false
        }
        return SharedDocumentMerge.isEffectPresent(edit, in: .present(object))
    }
}

/// The global account-data document of one type, written by a commit after a bound.
private enum GlobalAccountDataAfterQuery: StoreQuery {
    /// By type and bound.
    case content

    /// The type and the commit the document must have been written after.
    typealias Bindings = Parameters<String, CommitSeq>
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1 AND updated_commit > ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One room's account-data document of one type, written by a commit after a bound.
private enum RoomAccountDataAfterQuery: StoreQuery {
    /// By room, type and bound.
    case content

    /// The room, the type and the commit the document must have been written after.
    typealias Bindings = Parameters<RoomNid, String, CommitSeq>
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 2 AND room_nid = ?1 AND type = ?2 AND updated_commit > ?3" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
