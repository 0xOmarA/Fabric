/// Evidence that justifies moving the user's read position (PN 1.11.3, C5). Declared beside
/// `DestructiveConsent` so DC's mark-read command can carry it (PN-B11).
///
/// Its initialisers are callable only from files on `scripts/read-evidence-allowlist.txt` (lint L12:
/// `ReceiptGate.swift`, `NotificationResponseRouter.swift` and the explicit mark-read actions); that is why
/// it is a struct with two initialisers over a read-only `basis`, which the lint can see, rather than a bare
/// enum whose cases anyone could construct. The agent has no allowlisted file that builds `seen`. PN 1.11.3
/// still declares a bare enum and spells `ReadEvidence.userAction(.notificationAction)`; the struct shape is
/// requested as a PN change record (backbone 10.5), and `ReadEvidence(userAction: .notificationAction)` is
/// the spelling to use. L12 catches `ReadEvidence(`, `ReadEvidence.init(`, `.init(seen:` and
/// `.init(userAction:` only when the call opens on one line, so a construction split across lines (a line
/// break between the type name and the parenthesis, or between `.init(` and the argument label) escapes it:
/// always write the call on one line.
package struct ReadEvidence: Sendable, Equatable {
    /// What the evidence rests on.
    package let basis: ReadEvidenceBasis

    /// The receipt gate saw the event displayed to an attentive user.
    package init(seen proof: SeenProof) {
        basis = .seen(proof)
    }

    /// The user explicitly asked.
    package init(userAction action: UserReadAction) {
        basis = .userAction(action)
    }
}

/// What a read position move rests on.
package enum ReadEvidenceBasis: Sendable, Equatable {
    /// The gate saw the event displayed to an attentive user.
    case seen(SeenProof)
    /// The user explicitly asked.
    case userAction(UserReadAction)
}

/// The event the receipt gate saw (`AttentionFacts.isSeen` held for its row) and the timeline it was
/// seen in. Holds no clock instant, so commands carrying it can be persisted (backbone 3.7).
package struct SeenProof: Sendable, Equatable {
    /// The seen event.
    package let event: EventKey
    /// The timeline it was displayed in.
    package let thread: ThreadSelection

    /// A proof for `event` in `thread`.
    package init(event: EventKey, thread: ThreadSelection) {
        self.event = event
        self.thread = thread
    }
}

/// Explicit read requests.
package enum UserReadAction: Sendable, Equatable {
    /// Mark as Read on a notification.
    case notificationAction
    /// Mark room as read in the room list.
    case markRoomRead
    /// Explicitly opening a conversation from its list.
    case openConversation
    /// An approved agent-access client marked the room read (`mark_as_read`, agent access 6.6, CR-W12-50).
    case agentAccess(ClientKey)
    /// A reply sent from a Threads tab card's reply box (DESIGN.md C54): replying is an explicit act, which reads the
    /// thread up to the newest reply the card showed.
    case threadReply
}
