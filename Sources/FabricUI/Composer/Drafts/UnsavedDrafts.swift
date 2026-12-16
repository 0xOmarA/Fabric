package import FabricCore
package import FabricRichText
package import FabricStore

/// A draft store that keeps nothing: the composer of an edit in place (DESIGN.md C61) shares its room's draft key, and
/// neither its keystrokes nor its sent edit may touch the conversation box's saved draft.
nonisolated package struct UnsavedDrafts: DraftStoring {
    /// A store that keeps nothing.
    package init() {}

    /// Keeps nothing.
    package func save(_ document: RichDocument, position: DraftEditingPosition?, for key: TimelineKey) async throws(DraftStoreFailure) {}

    /// There is never a draft.
    package func draft(for key: TimelineKey) async throws(StoreFailure) -> PositionedDraftRead {
        (.none, nil)
    }

    /// Deletes nothing.
    package func delete(_ key: TimelineKey) async throws(StoreFailure) {}
}
