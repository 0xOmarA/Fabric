package import FabricPresentation
package import FabricWork
internal import FabricStrings

/// The one-line notice above a composer after a send came back (ES 1.8.6 rule 9, backbone 5.2): the message is in
/// the composer again and the notice says why it was not sent. It also says why Forward… on a row of the composer's
/// card sent no copy (DESIGN.md 3.8.5), since an error shows where it happened, never in a sheet or a toast (3.0).
nonisolated package enum ComposerNotice: Sendable, Equatable {
    /// The inbox could not record the send; the document was restored.
    case sendFailed(CommandSubmitFailure)
    /// This edit crosses imported formatting the editor cannot reproduce. The original and draft are retained.
    case editFormattingUnavailable
    case editTooLarge
    case editWaitingForRecording
    case pendingEditEmpty
    /// A slash command's argument was missing or invalid; the text was restored.
    case invalidCommand(String)
    /// A room command the room's rules refuse; the text was restored and nothing was sent (ES 1.8.6 rule 10).
    case commandRefused(SlashRefusal)
    /// Forward… of a message on this card sent no copy: the store could not read the message or record the copy.
    case forwardFailed(CommandSubmitFailure)
    /// Forward… of a message on this card sent no copy: the message was removed, or can no longer be read, by the
    /// time the copy was made.
    case forwardUnreadable
    case forwardChanged
    /// New Message's conversation could not be started; the text was restored, and the sentence says why.
    case conversationNotStarted(String)
    /// The draft could not be saved on this Mac: the text stays in the box and Fabric keeps trying to save it.
    case draftNotSaved
    case draftTooLongToSetAside
    /// A user-requested repeat of the local draft read is in progress.
    case draftReading
    /// The local draft read failed and can be tried again.
    case draftReadUnavailable
    /// Fabric is finding out whether the previous send reached the inbox.
    case draftCheckingSend
    /// The previous send's recorded state remains unknown. The saved draft is retained.
    case draftSendUnresolved
    /// The box holds a notification's Reply that could not be recorded: it was not sent.
    case replyNotSent
    /// Forward… of a message on this card sent no copy: no conversation can take it now.
    case forwardNoDestination
    /// The chosen conversation can no longer take the copy.
    case forwardDestinationUnavailable

    /// The localised text.
    package var text: String {
        switch self {
        case .sendFailed(.diskFull): L10n.composerSendFailedDiskFull()
        case .sendFailed(.sealingKeyUnavailable): L10n.composerSendFailedKeyUnavailable()
        case .sendFailed(.storage): L10n.composerSendFailedStorage()
        case .editFormattingUnavailable: L10n.composerEditFormattingUnavailable()
        case .editTooLarge: L10n.composerEditTooLarge()
        case .editWaitingForRecording: L10n.composerEditWaitingForRecording()
        case .pendingEditEmpty: L10n.composerPendingEditEmpty()
        case .invalidCommand(let name): L10n.composerInvalidCommand(command: name)
        case .commandRefused(let refusal): refusal.sentence
        case .forwardFailed(.diskFull): L10n.composerForwardFailedDiskFull()
        case .forwardFailed(.sealingKeyUnavailable): L10n.composerForwardFailedKeyUnavailable()
        case .forwardFailed(.storage): L10n.composerForwardFailedStorage()
        case .forwardUnreadable: L10n.composerForwardUnreadable()
        case .forwardChanged: L10n.composerForwardChanged()
        case .conversationNotStarted(let sentence): sentence
        case .draftNotSaved: L10n.composerDraftNotSaved()
        case .draftTooLongToSetAside: L10n.composerDraftTooLongToSetAside()
        case .draftReading: L10n.composerDraftReading()
        case .draftReadUnavailable: L10n.composerDraftReadUnavailable()
        case .draftCheckingSend: L10n.composerDraftCheckingSend()
        case .draftSendUnresolved: L10n.composerDraftSendUnresolved()
        case .replyNotSent: L10n.composerReplyNotSent()
        case .forwardNoDestination: L10n.composerForwardNoDestination()
        case .forwardDestinationUnavailable: L10n.forwardDestinationUnavailable()
        }
    }

    /// The notice belongs to draft restoration, so a later successful read can clear it.
    var isDraftRecovery: Bool {
        self == .draftReading || self == .draftReadUnavailable || self == .draftCheckingSend || self == .draftSendUnresolved
    }

    /// The local retry action is available again after a recovery attempt finishes.
    var offersDraftRetry: Bool {
        self == .draftReadUnavailable || self == .draftSendUnresolved
    }
}

/// The sentence of a refused room command (DESIGN 3.11's notice rows, CR-W14-22): the composer's notice, and the sheet's
/// when the window refuses a command the composer carried out while the rules were unknown.
nonisolated extension SlashRefusal {
    /// The localised sentence.
    package var sentence: String {
        switch (command, reason) {
        case (.invite, _): L10n.composerRefusedInvite()
        case (.kick, .lacksPower): L10n.composerRefusedKick()
        case (.kick, .targetNotOutranked(_, let name)): L10n.composerRefusedKickRole(member: name)
        case (.ban, .lacksPower): L10n.composerRefusedBan()
        case (.ban, .targetNotOutranked(_, let name)): L10n.composerRefusedBanRole(member: name)
        case (.unban, .lacksPower): L10n.composerRefusedUnban()
        case (.unban, .targetNotOutranked(_, let name)): L10n.composerRefusedUnbanRole(member: name)
        case (.topic, _): L10n.composerRefusedTopic()
        }
    }
}
