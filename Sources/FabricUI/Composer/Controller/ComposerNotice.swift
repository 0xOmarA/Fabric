package import FabricWork
internal import FabricStrings

/// The one-line notice above a composer after a send came back (ES 1.8.6 rule 9, backbone 5.2): the message is in
/// the composer again and the notice says why it was not sent.
nonisolated package enum ComposerNotice: Sendable, Equatable {
    /// The inbox could not record the send; the document was restored.
    case sendFailed(CommandSubmitFailure)
    /// A slash command's argument was missing or invalid; the text was restored.
    case invalidCommand(String)

    /// The localised text.
    package var text: String {
        switch self {
        case .sendFailed(.diskFull): L10n.composerSendFailedDiskFull()
        case .sendFailed(.sealingKeyUnavailable): L10n.composerSendFailedKeyUnavailable()
        case .sendFailed(.storage): L10n.composerSendFailedStorage()
        case .invalidCommand(let name): L10n.composerInvalidCommand(command: name)
        }
    }
}
