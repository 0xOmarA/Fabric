package import FabricCore
package import FabricRichText
package import FabricStore

/// A draft store that keeps nothing: the composer of an edit in place (DESIGN.md C61) shares its room's draft key, and
/// neither its keystrokes nor its sent edit may touch the conversation box's saved draft.
nonisolated package struct UnsavedDrafts: DraftStoring {
    /// A store that keeps nothing.
    package init() {}

    /// Keeps nothing.
    package func save(_ document: RichDocument, for key: TimelineKey) async throws(DraftStoreFailure) {}

    /// Keeps nothing.
    package func markSending(_ document: RichDocument, as transaction: TransactionId, for key: TimelineKey) async throws(DraftStoreFailure) {}

    /// There is never a draft.
    package func draft(for key: TimelineKey) async throws(StoreFailure) -> DraftRead {
        .none
    }

    /// Deletes nothing.
    package func delete(_ key: TimelineKey) async throws(StoreFailure) {}
}
