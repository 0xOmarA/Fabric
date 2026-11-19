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
    /// Any other call event of the session's room, with how old it was when the session received it (an expired
    /// negotiation is ignored).
    case remote(CallSignal, SignalArrival)
    /// A member left or was banned from the room.
    case memberLeft(UserId)
    /// An engine operation finished.
    case engine(EngineResult)
    /// The engine reported an event of a media session.
    case media(MediaSessionID, CallMediaEvent)
    /// Share this screen again in a call placed by sharing (the restart from the picker); the registry learns how
    /// it went under the ticket.
    case shareScreen(ScreenShareSelection, ShareTicket)
    /// A change that renegotiates the call (hold, resume, camera, sharing); its outcome goes to the ticket's waiter.
    case change(CallMediaChange, ChangeTicket)
    /// A signalling send progressed.
    case signalling(SignalTicket, CallSignalProgress)
    /// The network epoch changed (PN's system events through the coordinator).
    case networkChanged
    /// The Mac slept this long since the registry last looked (the continuous clock moved and the suspending one did not).
    case slept(Duration)
    /// The clock reached a deadline; the machine checks every one.
    case timersDue
    /// The room's power levels now allow, or refuse, this user `m.call.negotiate`, which every ICE restart sends.
    case negotiationPower(NegotiationPower)
}

/// Whether the room's power levels let this user send `m.call.negotiate` (as the account's calls read them).
package enum NegotiationPower: Sendable, Equatable {
    /// Allowed, or not read yet: a restart is sent, and a refusal by the server ends the call then.
    case allowed
    /// Refused: a restart the server would refuse is not sent.
    case refused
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
    /// Sends one keypad tone as DTMF in a connected call's audio (spec "DTMF"); ignored in every other phase and
    /// while the engine reports that the audio cannot carry tones.
    case sendTone(DialTone)
    /// The system's ring of this presented invite ended (the notification ledger ended it at its deadline): the invite
    /// stops being presented and ends as expired, sending nothing (spec "Ignore the call"); ignored in every other phase.
    case stopRinging
}

/// A change of a connected call that renegotiates it through `m.call.negotiate` (CR-W14-17 (1) to (3), decision 4).
///
/// The user actions that need no answer from the peer are `CallUserAction`s; these wait for the peer's answer, so
/// each reaches the session with a ticket and its outcome (`MediaChangeOutcome`) goes back to the caller of
/// `CallSessionRegistry.change(_:in:)` once the negotiation completes, fails or the call ends.
package enum CallMediaChange: Sendable, Equatable {
    /// Hold Call: every sender's track is replaced by none at once and the call is renegotiated send-only.
    case hold
    /// Resume Call: the tracks come back at their earlier mute state and the call is renegotiated.
    case resume
    /// Turn On Camera: the camera joins a voice call's stream, or a call placed by sharing gains an `m.usermedia`
    /// stream with the camera (the microphone stays in its `m.screenshare` stream).
    case turnOnCamera(CameraSource)
    /// Share My Screen during a call not placed by sharing: a second, video-only `m.screenshare` stream.
    case startSharing(ScreenShareSelection)
    /// Stop Sharing: the screen stops and is described `video_muted` at once, then its stream is removed through
    /// `m.call.negotiate`; in a call placed by sharing it is the mute alone, as before.
    case stopSharing
}

/// What became of a `CallMediaChange`.
package enum MediaChangeOutcome: Sendable, Equatable {
    /// The peer answered and the change holds.
    case changed
    /// The call does not offer the change now: no connected call, a version 0 peer, a peer without
    /// `sdp_stream_metadata` where one is needed, another negotiation running, or nothing to change.
    case unavailable
    /// The change was undone; the window states the failure ("Couldn't put the call on hold", "Couldn't resume the call").
    case failed(MediaChangeFailure)
}

/// Why a change was undone.
package enum MediaChangeFailure: Sendable, Equatable {
    /// The capture of the camera or screen did not start; nothing was sent.
    case capture(CallMediaFailure)
    /// The negotiation failed: no answer within its lifetime, an engine refusal, or the peer's offer won a
    /// collision. A failed hold restores the tracks, a failed resume leaves the call held, a failed camera or share
    /// stops its track. (A failed removal is no failure: the stream stays muted and sharing stopped.)
    case negotiationFailed
    /// The call ended first.
    case callEnded
}

