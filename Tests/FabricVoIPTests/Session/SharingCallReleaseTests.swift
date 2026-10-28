import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Calls placed by sharing, one after another, each give back everything once hung up (CR-W14-36; the count clause of
/// the suspended `CallSetupBudgetTests`, "after each hang-up the registry returns to quiescent"): the registry holds no
/// session, no media, no pending share and no wake-up, and the engine holds no live media session.
@Suite struct SharingCallReleaseTests {
    /// The room of every call.
    private let room = TestIDs.room("release")
    /// Calls placed in a row.
    private static let calls = 20
    /// The window each call is placed with.
    private static let firstWindow = ScreenShareSelection(contentID: "window-1")
    /// The window each restart picks.
    private static let secondWindow = ScreenShareSelection(contentID: "window-2")
    /// A call placed by sharing.
    private static let share = CapturePlan(audio: .microphone, video: .screen(firstWindow))

    /// Twenty calls placed by sharing, each answered with a described camera stream, redescribed by the peer, stopped
    /// by the system, shared again from the picker and hung up: after each hang-up the registry is quiescent and the
    /// engine holds nothing, and the twenty calls sent exactly twenty invites and twenty hangups.
    @Test func everyHungUpSharingCallLeavesTheRegistryQuiescent() async throws {
        // Arrange
        let harness = SessionHarness()
        var afterEachHangUp: [RegistryActivity] = []
        var liveAfterEachHangUp: [Int] = []
        var shareOutcomes: [ScreenShareOutcome] = []

        // Act
        for index in 1...Self.calls {
            let media = MediaSessionID(UInt64(index))
            let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: Self.share)
            await harness.advance(.milliseconds(200))
            await harness.remote("m.call.answer", Self.answer(call.call.rawValue), in: room)
            await harness.registry.deliver(.connection(.connected), from: media)
            await harness.remote("m.call.sdp_stream_metadata_changed", Self.cameraOff(call.call.rawValue), in: room)
            await harness.registry.deliver(.screenShareStopped, from: media)
            shareOutcomes.append(await harness.registry.shareScreen(Self.secondWindow, in: room))
            await harness.registry.hangUp(in: room)
            afterEachHangUp.append(await harness.registry.activity())
            liveAfterEachHangUp.append(harness.engine.live.count)
        }

        // Assert
        #expect(afterEachHangUp == Array(repeating: .quiescent, count: Self.calls))
        #expect(liveAfterEachHangUp == Array(repeating: 0, count: Self.calls))
        #expect(shareOutcomes == Array(repeating: .sharing, count: Self.calls))
        #expect(harness.engine.finishedStreams.count == Self.calls)
        #expect(harness.sender.types.filter { $0 == "m.call.invite" }.count == Self.calls)
        #expect(harness.sender.types.filter { $0 == "m.call.hangup" }.count == Self.calls)
    }

    // MARK: - Helpers

    /// Bob's `m.call.answer` of `call`, describing one `m.usermedia` stream.
    private static func answer(_ call: String) -> JSONValue {
        [
            "call_id": .string(call), "party_id": "BOBONE", "version": "1",
            "answer": ["type": "answer", "sdp": .string(CallContent.sdp(video: true))],
            "sdp_stream_metadata": ["bob-camera": ["purpose": "m.usermedia"]],
        ]
    }

    /// Bob's `m.call.sdp_stream_metadata_changed` of `call`: his camera turned off.
    private static func cameraOff(_ call: String) -> JSONValue {
        [
            "call_id": .string(call), "party_id": "BOBONE", "version": "1",
            "sdp_stream_metadata": ["bob-camera": ["purpose": "m.usermedia", "video_muted": true]],
        ]
    }
}
