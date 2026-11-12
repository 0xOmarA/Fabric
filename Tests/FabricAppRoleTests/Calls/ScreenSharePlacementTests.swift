import FabricAppRole
import FabricCore
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Synchronization
import Testing

/// Placing a call by sharing a screen (CR-W14-17 (1), A105) through the placement `AccountCalls.startScreenShare(_:in:)`
/// uses, over the production session registry with an engine that records the plans it prepares and a sender that
/// records every call event: nothing asks for screen-recording access, and no real picker or capture is involved.
@MainActor
@Suite struct ScreenSharePlacementTests {
    /// The room of every call.
    private static let room = Self.roomID()
    /// The room's other member.
    private static let peer = CallPeer.user(Self.user("@bob:fabric.test"))
    /// The picked window.
    private static let window = ScreenShareSelection(contentID: "window-42")

    /// A picked screen places a video call whose capture is the screen with the microphone, and whose invite
    /// describes one `m.screenshare` stream of its own ID with both tracks sending.
    @Test func pickedScreenPlacesACallWithOneScreenShareStream() async throws {
        // Arrange
        let parts = Parts()
        parts.screens.pick(Self.window)

        // Act
        let outcome = await parts.placement.share(Self.window, with: Self.peer, in: Self.room)
        await parts.registry.deliver(.gatheringComplete, from: MediaSessionID(1))

        // Assert
        guard case .placed(let call) = outcome else {
            Issue.record("the call was not placed: \(outcome)")
            return
        }
        #expect(call.room == Self.room)
        #expect(parts.engine.plans == [CapturePlan(audio: .microphone, video: .screen(Self.window))])
        let invites = parts.sender.signals.compactMap { signal -> [DescribedStream]? in
            guard case .invite(_, _, .user(let invitee), let streams) = signal.kind, invitee == Self.user("@bob:fabric.test") else {
                return nil
            }
            return streams
        }
        #expect(
            invites == [[DescribedStream(id: LocalStream.screenShareID, purpose: .screenShare, audio: .unmuted, video: .unmuted)]])
    }

    /// A selection the picked content does not hold (a cancelled or stale picker result) is refused as no screen:
    /// nothing is prepared and nothing is sent.
    @Test func unknownSelectionIsRefusedBeforeAnythingIsPreparedOrSent() async {
        // Arrange
        let parts = Parts()
        parts.screens.pick(ScreenShareSelection(contentID: "another-window"))

        // Act
        let outcome = await parts.placement.share(Self.window, with: Self.peer, in: Self.room)

        // Assert
        #expect(outcome == .captureFailed(.noDevice(.screen)))
        #expect(parts.engine.plans.isEmpty)
        #expect(parts.sender.signals.isEmpty)
    }

    /// A room that is not one to one places nothing.
    @Test func roomThatIsNotOneToOnePlacesNothing() async {
        // Arrange
        let parts = Parts()
        parts.screens.pick(Self.window)

        // Act
        let outcome = await parts.placement.share(Self.window, with: .notOneToOne, in: Self.room)

        // Assert
        #expect(outcome == .notOneToOne)
        #expect(parts.engine.plans.isEmpty)
    }

    /// A capture ScreenCaptureKit refuses ends the call before its invite: the failure itself is the outcome, so the
    /// window shows the System Settings alert for the user-declined error only, and nothing is sent, not even a hangup.
    @Test(arguments: [CallMediaFailure.permissionDenied(.screen), .deviceUnavailable(.screen)])
    func refusedCaptureIsTheOutcomeAndSendsNothing(_ failure: CallMediaFailure) async {
        // Arrange
        let parts = Parts()
        parts.screens.pick(Self.window)
        parts.engine.failPrepare(failure)

        // Act
        let outcome = await parts.placement.share(Self.window, with: Self.peer, in: Self.room)

        // Assert
        #expect(outcome == .captureFailed(failure))
        #expect(parts.sender.signals.isEmpty)
        #expect(await parts.registry.sessions().isEmpty)
    }

    /// Content picked again in the picker is shared in the call placed by sharing: the engine is asked to share
    /// that selection in the call's media session, with no new call prepared.
    @Test func contentPickedAgainIsSharedInTheCallPlacedBySharing() async {
        // Arrange
        let parts = Parts()
        parts.screens.pick(Self.window)
        let other = ScreenShareSelection(contentID: "window-43")
        parts.screens.pick(other)
        _ = await parts.placement.share(Self.window, with: Self.peer, in: Self.room)
        await parts.registry.deliver(.gatheringComplete, from: MediaSessionID(1))

        // Act
        let outcome = await parts.placement.shareAgain(other, in: Self.room)

        // Assert
        #expect(outcome == .sharing)
        #expect(parts.engine.shares == [ScreenShare(session: MediaSessionID(1), selection: other)])
        #expect(parts.engine.plans.count == 1)
    }

    /// Content no longer picked (a cancelled or stale picker result) is refused as no screen without asking the
    /// engine, so a stopped share is never unmuted onto nothing.
    @Test func contentNoLongerPickedIsRefusedWithoutAskingTheEngine() async {
        // Arrange
        let parts = Parts()
        parts.screens.pick(Self.window)
        _ = await parts.placement.share(Self.window, with: Self.peer, in: Self.room)
        await parts.registry.deliver(.gatheringComplete, from: MediaSessionID(1))

        // Act
        let outcome = await parts.placement.shareAgain(ScreenShareSelection(contentID: "closed-window"), in: Self.room)

        // Assert
        #expect(outcome == .refused(.noDevice(.screen)))
        #expect(parts.engine.shares.isEmpty)
    }

    /// `text` as a user ID; a literal that does not parse is a broken test.
    private static func user(_ text: String) -> UserId {
        guard let id = try? UserId(text) else {
            preconditionFailure("test user IDs are valid: \(text)")
        }
        return id
    }

    /// The test room's ID.
    private static func roomID() -> RoomId {
        guard let id = try? RoomId("!share:fabric.test") else {
            preconditionFailure("the test room ID is valid")
        }
        return id
    }
}

