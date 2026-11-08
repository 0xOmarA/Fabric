internal import FabricStrings
package import FabricSync

/// What an own message on its way shows under it (DESIGN 3.12.2): the status line's words while it sends or waits,
/// with the upload's share while it uploads, or the failure line's words once it was blocked or failed. Waits are
/// never red; only `blocked` and `failed` are.
nonisolated package enum SendingState: Equatable {
    /// The status line's words, and the share of the upload done while it uploads.
    case status(String, progress: Double?)
    /// The failure line's words.
    case failure(String)

    /// The state of a message in `phase`.
    package init(_ phase: OutgoingPhase) {
        switch phase {
        case .queued, .sending: self = .status(L10n.timelineSending(), progress: nil)
        case .waiting(let prerequisite): self = .status(Self.waiting(prerequisite), progress: nil)
        case .uploading(let done, let total):
            self = .status(L10n.timelineSending(), progress: total > 0 ? Double(done) / Double(total) : 0)
        case .sent: self = .status(L10n.timelineDelivered(), progress: nil)
        case .blocked(.contentTooLarge), .blocked(.fileTooLarge): self = .failure(L10n.timelineNotSentTooLarge())
        case .blocked(.trustPolicy): self = .failure(L10n.timelineNotSent())
        case .failed(.userLimited): self = .failure(L10n.timelineNotDeliveredLimit())
        case .failed(.encryptionUnsupported): self = .failure(L10n.timelineNotSentEncryption())
        case .failed(.notJoined), .failed(.targetGone): self = .failure(L10n.timelineNotSentLeft())
        case .failed(.rejected), .failed(.resourceLimited), .failed(.noAnswer), .failed(.attachmentUnreadable), .failed(.localFault):
            self = .failure(L10n.timelineNotDelivered())
        }
    }

    /// Whether the message shows the failure line, which takes a line under it even when it is not the newest.
    package var isFailure: Bool {
        if case .failure = self { true } else { false }
    }

    /// The words of a wait.
    private static func waiting(_ prerequisite: Prerequisite) -> String {
        switch prerequisite {
        case .ownJoinObserved: L10n.timelineWaitingJoin()
        case .encryptionKnown, .completeMembership, .keyShares: L10n.timelineWaitingKeys()
        case .targetSent: L10n.timelineSending()
        case .custodyMirrorWritable: L10n.timelineWaitingKeychain()
        }
    }
}
