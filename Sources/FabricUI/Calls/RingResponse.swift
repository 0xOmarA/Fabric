internal import FabricComponents

/// Whether an account can send anything to its server now, as answering or declining a call needs (DESIGN.md 3.25.3,
/// 3.29.6): an account the server locked or suspended, one whose sign-in ended (signed out, or asked to sign in again),
/// one whose secrets cannot be read and one whose store a newer Fabric wrote cannot.
nonisolated package enum AccountSending: Sendable, Equatable {
    /// The account can send.
    case maySend
    /// It cannot: nothing it would send reaches the server.
    case cannotSend
}

/// Whether the account's network path is there, as answering a call needs: no answer can be sent without one.
nonisolated package enum RingConnection: Sendable, Equatable {
    /// Online, or not known to be offline.
    case online
    case offline
}

/// How an account stands towards a call that rings for it: whether it can send, and whether it is online.
nonisolated package struct RingStanding: Sendable, Equatable {
    /// Whether the account can send.
    package let sending: AccountSending
    /// Whether it is online.
    package let connection: RingConnection

    package init(sending: AccountSending, connection: RingConnection) {
        self.sending = sending
        self.connection = connection
    }

    /// An account that can send and is online, as an account's calls start before its health is read.
    package static let ready = RingStanding(sending: .maySend, connection: .online)
}

/// One of a ring's buttons, as the rule offers it.
nonisolated package enum RingButton: Sendable, Equatable {
    /// Not drawn and not offered: the server cannot honour it.
    case absent
    /// The first room read has not confirmed permission.
    case pending
    /// Drawn and offered, but a press would do nothing now, for this reason.
    case disabled(UnavailableReason)
    /// Drawn, offered, and a press acts.
    case enabled

    /// Whether a press acts.
    package var isEnabled: Bool {
        self == .enabled
    }
}

/// What a call ringing for the user offers (DESIGN.md 3.25.1, 3.25.3, 3.25.5, 3.29.6): the one rule of every way to
/// answer or decline it. The ring mirror draws Join and Not Now by it, the header's Join pill is enabled by it, and
/// Window › Answer Call and Decline Call are enabled by it for the same call, so no surface offers what another refuses.
///
/// - An account that cannot send (locked, suspended, signed out, its secrets unreadable, its store newer) is offered
///   neither: nothing it sends reaches the server, and a control the server cannot honour is never shown.
/// - Answering needs a confirmed room permission for `m.call.answer` (3.25.5) and a network path.
///   The first reading leaves Join pending, and the confirmed action is disabled while offline.
/// - Declining stops the ring on this Mac whatever the room and the network say, and sends `m.call.reject` only where it
///   can, so it is offered whenever the account can send.
///
/// ```swift
/// let response = RingResponse(answering: facts?.answering, standing: RingStanding(sending: .maySend, connection: .offline))
/// response.answer    // .disabled(.offline)
/// response.decline   // .enabled
/// ```
nonisolated package struct RingResponse: Sendable, Equatable {
    /// Answer: the mirror's Join, the header's Join pill, Window › Answer Call.
    package let answer: RingButton
    /// Decline: the mirror's Not Now, Window › Decline Call.
    package let decline: RingButton
    /// The invitation offers camera video alongside the microphone-only answer.
    package let video: Bool

    /// What a ring offers where the room's answering fact reads `answering` (nil before its first read) and the account
    /// stands as `standing`.
    package init(answering: Bool?, standing: RingStanding, video: Bool = false) {
        self.video = video
        guard case .maySend = standing.sending else {
            answer = .absent
            decline = .absent
            return
        }
        decline = .enabled
        switch RingAnswerRead(answering) {
        case .pending:
            answer = .pending
        case .denied:
            answer = .absent
        case .allowed:
            answer = standing.connection == .offline ? .disabled(.offline) : .enabled
        }
    }

    /// Only video invitations can offer a camera answer, with the same permissions as audio.
    package func button(for control: CallControl) -> RingButton {
        switch control {
        case .answer: answer
        case .decline: decline
        case .camera: video ? answer : .absent
        case .microphone, .screenShare, .more, .hangUp, .close, .callBack: .absent
        }
    }

    /// Whether the ring offers neither button: no ring mirror shows for it.
    package var offersNothing: Bool {
        answer == .absent && decline == .absent
    }
}
