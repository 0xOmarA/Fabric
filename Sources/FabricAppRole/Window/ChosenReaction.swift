internal import FabricCore
internal import FabricStrings

/// An emoji a person chose in the reaction picker: it is recorded to be sent, or the person is told that it was not,
/// never nothing (owner, 2026-11-13: a choice the picker accepted must not vanish).
package enum ChosenReaction {
    /// What records a chosen reaction to be sent: the room's `toggleReaction`, which fails only when the inbox cannot
    /// take the command.
    package typealias Submit = () async throws -> Void

    /// Runs `submit`, which records the reaction to be sent; when it fails, logs why and hands the person's message to
    /// `tell`.
    package static func record(
        _ submit: Submit, otherwiseTell tell: (String) -> Void
    ) async {
        do {
            try await submit()
        } catch {
            Log.ui.error("a reaction could not be recorded: \(cases: error)")
            tell(L10n.reactionNotRecorded())
        }
    }
}