/// A registry over a recording engine and sender, and the placement over it.
@MainActor
private struct Parts {
    /// The engine.
    let engine = PlanEngine()
    /// The sender.
    let sender = SignalLog()
    /// The picked screens.
    let screens = PickedScreens()
    /// The registry.
    let registry: CallSessionRegistry
    /// The placement under test.
    let placement: ScreenSharePlacement

    /// Fresh parts for the account's user.
    init() {
        guard let me = try? UserId("@me:fabric.test") else {
            preconditionFailure("the account's user ID is valid")
        }
        registry = CallSessionRegistry(ownUser: me, engine: engine, sender: sender, iceServers: NoServers(), time: ManualTimeSource().timeSource)
        placement = ScreenSharePlacement(registry: registry, screens: screens)
    }
}

/// An engine that records the capture plans it prepares, answers every operation at once and can refuse a capture.
private final class PlanEngine: CallMediaEngine {
    /// Plans and the failure to report.
    private let state = Mutex(PlanEngineState())

    /// The plans prepared, in order.
    var plans: [CapturePlan] {
        state.withLock { $0.plans }
    }

    /// The screens shared again, in order.
    var shares: [ScreenShare] {
        state.withLock { $0.shares }
    }

    /// Makes every `prepare` fail with `failure`.
    func failPrepare(_ failure: CallMediaFailure) {
        state.withLock { $0.failure = failure }
    }

    /// Records the plan, or fails.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        try state.withLock { state throws(CallMediaFailure) in
            if let failure = state.failure {
                throw failure
            }
            state.plans.append(request.capture)
            return MediaSessionID(UInt64(state.plans.count))
        }
    }

    /// An offer with audio and video.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        SignallingPayload(SessionDescription(type: .offer, sdp: Self.sdp))
    }

    /// An answer with audio and video.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        SignallingPayload(SessionDescription(type: .answer, sdp: Self.sdp))
    }

    /// Accepts any answer.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {}

    /// Ignores candidates.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {}

    /// Ignores holds: these calls are never renegotiated.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {}

    /// Adds nothing: these calls are never renegotiated.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {}

    /// Removes nothing.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {}

    /// Rolls nothing back.
    func rollback(_ session: MediaSessionID) async {}

    /// Ignores mutes.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {}
    /// Sends no tone.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {}

    /// Ignores descriptions.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}

    /// Records the screen shared again.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {
        state.withLock { $0.shares.append(ScreenShare(session: session, selection: selection)) }
    }

    /// A finished stream: the test delivers events through the registry.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let events = TrackedStream<CallMediaEvent>.makeStream()
        events.continuation.finish()
        return events.stream
    }

    /// Nothing to release.
    func end(_ session: MediaSessionID) async {}

    /// A description with an audio and a sending video section.
    private static let sdp =
        "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
        + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:1\r\na=sendrecv\r\n"
}

/// What the plan engine holds.
private struct PlanEngineState: Sendable {
    /// Plans prepared, in order.
    var plans: [CapturePlan] = []
    /// The failure every `prepare` reports.
    var failure: CallMediaFailure?
    /// Screens shared again, in order.
    var shares: [ScreenShare] = []
}

/// One screen shared again: the media session and the selection.
private struct ScreenShare: Sendable, Equatable {
    /// The media session.
    let session: MediaSessionID
    /// The content shared.
    let selection: ScreenShareSelection
}

/// A sender that records every call event and reports nothing.
private final class SignalLog: CallSignalSender {
    /// The signals, in order.
    private let recorded = Mutex<[OutgoingCallSignal]>([])

    /// The signals submitted, in order.
    var signals: [OutgoingCallSignal] {
        recorded.withLock { $0 }
    }

    /// Records the signal.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        recorded.withLock { $0.append(signal) }
    }

    /// Nothing is cancelled.
    func cancelPending(_ call: CallKey) async {}
}

/// No ICE servers.
private struct NoServers: IceServerSource {
    /// None.
    func iceServers() async -> [IceServer] {
        []
    }
}
