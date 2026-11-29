internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
package import FabricSync

/// What the window's alert says when the server refused a message's removal (DESIGN 3.8.5, the alert table's "A refused
/// removal"): "This message couldn't be removed." for a removal of another member's message, "This message couldn't be
/// unsent." for the account's own, "This reaction couldn't be removed." for a reaction taken back ([C49]), and under it
/// the reason sentence of the refusal, the one the room forms give for the same failure. The message keeps its row and
/// the pill its place; the alert has OK only.
nonisolated package struct RemovalRefusalWords: Sendable, Equatable {
    /// The alert's title.
    package let title: String
    /// The sentence under it.
    package let reason: String

    /// What a refused removal took back.
    package enum Removed: Sendable {
        /// A message: Delete, Undo Send… or Remove….
        case message
        /// The account's reaction.
        case reaction
    }

    /// The words of `refusal`, the removal of `removed`.
    package init(_ refusal: RedactionRefusal, of removed: Removed) {
        title =
            switch (removed, refusal.purpose) {
            case (.reaction, _): L10n.timelineReactionRemovalRefused()
            case (.message, .removal): L10n.timelineRemovalRefused()
            case (.message, .unsend): L10n.timelineUnsendRefused()
            }
        reason = Self.reason(of: refusal.failure)
    }

    /// The reason sentence of `failure`, as the room forms say the same failure: a refusal by the server says what its
    /// code means, an account or server limit names it, a server that never answered says so, and anything else is a
    /// fault inside Fabric.
    static func reason(of failure: SendFailure) -> String {
        let notice: ConnectionNotice =
            switch failure {
            case .rejected(let code): .refused(MatrixErrorKind.payloadFree(code: code.rawValue) ?? .unrecognizedCode(code))
            case .userLimited(let limit): .refused(.userLimitExceeded(limit))
            case .resourceLimited(let limit): .refused(.resourceLimitExceeded(limit))
            case .noAnswer, .serverNotAnswering: .noAnswer
            case .identityUnconfirmed, .encryptionUnsupported, .notJoined, .attachmentUnreadable, .targetGone, .localFault,
                .keptUnencrypted, .couldNotEncrypt:
                .internalFault
            }
        return RoomAdminCopy.failure(.connection(notice))
    }
}
