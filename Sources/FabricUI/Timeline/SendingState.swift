internal import FabricCore
internal import FabricStrings
package import FabricPresentation
internal import FabricSync
internal import FabricWork
internal import Foundation

/// The first two seconds are quiet. Delayed text shows a clock beside the last line.
/// A failed send, a wait behind a failure and a suspended send have their own lines.
/// More actions and VoiceOver give the full delivery state. Waits are never red. A send parked while the
/// account is suspended waits, grey, and goes by itself when the suspension lifts; so does one the server holds back for
/// its rate limit, whose words say the server asked Fabric to slow down. A send that waited an hour without a connection
/// is held: it turns red, "Not sent", and goes only if the person chooses Send Now.
nonisolated package enum SendingState: Equatable {
    /// Nothing yet: a message queued, sending or waiting (for keys, membership, its thread's root…) for less than 2 s
    /// keeps its row and its label as they are, so an ordinary send never flashes "Sending…" or a wait.
    case quiet
    /// The words of where it stands: "Sending…", a wait, or "Delivered" once its server accepted it.
    case status(String)
    /// The failure line's words.
    case failure(String)
    /// A quiet notice where an own message was: an upload the user cancelled after its file reached the server, or
    /// may have; `title` says what happened, `text` what it means and who can act.
    case notice(title: String, text: String)

    /// The state of `echo` as its row and label show it: quiet for its first 2 s on its way, unless it waits behind a message
    /// not sent; otherwise as `asked(_:)`.
    package init(_ echo: OutgoingEchoItem) {
        if echo.heldAct != nil {
            // A room act's row exists only to say why it has not gone: held, or waiting behind something not sent.
            self = Self.asked(echo)
            return
        }
        switch (echo.phase, echo.queue) {
        case (.blocked, _), (.failed, _), (_, .parked(.accountRestricted)), (_, .parked(.noConnection)), (_, .behindNotSent):
            // A message waiting behind one not sent goes only when the person acts, so it says why at once.
            self = Self.asked(echo)
        case (.queued, _), (.sending, _), (.waiting, _):
            self = echo.pendingLook == .shown ? Self.asked(echo) : .quiet
        default:
            self = Self.asked(echo)
        }
    }

    /// Delayed text has no file caption. Keep its status independent of whether
    /// read receipts are visible, without duplicating an existing action or wait.
    static func pendingText(_ echo: OutgoingEchoItem) -> String? {
        guard echo.pendingLook == .shown, echo.media == nil, echo.heldAct == nil,
              transcriptWait(for: echo) == nil, case .status(let words) = Self(echo) else { return nil }
        switch echo.phase {
        case .queued, .sending, .waiting: return words
        case .sent, .uploading, .blocked, .failed, .withdrawn: return nil
        }
    }

    /// The neutral wait the transcript draws when a send cannot advance.
    static func transcriptWait(for echo: OutgoingEchoItem) -> String? {
        guard case .status(let words) = Self(echo) else { return nil }
        if let wait = echo.heldAct?.wait, wait != .held { return words }
        switch echo.queue {
        case .behindNotSent: return words
        case .parked(.accountRestricted) where echo.pendingLook == .shown: return words
        default: return nil
        }
    }

    /// The state of `echo` when someone asks (its More actions menu opens): from its first moment, with no quiet 2 s; its
    /// phase, where its queue stands and, while the trust policy holds it, who for.
    package static func asked(_ echo: OutgoingEchoItem) -> SendingState {
        if let act = echo.heldAct {
            switch act.wait {
            case .held: return .failure(HeldActWords.line(of: act))
            case .behind(.message): return .status(L10n.timelineActWaitingBehindMessage())
            case .behind(.act): return .status(L10n.timelineActWaitingBehindAct())
            }
        }
        return switch (echo.phase, echo.queue) {
        case (.withdrawn(let left), _): notice(left, name: echo.body?.revealForDisplay() ?? "")
        case (.blocked(.trustPolicy), _): .failure(held(by: echo.heldBy))
        case (.blocked, _), (.failed, _): SendingState(phase: echo.phase)
        case (_, .parked(.accountRestricted)): .status(L10n.timelineWaitingSuspended())
        case (_, .parked(.noConnection)):
            .failure(echo.writtenInOlderVersion ? L10n.timelineNotSentOlderVersion() : L10n.timelineNotSentNoConnection())
        case (_, .behindNotSent): .status(L10n.timelineWaitingBehindNotSent())
        case (.queued, .behindHeld(.message)), (.sending, .behindHeld(.message)), (.uploading, .behindHeld(.message)), (.waiting, .behindHeld(.message)):
            .status(L10n.timelineWaitingBehindHeld())
        case (.queued, .behindHeld(.act)), (.sending, .behindHeld(.act)), (.uploading, .behindHeld(.act)), (.waiting, .behindHeld(.act)):
            .status(L10n.timelineWaitingBehindHeldAct())
        case (.queued, .slowedByServer), (.sending, .slowedByServer), (.uploading, .slowedByServer), (.waiting, .slowedByServer):
            .status(L10n.timelineSendingSlowed())
        default: SendingState(phase: echo.phase)
        }
    }

    /// The state of a message in `phase`, whatever its queue.
    private init(phase: OutgoingPhase) {
        switch phase {
        case .queued, .sending: self = .status(L10n.timelineSending())
        case .uploading(let done, let total): self = .status(Self.uploadCaption(share: Self.uploadShare(done: done, total: total)))
        case .waiting(let prerequisite): self = .status(Self.waiting(prerequisite))
        case .sent: self = .status(L10n.timelineDelivered())
        case .blocked(.contentTooLarge), .blocked(.fileTooLarge): self = .failure(L10n.timelineNotSentTooLarge())
        case .blocked(.trustPolicy): self = .failure(Self.held(by: []))
        case .failed(.userLimited): self = .failure(L10n.timelineNotDeliveredLimit())
        case .failed(.encryptionUnsupported): self = .failure(L10n.timelineNotSentEncryption())
        case .failed(.notJoined), .failed(.targetGone): self = .failure(L10n.timelineNotSentLeft())
        case .failed(.serverNotAnswering): self = .failure(L10n.timelineNotSentNoServer())
        case .failed(.identityUnconfirmed): self = .failure(L10n.timelineNotSentIdentity())
        case .failed(.keptUnencrypted): self = .failure(L10n.timelineNotSentKeptUnencrypted())
        case .failed(.couldNotEncrypt): self = .failure(L10n.timelineNotSentCouldNotEncrypt())
        case .failed(.rejected(let code)):
            self = .failure("\(L10n.timelineNotDelivered()) · \(SendingFixes.refusalReason(code))")
        case .failed(.resourceLimited), .failed(.noAnswer), .failed(.attachmentUnreadable), .failed(.localFault):
            self = .failure(L10n.timelineNotDelivered())
        case .withdrawn(let left):
            self = Self.notice(left, name: "")
        }
    }

    /// The caption over a message's files while they are on their way, as Slack writes "Sending..." over its attachments:
    /// from the moment the files are queued until the stored message takes the row, nil once a send fails, is held, or
    /// for a message without files.
    package static func filesCaption(of echo: OutgoingEchoItem) -> String? {
        guard echo.media != nil, echo.heldAct == nil else { return nil }
        switch echo.phase {
        case .queued, .waiting, .uploading, .sending, .sent:
            if case .failure = SendingState(echo) { return nil }
            return L10n.timelineSending()
        case .blocked, .failed, .withdrawn:
            return nil
        }
    }

    /// The share handed to the connection so far.
    static func uploadShare(done: Int64, total: Int64) -> Double {
        total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
    }

    /// An upload finishes only after the server responds.
    static func uploadCaption(share: Double) -> String {
        share >= 1 ? L10n.composerUploadFinishing() : L10n.timelineUploadingProgress(percent: share.formatted(.percent.precision(.fractionLength(0))))
    }

    /// The notice of an upload cancelled after `left` reached the server, of the file named `name` (owner's words,
    /// 2026-11-13): what reached it and how sure the app is, then what it means in the room's kind.
    private static func notice(_ left: LeftUpload, name: String) -> SendingState {
        let title =
            switch left.reach {
            case .file: L10n.timelineCancelledUploaded(name: name)
            case .possiblyFile: L10n.timelineCancelledMayBeUploaded(name: name)
            case .previewOnly: L10n.timelineCancelledPreviewUploaded(name: name)
            }
        let text =
            switch left.protection {
            case .readable: L10n.timelineCancelledReadable()
            case .encrypted: L10n.timelineCancelledEncrypted()
            }
        return .notice(title: title, text: text)
    }

    /// Whether the message shows the failure line, the one line a message can have under it.
    package var isFailure: Bool {
        if case .failure = self { true } else { false }
    }

    /// The failure words of a message the trust policy holds back for `people`: one or two named, three or more
    /// counted, plain "Not sent" while they are not known.
    private static func held(by people: [UserText]) -> String {
        switch people.count {
        case 0: L10n.timelineNotSent()
        case 1: L10n.timelineNotSentIdentityChangedOne(person: people[0])
        case 2: L10n.timelineNotSentIdentityChangedTwo(first: people[0], second: people[1])
        default: L10n.timelineNotSentIdentityChangedMany(count: people.count)
        }
    }

    /// The words of a wait.
    private static func waiting(_ prerequisite: Prerequisite) -> String {
        switch prerequisite {
        case .ownJoinObserved: L10n.timelineWaitingJoin()
        case .encryptionKnown, .completeMembership, .keyShares: L10n.timelineWaitingKeys()
        case .serverAnswer: L10n.timelineWaitingServer()
        case .identityCheck: L10n.timelineWaitingIdentity()
        case .targetSent: L10n.timelineSending()
        case .custodyMirrorWritable: L10n.timelineWaitingKeychain()
        }
    }
}
