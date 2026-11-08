internal import FabricCore
internal import FabricStrings
package import FabricPresentation
internal import FabricSync
internal import FabricWork

/// What an own message on its way shows under it (DESIGN 3.12.2): nothing for its first 2 s, then the status line's
/// words while it sends or waits, with the upload's share while it uploads, or the failure line's words once it was
/// blocked or failed. Waits are never red; only `blocked` and `failed` are. A send parked while the account is
/// suspended waits, grey, and goes by itself when the suspension lifts.
nonisolated package enum SendingState: Equatable {
    /// Nothing yet: a message queued, sending or waiting (for keys, membership, its thread's root…) for less than 2 s
    /// keeps its row as it is and its status line empty, so an ordinary send never flashes "Sending…" or a wait before
    /// "Delivered".
    case quiet
    /// The status line's words, and the share of the upload done while it uploads.
    case status(String, progress: Double?)
    /// The failure line's words.
    case failure(String)

    /// The state of `echo`: its phase, where its queue stands, whether it has waited 2 s and, while the trust policy
    /// holds it, who for.
    package init(_ echo: OutgoingEchoItem) {
        switch (echo.phase, echo.queue) {
        case (.blocked(.trustPolicy), _):
            self = .failure(Self.held(by: echo.heldBy))
        case (.blocked, _), (.failed, _):
            self = Self(phase: echo.phase)
        case (_, .parked(.accountRestricted)):
            self = .status(L10n.timelineWaitingSuspended(), progress: nil)
        case (.queued, _), (.sending, _), (.waiting, _):
            self = echo.pendingLook == .shown ? Self(phase: echo.phase) : .quiet
        default:
            self = Self(phase: echo.phase)
        }
    }

    /// The state of a message in `phase`, whatever its queue.
    private init(phase: OutgoingPhase) {
        switch phase {
        case .queued, .sending: self = .status(L10n.timelineSending(), progress: nil)
        case .waiting(let prerequisite): self = .status(Self.waiting(prerequisite), progress: nil)
        case .uploading(let done, let total):
            self = .status(L10n.timelineSending(), progress: total > 0 ? Double(done) / Double(total) : 0)
        case .sent: self = .status(L10n.timelineDelivered(), progress: nil)
        case .blocked(.contentTooLarge), .blocked(.fileTooLarge): self = .failure(L10n.timelineNotSentTooLarge())
        case .blocked(.trustPolicy): self = .failure(Self.held(by: []))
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

    /// The failure words of a message the trust policy holds back for `people`: one or two named, three or more
    /// counted, plain "Not sent" while they are not known.
    private static func held(by people: [UserText]) -> String {
        switch people.count {
        case 0: L10n.timelineNotSent()
        case 1: L10n.timelineNotSentNewDeviceOne(person: people[0])
        case 2: L10n.timelineNotSentNewDeviceTwo(first: people[0], second: people[1])
        default: L10n.timelineNotSentNewDeviceMany(count: people.count)
        }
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
