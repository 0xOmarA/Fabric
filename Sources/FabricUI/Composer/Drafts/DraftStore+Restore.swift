internal import FabricCore
internal import FabricStore
internal import os

/// Settings › Storage's "Recover drafts" (ES 1.8.14): a draft read out of a damaged `ui.sqlite` goes back into the live
/// file under the same account, room and thread. Its document is sealed with the account's key under the same row key,
/// so it is checked to open with that account's key now and then stored as it is, never as plaintext. A draft the user
/// wrote since the file was recreated is newer and stays; the salvaged one is not stored over it.
extension DraftStore: DraftRestoring {
    /// Restores `draft` and says how it went.
    package func restore(_ draft: SalvagedDraft) async -> DraftRestoreOutcome {
        guard let key = Self.key(of: draft) else {
            return .couldNotStore
        }
        let row = key.row
        let sealed = SealedBlob(bytes: draft.sealedDocument)
        let sealing = keys.key(for: key.account)
        do {
            _ = try await database.read { txn throws(StoreFailure) in
                try txn.unseal(sealed, column: DraftModule.documentColumn, rowKey: row.sealingKey, with: sealing)
            }
        } catch {
            Log.ui.notice("a salvaged draft does not open with the account's key: \(cases: error)")
            return .couldNotUnseal
        }
        let savedAt = now()
        do {
            let stored = try await database.write { txn throws(StoreFailure) -> Bool in
                guard try txn.query(DraftQuery.document, DraftBindings(key: row, document: .none)).first == nil else {
                    return false
                }
                try txn.execute(DraftStatement.upsert, DraftBindings(key: row, document: .sealed(sealed, savedAt: savedAt)))
                try txn.execute(DraftSentStatement.delete, DraftSentBindings(key: row, send: .none))
                return true
            }
            return stored ? .restored : .couldNotStore
        } catch {
            Log.ui.error("a salvaged draft could not be stored: \(cases: error)")
            return .couldNotStore
        }
    }

    /// The live key of a salvaged draft, nil when its room or thread root does not parse.
    private static func key(of draft: SalvagedDraft) -> TimelineKey? {
        guard let room = try? RoomId(draft.room) else {
            return nil
        }
        switch draft.thread {
        case .main:
            return TimelineKey(account: draft.account, room: room, thread: .main)
        case .thread(let root):
            guard let event = try? EventId(root) else {
                return nil
            }
            return TimelineKey(account: draft.account, room: room, thread: .thread(root: event))
        }
    }
}
