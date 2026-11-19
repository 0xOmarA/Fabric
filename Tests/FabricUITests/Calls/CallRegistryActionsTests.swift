import FabricCore
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// The call window's hold, camera and sharing presses against the real session registry (DESIGN.md 3.25.6, 3.25.8,
/// 3.25.9; CR-W14-17): `RegistryCallActions` asks the registry for the change, the engine is told what the change
/// takes, and the window's facts (`CallMediaFacts`) read the result back from the registry's own snapshots.
@MainActor
@Suite struct CallRegistryActionsTests {
    /// The screen every share picks.
    nonisolated private static let screen = ScreenShareSelection(contentID: "display-1")

    /// Hold Call renegotiates a hold: the engine holds the call's tracks at once and the session renegotiates for the
    /// hold, which the window reads as held here.
    @Test func holdCallAsksTheRegistryForAHold() async throws {
        // Arrange
        let call = try await RegistryCall.connected(in: CallIDs.room("hold"))
        let actions = RegistryCallActions(registry: call.registry, devices: CallDeviceChoice())
        let room = call.room

        // Act
        let (holding, press) = await call.observe({ _ = await actions.setHold(true, in: room) }) { RegistryCall.purpose(of: $0) == .hold }
        await call.registry.hangUp(in: room)
        await press.value

        // Assert
        #expect(holding.flatMap(RegistryCall.purpose) == .hold)
        #expect(call.engine.operations == [.setHold(.hold)])
        #expect(holding.map { CallMediaFacts($0.phase).hold } == .local)
    }

    /// Turn On Camera adds the camera the user chose to the voice call's own stream through a renegotiation; the window
    /// reads a camera track from then on.
    @Test func turnOnCameraAddsTheChosenCamera() async throws {
        // Arrange
        let call = try await RegistryCall.connected(in: CallIDs.room("camera"))
        let devices = CallDeviceChoice(camera: .pinned(uniqueID: "camera-7"))
        let actions = RegistryCallActions(registry: call.registry, devices: devices)
        let room = call.room

        // Act
        let (adding, press) = await call.observe({ _ = await actions.turnOnCamera(in: room) }) { RegistryCall.purpose(of: $0) == .addVideo(.cameraInCallStream) }
        await call.registry.hangUp(in: room)
        await press.value

        // Assert
        #expect(adding.flatMap(RegistryCall.purpose) == .addVideo(.cameraInCallStream))
        #expect(call.engine.operations == [.addVideo(AddedVideo(stream: LocalStream.userMediaID, source: .camera(.camera(.pinned(uniqueID: "camera-7")))))])
        #expect(adding.map { CallMediaFacts($0.phase).cameraTrack } == true)
    }

    /// Stop Sharing in a call placed by sharing, while it still rings: the screen is muted on this Mac at once and the
    /// call goes on with the microphone, so the window reads no share and a call still placed by sharing.
    @Test func stopSharingMutesTheScreenOfACallPlacedBySharing() async throws {
        // Arrange
        let call = try await RegistryCall.placed(
            in: CallIDs.room("placed-by-sharing"), media: .video, capture: CapturePlan(audio: .microphone, video: .screen(Self.screen)))
        let actions = RegistryCallActions(registry: call.registry, devices: CallDeviceChoice())
        let before = await call.snapshot().map { CallMediaFacts($0.phase) }

        // Act
        _ = await actions.setSharing(false, in: call.room)
        let after = await call.snapshot()
        await call.registry.hangUp(in: call.room)

        // Assert
        #expect(before?.placedBySharing == true && before?.sharing == true)
        #expect(call.engine.operations == [.setMute(.screen, .muted)])
        guard case .inviting(let invite)? = after?.phase else {
            Issue.record("the call is no longer ringing: \(String(describing: after?.phase))")
            return
        }
        #expect(invite.mute.screen == .muted)
        #expect(CallMediaFacts(.inviting(invite)).placedBySharing)
        #expect(CallMediaFacts(.inviting(invite)).sharing == false)
    }

    /// Stop Sharing during a call shared from Share My Screen: the screen track and its capture stop first, and only
    /// then is the stream removed through a renegotiation, so no frame leaves the Mac after the press. Before it the
    /// window reads the share running in a call not placed by sharing.
    @Test func stopSharingDuringACallStopsTheScreenBeforeRemovingIt() async throws {
        // Arrange
        let call = try await RegistryCall.connected(in: CallIDs.room("sharing"))
        let actions = RegistryCallActions(registry: call.registry, devices: CallDeviceChoice())
        let room = call.room
        let sharing = await call.registry.requestChange(.startSharing(Self.screen), in: room)
        await call.answerNegotiation()
        let started = await sharing.outcome()
        let shared = await call.snapshot().map { CallMediaFacts($0.phase) }
        let before = call.engine.operations.count

        // Act
        let (removing, press) = await call.observe({ _ = await actions.setSharing(false, in: room) }) { snapshot in
            if case .removeStream = RegistryCall.purpose(of: snapshot) { true } else { false }
        }
        await call.registry.hangUp(in: room)
        await press.value

        // Assert
        #expect(started == .changed)
        #expect(shared?.sharing == true && shared?.placedBySharing == false)
        #expect(removing != nil)
        #expect(Array(call.engine.operations.dropFirst(before)) == [.setMute(.screen, .muted), .removeVideo(LocalStream.screenShareID)])
    }

    /// A call placed by sharing that turns on the camera adds a second, camera-only stream: the window reads a camera
    /// track from the added stream while the screen keeps sharing.
    @Test func cameraAddedToACallPlacedBySharingIsReadFromTheAddedStream() async throws {
        // Arrange
        let call = try await RegistryCall.placed(
            in: CallIDs.room("sharing-camera"), media: .video, capture: CapturePlan(audio: .microphone, video: .screen(Self.screen)))
        try await call.answer()
        let room = call.room

        // Act
        let request = await call.registry.requestChange(.turnOnCamera(.camera(.systemDefault)), in: room)
        let adding = await call.snapshot()
        await call.registry.hangUp(in: room)
        _ = await request.outcome()

        // Assert
        let facts = adding.map { CallMediaFacts($0.phase) }
        #expect(adding.flatMap(RegistryCall.purpose) == .addVideo(.secondStream(LocalStream(id: LocalStream.userMediaID, purpose: .userMedia, audio: .absent, video: .sent))))
        #expect(facts?.cameraTrack == true)
        #expect(facts?.placedBySharing == true && facts?.sharing == true)
    }

    /// What the engine reports drawing of Bob's streams is what the window draws: his camera, then his shared screen
    /// with his camera muted.
    @Test func peerPicturesAreReadFromWhatTheEngineDraws() async throws {
        // Arrange
        let call = try await RegistryCall.connected(in: CallIDs.room("pictures"))
        let camera = RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .absent)
        let screen = RemoteMedia(userMedia: .present(audio: .playing, video: .muted), screenShare: .present(audio: .none, video: .drawn))

        // Act
        await call.registry.deliver(.remoteMedia(camera), from: MediaSessionID(1))
        let showingCamera = await call.snapshot().map { CallMediaFacts($0.phase) }
        await call.registry.deliver(.remoteMedia(screen), from: MediaSessionID(1))
        let showingScreen = await call.snapshot().map { CallMediaFacts($0.phase) }
        await call.registry.hangUp(in: call.room)

        // Assert
        #expect(showingCamera?.remoteCamera == true && showingCamera?.remoteScreen == false)
        #expect(showingScreen?.remoteCamera == false && showingScreen?.remoteScreen == true)
    }
}
