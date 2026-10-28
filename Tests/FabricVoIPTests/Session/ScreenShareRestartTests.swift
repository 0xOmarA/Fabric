import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Stop Sharing and the restart from the picker in a call placed by sharing (CR-W14-17 (1), A105): both change
/// `video_muted` and the track's source and never the SDP, a capture that stops on its own is Stop Sharing, and a
/// restart the capture refuses leaves the screen muted and sends nothing.
@Suite struct ScreenShareRestartTests {
    /// The room of every test.
    private let room = TestIDs.room("restart")
    /// The window the call was placed with.
    private static let firstWindow = ScreenShareSelection(contentID: "window-1")
    /// The window picked again.
    private static let secondWindow = ScreenShareSelection(contentID: "window-2")
    /// A call placed by sharing.
    private static let share = CapturePlan(audio: .microphone, video: .screen(firstWindow))
    /// A camera call's capture.
    private static let camera = CapturePlan(audio: .microphone, video: .camera(.systemDefault))
    /// The media session of the first call.
    private static let media = MediaSessionID(1)

    /// A screen capture that stops on its own (the system's menu bar item, a closed window) is Stop Sharing: the
    /// track is muted and one `m.call.sdp_stream_metadata_changed` says `video_muted`, and the call stays connected.
    @Test func captureStoppedOnItsOwnMutesTheShareAndKeepsTheCall() async throws {
        // Arrange
        let harness = SessionHarness()
        try await connectedCall(harness, capture: Self.share)
        let before = harness.sender.types

        // Act
        await harness.registry.deliver(.screenShareStopped, from: Self.media)
        let phase = await harness.phase(in: room)

        // Assert
        #expect(harness.sender.types == before + ["m.call.sdp_stream_metadata_changed"])
        #expect(Self.streams(of: harness.sender.last("m.call.sdp_stream_metadata_changed")) == [Self.shared(.muted)])
        #expect(harness.engine.operations.last == .setMute(Self.media, .screen, .muted))
        guard case .connected(let party, _) = phase else {
            Issue.record("expected a connected call, got \(String(describing: phase))")
            return
        }
        #expect(party.mute.screen == .muted)
    }

    /// A stop reported for a call that shares no screen changes nothing and sends nothing.
    @Test func captureStopOfACallSharingNoScreenChangesNothing() async throws {
        // Arrange
        let harness = SessionHarness()
        try await connectedCall(harness, capture: Self.camera)
        let before = harness.sender.types
        let operations = harness.engine.operations

        // Act
        await harness.registry.deliver(.screenShareStopped, from: Self.media)

        // Assert
        #expect(harness.sender.types == before)
        #expect(harness.engine.operations == operations)
    }

    /// The restart from the picker after Stop Sharing shares the newly picked window in the same session and sends
    /// `video_muted` false in one metadata change: no negotiation, and the screen is never unmuted through a mute.
    @Test func restartFromThePickerSharesTheNewWindowWithoutRenegotiating() async throws {
        // Arrange
        let harness = SessionHarness()
        try await connectedCall(harness, capture: Self.share)
        await harness.registry.setMute(.screen, .muted, in: room)
        let before = harness.sender.types

        // Act
        let outcome = await harness.registry.shareScreen(Self.secondWindow, in: room)

        // Assert
        #expect(outcome == .sharing)
        #expect(harness.engine.operations.last == .shareScreen(Self.media, Self.secondWindow))
        #expect(!harness.engine.operations.contains(.setMute(Self.media, .screen, .unmuted)))
        #expect(harness.sender.types == before + ["m.call.sdp_stream_metadata_changed"])
        #expect(Self.streams(of: harness.sender.last("m.call.sdp_stream_metadata_changed")) == [Self.shared(.unmuted)])
    }