/// The camera a Turn On Camera adds.
package enum CameraSource: Sendable, Hashable {
    /// A camera device.
    case camera(CameraChoice)
    /// Generated frames standing in for it (tests).
    case synthetic(SyntheticPattern)
}

/// How old a received call event was, as the session reads it.
struct SignalArrival: Sendable, Equatable {
    /// The server's age at receipt.
    let age: Knowledge<EventAge>
    /// The time since receipt before the session saw it (the wait for its key).
    let sinceReceipt: Duration

    /// An event delivered as it was received, of unknown age.
    static let unknownAge = SignalArrival(age: .unknown(.notReportedByServer), sinceReceipt: .zero)

    /// Whether an event with `lifetime` had expired: its known age plus the wait reached the lifetime. An unknown
    /// age is never read as expired, as for invites.
    func expired(lifetime: Duration) -> Bool {
        guard case .known(let known) = age else {
            return false
        }
        return known.duration + max(sinceReceipt, .zero) >= lifetime
    }

    /// Whether the server says the event was sent before `instant`, seen at `now`: its known age plus the wait is longer
    /// than the time since `instant`. An unknown age says nothing.
    func sent(before instant: ClockReading, now: ClockReading) -> Bool {
        guard case .known(let known) = age else {
            return false
        }
        return known.duration + max(sinceReceipt, .zero) > instant.duration(to: now)
    }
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
    /// `addVideo` started the capture of the track it added to this stream.
    case videoAdded(MediaSessionID, MediaStreamID)
    /// `addVideo` failed; nothing was added, so the call goes on as before.
    case videoRefused(MediaSessionID, CallMediaFailure)
    /// An operation failed.
    case failed(CallMediaFailure)
}

/// What a session asks the registry to do, in order.
enum CallSessionEffect: Sendable, Equatable {
    /// Fetch ICE servers and prepare a media session with this capture.
    case prepare(CapturePlan)
    /// Create a local offer.
    case makeOffer(MediaSessionID, IceRestart)
    /// Hand the session the homeserver's current STUN and TURN servers (fetched first when the cached ones are past half
    /// their life), before a restart gathers again.
    case refreshIceServers(MediaSessionID)
    /// Replace every sender's track by none and turn the call send-only, or restore them (hold, resume).
    case setHold(MediaSessionID, HoldChange)
    /// Start the capture of a video track and add it to a stream.
    case addVideo(MediaSessionID, AddedVideo)
    /// Stop an added video track's capture and remove its sender.
    case removeVideo(MediaSessionID, MediaStreamID)
    /// Roll back an unanswered local offer.
    case rollback(MediaSessionID)
    /// Apply a remote offer and create the answer.
    case answer(MediaSessionID, SignallingPayload<SessionDescription>)
    /// Apply a remote answer.
    case accept(MediaSessionID, SignallingPayload<SessionDescription>)
    /// Add remote candidates.
    case addRemote(MediaSessionID, SignallingPayload<[IceCandidate]>)
    /// Mute or unmute a local track.
    case setMute(MediaSessionID, LocalTrackKind, MuteState)
    /// Send one keypad tone as DTMF.
    case sendTone(MediaSessionID, DialTone)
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
    /// Hand a change's outcome to its waiter.
    case report(ChangeTicket, MediaChangeOutcome)
}

/// The handle of one signalling send within a session.
package struct SignalTicket: Sendable, Hashable, PublicLogValue {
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

/// The handle of one `CallSessionRegistry.change(_:in:)` call, under which its outcome reaches it.
struct ChangeTicket: Sendable, Hashable {
    /// The registry-wide number.
    let value: UInt64

    /// The next ticket, wrapping rather than trapping.
    var next: ChangeTicket { ChangeTicket(value: value &+ 1) }
}

/// Effects collected during one transition.
struct EffectList {
    /// The effects in order.
    private(set) var effects: [CallSessionEffect] = []

    /// Appends one effect.
    mutating func append(_ effect: CallSessionEffect) {
        effects.append(effect)
    }

    /// Puts one effect before every effect of this input, so it runs before anything this input produced.
    mutating func prepend(_ effect: CallSessionEffect) {
        effects.insert(effect, at: 0)
    }
}
