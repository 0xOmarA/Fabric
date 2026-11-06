import FabricAPI
import FabricAppRole
import FabricCore
import FabricProtocol
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// Hold, Turn On Camera and sharing during a call through the production composition (CR-W14-17 (1) to (3), A100,
/// A102, A103): the account's `AccountCalls` as the launched window built it, over the scene's scripted engine instead
/// of WebRTC, with a connected call Alice placed and the account answered. A sharing selection the account's calls hold
/// no content for is refused before the registry is asked; a hold, and the camera the Calls pane chose, reach the
/// registry and the engine and wait for Alice's answer. No device is opened and nothing asks for access.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallChangeCompositionTests {
    /// The prefix of a `PUT /send` of an `m.call.negotiate` in the scene's first room.
    private static let negotiatePath = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.negotiate/"

    /// Share My Screen with a selection nobody registered (no picker result names it) is refused as no screen: the
    /// engine is asked to add nothing, no negotiation is sent, and the call stays connected.
    @Test func unregisteredSharingSelectionIsRefusedBeforeTheRegistryIsAsked() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let connected = try await Self.connectCall(in: open)

        // Act
        let outcome = await open.scene.settled { await calls.change(.startSharing(ScreenShareSelection(contentID: "never-picked")), in: room) }
        let added = open.scene.callMedia.engine.addedVideos
        let phase = await calls.registry.sessions().first { $0.call.room == room }?.phase
        let negotiations = open.scene.transport.requests(.put, under: Self.negotiatePath)
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(connected)
        #expect(outcome == .failed(.capture(.noDevice(.screen))))
        #expect(added.isEmpty)
        #expect(negotiations.isEmpty)
        #expect(Self.isConnected(phase))
    }

    /// Hold Call through the account's calls reaches the registry: the engine is told to hold the call's sending, and
    /// the change waits for Alice's answer to its negotiation, so hanging up first ends it as `callEnded`.
    @Test func holdThroughTheAccountsCallsReachesTheRegistry() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let connected = try await Self.connectCall(in: open)
        let change = PendingChange()

        // Act
        let running = open.scene.start("test.callChange") { change.outcome = await calls.change(.hold, in: room) }
        await open.scene.settle { !open.scene.callMedia.engine.holds.isEmpty || change.outcome != nil }
        let waitingForAnswer = change.outcome == nil
        await calls.registry.hangUp(in: room)
        await open.scene.settle { change.outcome != nil }
        await running.value
        let holds = open.scene.callMedia.engine.holds
        await open.close()

        // Assert
        #expect(connected)
        #expect(waitingForAnswer)
        #expect(holds == [.hold])
        #expect(change.outcome == .failed(.callEnded))
    }

    /// Turn On Camera with the account's `cameraSource` adds the camera the Calls pane chose to the voice call's own
    /// stream, and waits for Alice's answer to its negotiation.
    @Test func turnOnCameraAddsTheCameraTheCallsPaneChose() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let connected = try await Self.connectCall(in: open)
        calls.devices.select(.pinned(uniqueID: "camera-7"))
        let change = PendingChange()

        // Act
        let running = open.scene.start("test.callChange") { change.outcome = await calls.change(.turnOnCamera(calls.cameraSource), in: room) }
        await open.scene.settle { !open.scene.callMedia.engine.addedVideos.isEmpty || change.outcome != nil }
        let waitingForAnswer = change.outcome == nil
        await calls.registry.hangUp(in: room)
        await open.scene.settle { change.outcome != nil }
        await running.value
        let added = open.scene.callMedia.engine.addedVideos
        await open.close()

        // Assert
        #expect(connected)
        #expect(waitingForAnswer)
        #expect(added == [AddedVideo(stream: LocalStream.userMediaID, source: .camera(.camera(.pinned(uniqueID: "camera-7"))))])
        #expect(change.outcome == .failed(.callEnded))
    }

    /// Alice's version 1 voice call in the first room reaches the account's registry, the account answers it without a
    /// microphone, the answer goes out once gathering completes and ICE connects; returns whether the call is connected.
    private static func connectCall(in open: OpenWindow) async throws -> Bool {
        let calls = open.session.calls
        let room = open.rooms[0]
        let invite = try aliceInvite()
        await calls.registry.receive(
            invite, in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await calls.registry.answer(in: room, capture: CapturePlan(audio: .receiveOnly, video: .none))
        let session = try #require(open.scene.callMedia.engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: session)
        await calls.registry.deliver(.connection(.connected), from: session)
        return Self.isConnected(await calls.registry.sessions().first { $0.call.room == room }?.phase)
    }

    /// Whether `phase` is connected with nothing being negotiated.
    private static func isConnected(_ phase: CallSessionPhase?) -> Bool {
        guard case .connected = phase else {
            return false
        }
        return true
    }

    /// Alice's version 1 voice invite for the account, describing her one `m.usermedia` stream, so every negotiated
    /// control is offered once the call connects.
    private static func aliceInvite() throws -> CallSignal {
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("alice-usermedia"), purpose: .userMedia, audio: .unmuted, video: .unmuted)
        ])
        return CallSignal(
            call: try CallID("change-call"), sender: CallParty(user: AppScene.alice, party: try CallPartyID("alicedev")),
            level: .current,
            kind: .invite(InviteSignal(offer: offer, lifetime: .seconds(60), target: .user(AppScene.me), media: offer.offeredMedia, streams: streams)))
    }
}

/// The outcome of a change running in its own task, read by the test while it waits.
@MainActor
private final class PendingChange {
    /// The outcome, once the change returned.
    var outcome: MediaChangeOutcome?
}