    /// A restart the capture refuses is the outcome, the user-declined error included, so the window can show the
    /// System Settings alert for that one: the screen stays muted and nothing is sent.
    @Test(arguments: [CallMediaFailure.permissionDenied(.screen), .deviceUnavailable(.screen)])
    func refusedRestartLeavesTheScreenMutedAndSendsNothing(_ failure: CallMediaFailure) async throws {
        // Arrange
        let harness = SessionHarness()
        try await connectedCall(harness, capture: Self.share)
        await harness.registry.setMute(.screen, .muted, in: room)
        let before = harness.sender.types
        harness.engine.failNext(failure)

        // Act
        let outcome = await harness.registry.shareScreen(Self.secondWindow, in: room)
        let phase = await harness.phase(in: room)

        // Assert
        #expect(outcome == .refused(failure))
        #expect(harness.sender.types == before)
        guard case .connected(let party, _) = phase else {
            Issue.record("expected a connected call, got \(String(describing: phase))")
            return
        }
        #expect(party.mute.screen == .muted)
    }

    /// Unmuting the screen without the picker is ignored: the engine is not asked and the peer is told nothing.
    @Test func screenUnmuteWithoutThePickerIsIgnored() async throws {
        // Arrange
        let harness = SessionHarness()
        try await connectedCall(harness, capture: Self.share)
        await harness.registry.setMute(.screen, .muted, in: room)
        let before = harness.sender.types
        let operations = harness.engine.operations

        // Act
        await harness.registry.setMute(.screen, .unmuted, in: room)

        // Assert
        #expect(harness.sender.types == before)
        #expect(harness.engine.operations == operations)
    }

    /// Stop Sharing and a restart from the picker while the call rings leave the invite's description true, so
    /// nothing is sent again once the answer is selected; the engine shared the new window in the ringing call.
    @Test func stopAndRestartWhileRingingSendNothingAfterTheAnswer() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: Self.share)
        await harness.advance(.milliseconds(200))
        await harness.registry.setMute(.screen, .muted, in: room)

        // Act
        let outcome = await harness.registry.shareScreen(Self.secondWindow, in: room)
        await harness.remote("m.call.answer", Self.answer(call.call.rawValue), in: room)

        // Assert
        #expect(outcome == .sharing)
        #expect(harness.engine.operations.contains(.shareScreen(Self.media, Self.secondWindow)))
        #expect(harness.sender.types == ["m.call.invite", "m.call.select_answer"])
    }

    /// A camera call has no screen stream to share into: the engine is not asked (sharing during such a call is a
    /// negotiation of its own, A121).
    @Test func cameraCallHasNoScreenStreamToShareInto() async throws {
        // Arrange
        let harness = SessionHarness()
        try await connectedCall(harness, capture: Self.camera)
        let before = harness.sender.types

        // Act
        let outcome = await harness.registry.shareScreen(Self.secondWindow, in: room)

        // Assert
        #expect(outcome == .noScreenStream)
        #expect(!harness.engine.operations.contains(.shareScreen(Self.media, Self.secondWindow)))
        #expect(harness.sender.types == before)
    }

    // MARK: - Helpers

    /// Places a call with `capture`, has Bob answer without metadata and connects it.
    private func connectedCall(_ harness: SessionHarness, capture: CapturePlan) async throws {
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: capture)
        await harness.advance(.milliseconds(200))
        await harness.remote("m.call.answer", Self.answer(call.call.rawValue), in: room)
        await harness.registry.deliver(.connection(.connected), from: Self.media)
    }

    /// The share's stream with the microphone sending and the screen in `video`.
    private static func shared(_ video: MuteState) -> DescribedStream {
        DescribedStream(id: LocalStream.screenShareID, purpose: .screenShare, audio: .unmuted, video: video)
    }

    /// The streams an outgoing signal describes.
    private static func streams(of submission: Submission) -> [DescribedStream] {
        switch submission.signal.kind {
        case .invite(_, _, _, let streams), .answer(_, let streams), .negotiate(_, _, let streams), .streamMetadataChanged(let streams):
            streams
        case .candidates, .selectAnswer, .reject, .hangup:
            []
        }
    }

    /// Bob's `m.call.answer` of `call`, version `"1"`, without metadata.
    private static func answer(_ call: String) -> JSONValue {
        [
            "call_id": .string(call), "party_id": "BOBONE", "version": "1",
            "answer": ["type": "answer", "sdp": .string(CallContent.sdp(video: true))],
        ]
    }
}
