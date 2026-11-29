internal import FabricCore
internal import FabricStrings

/// An emoji a person chose in the reaction picker: it is recorded to be sent, or the person is told that it was not,
/// never nothing (owner, 2026-11-13: a choice the picker accepted must not vanish).
package enum ChosenReaction {
    /// Runs `submit`, which records the reaction to be sent (the room's `toggleReaction`, which fails only when the
    /// inbox cannot take the command), and returns what it returned; when it fails, logs why, hands the person's message
    /// to `tell` and returns nil.
    @discardableResult
    package static func record<Value>(
        _ submit: () async throws -> Value, otherwiseTell tell: (String) -> Void
    ) async -> Value? {
        do {
            return try await submit()
        } catch {
            Log.ui.error("a reaction could not be recorded: \(cases: error)")
            tell(L10n.reactionNotRecorded())
            return nil
        }
    }
}
