package import FabricCore
package import FabricProtocol

/// What drives a session machine: the user, the room's call events, the media engine and the signalling sends,
/// and time.
///
/// The registry turns each into one input; the machine answers with effects and never awaits anything itself,
/// so every transition of ES 1.6.4's table is a synchronous, testable function of the phase.
enum CallSessionInput: Sendable {
    /// A user action.
    case user(CallUserAction)
    /// An invite for the room received while the session exists (glare, ES 1.6.4).
    case invite(ReceivedInvite)
    /// Any other call event of the session's room.
    case remote(CallSignal)
    /// A member left or was banned from the room.
    case memberLeft(UserId)
    /// An engine operation finished.
    case engine(EngineResult)
    /// The engine reported an event of a media session.
    case media(MediaSessionID, CallMediaEvent)
    /// Share this screen again in a call placed by sharing (the restart from the picker); the registry learns how
    /// it went under the ticket.
    case shareScreen(ScreenShareSelection, ShareTicket)
    /// A signalling send progressed.
    case signalling(SignalTicket, CallSignalProgress)
    /// The network epoch changed (PN's system events through the coordinator).
    case networkChanged
    /// The clock reached a deadline; the machine checks every one.
    case timersDue
}

/// What the user does with a session.
package enum CallUserAction: Sendable, Equatable {
    /// Answers an incoming invite with this capture.
    case answer(CapturePlan)
    /// Declines an incoming invite.
    case decline
    /// Ends the call.
    case hangUp
    /// Mutes or unmutes a track. The screen of a call placed by sharing is only muted this way (Stop Sharing);
    /// sharing starts again through `CallSessionRegistry.shareScreen(_:in:)`, which reports whether the capture
    /// started, so unmuting it here is ignored.
    case setMute(LocalTrackKind, MuteState)
}

/// An invite as the registry hands it to sessions: the decoded signal and when its lifetime ends here.
struct ReceivedInvite: Sendable, Equatable {
    /// The call.
    let call: CallID
    /// The caller and party.
    let caller: CallParty
    /// The invite's content.
    let invite: InviteSignal
    /// The protocol generation of its `version`.
    let level: CallProtocolLevel
    /// When its lifetime ends on the call clock.
    let expires: ClockReading

    /// The invite as a session presents it.
    var incoming: IncomingInvite {
        IncomingInvite(
            caller: caller, media: invite.media, offer: invite.offer, level: level, expires: expires, streams: invite.streams,
            buffered: [])
    }
}

/// The result of one engine operation.
enum EngineResult: Sendable, Equatable {
    /// `prepare` created this media session.
    case prepared(MediaSessionID)
    /// `makeOffer` created and applied this offer.
    case offerMade(MediaSessionID, SignallingPayload<SessionDescription>)
    /// `answer` applied the remote offer and returned this answer.
    case answerMade(MediaSessionID, SignallingPayload<SessionDescription>)
    /// `accept` applied the remote answer.
    case accepted(MediaSessionID)
    /// `shareScreen` started the capture of the picked screen in this media session, whose track sends it again.
    case screenShared(MediaSessionID)
    /// An operation failed.
    case failed(CallMediaFailure)
}

/// What a session asks the registry to do, in order.
enum CallSessionEffect: Sendable, Equatable {
    /// Fetch ICE servers and prepare a media session with this capture.
    case prepare(CapturePlan)
    /// Create a local offer.
    case makeOffer(MediaSessionID, IceRestart)
    /// Apply a remote offer and create the answer.
    case answer(MediaSessionID, SignallingPayload<SessionDescription>)
    /// Apply a remote answer.
    case accept(MediaSessionID, SignallingPayload<SessionDescription>)
    /// Add remote candidates.
    case addRemote(MediaSessionID, SignallingPayload<[IceCandidate]>)
    /// Mute or unmute a local track.
    case setMute(MediaSessionID, LocalTrackKind, MuteState)
    /// Hand the peer's stream description to the engine, before the description it came with is applied.
    case describeRemote(MediaSessionID, RemoteStreamDescription)
    /// Share a picked screen again in a call placed by sharing; its outcome goes to the ticket's waiter.
    case shareScreen(MediaSessionID, ScreenShareSelection, ShareTicket)
    /// Release a media session: peer connection, capture and power activity.
    case endMedia(MediaSessionID)
    /// Submit a signalling event; progress comes back under the ticket.
    case send(SignalTicket, OutgoingCallSignal)
    /// Cancel the call's pending signalling intents.
    case cancelSignalling(CallKey)
}

/// The handle of one signalling send within a session.
package struct SignalTicket: Sendable, Hashable, CustomStringConvertible {
    /// The session-local number.
    package let value: UInt64

    /// A ticket.
    package init(_ value: UInt64) {
        self.value = value
    }

    /// The next ticket, wrapping rather than trapping.
    var next: SignalTicket { SignalTicket(value &+ 1) }

    /// `signal#<n>`.
    package var description: String { "signal#\(value)" }
}

/// The handle of one `CallSessionRegistry.shareScreen(_:in:)` call, under which the engine's answer reaches it.
struct ShareTicket: Sendable, Hashable {
    /// The registry-wide number.
    let value: UInt64

    /// The next ticket, wrapping rather than trapping.
    var next: ShareTicket { ShareTicket(value: value &+ 1) }
}

/// Effects collected during one transition.
struct EffectList {
    /// The effects in order.
    private(set) var effects: [CallSessionEffect] = []

    /// Appends one effect.
    mutating func append(_ effect: CallSessionEffect) {
        effects.append(effect)
    }
}
