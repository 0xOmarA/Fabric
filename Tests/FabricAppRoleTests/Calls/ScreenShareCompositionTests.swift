import FabricAPI
import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import ScreenCaptureKit
import Testing

/// Placing a call by sharing a screen through the production composition (CR-W14-17 (1), A105, R064): the account's
/// `AccountCalls` as the launched window built it, over the scene's scripted engine instead of WebRTC. The picked
/// content is an empty `SCContentFilter` handed over as the picker's result would be; no picker is shown, no screen is
/// captured and nothing asks for screen-recording access.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ScreenShareCompositionTests {
    /// The prefix of the invite's `PUT /send` in the scene's first room.
    private static let invitePath = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.invite/"

    /// Content registered with the account's calls places a call to the room's other member whose capture is that
    /// screen with the microphone and no camera; its invite goes out with one `m.screenshare` stream in
    /// `sdp_stream_metadata`, and the call window opens.
    @Test func registeredScreenPlacesACallWithOneScreenShareStreamAndOpensTheWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let selection = calls.registerScreenContent(PickedScreenContent(SCContentFilter()))
        let registered = open.scene.callMedia.screens.holds(selection)

        // Act
        let outcome = await open.scene.settled { await calls.startScreenShare(selection, in: room) }
        let session = try #require(open.scene.callMedia.engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: session)
        await open.scene.transport.waitForRequests(1, .put, prefix: Self.invitePath)
        await open.scene.settle { calls.coordinator.windowRooms == [room] }
        let plans = open.scene.callMedia.engine.plans
        let body = try #require(open.scene.transport.requests(.put, under: Self.invitePath).first?.body)
        let invite = try CallInviteContent(json: JSONDocument.parse(body).root)
        let windows = calls.coordinator.windowRooms
        await open.close()

        // Assert
        #expect(registered)
        guard case .placed(let call) = outcome else {
            Issue.record("the call was not placed: \(outcome)")
            return
        }
        #expect(call.room == room)
        #expect(plans == [CapturePlan(audio: .microphone, video: .screen(selection))])
        #expect(invite.invitee == AppScene.alice)
        #expect(
            invite.streamMetadata?.streams
                == [StreamDescription(streamId: LocalStream.screenShareID.rawValue, purpose: .screenShare, audioMuted: false, videoMuted: false)])
        #expect(windows == [room])
    }

    /// Content the account's calls forgot (the picker's result of a call that ended) is refused as no screen: nothing
    /// is prepared and no window opens.
    @Test func forgottenScreenIsRefusedAndPreparesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let selection = calls.registerScreenContent(PickedScreenContent(SCContentFilter()))
        calls.forgetScreenContent(selection)

        // Act
        let outcome = await open.scene.settled { await calls.startScreenShare(selection, in: open.rooms[0]) }
        let plans = open.scene.callMedia.engine.plans
        let windows = calls.coordinator.windowRooms
        await open.close()

        // Assert
        #expect(outcome == .captureFailed(.noDevice(.screen)))
        #expect(plans.isEmpty)
        #expect(windows.isEmpty)
    }

    /// A room with a third member is not one to one: sharing a screen there places nothing.
    @Test func roomWithAThirdMemberPlacesNoScreenShare() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0])
        let calls = open.session.calls
        let selection = calls.registerScreenContent(PickedScreenContent(SCContentFilter()))

        // Act
        let outcome = await open.scene.settled { await calls.startScreenShare(selection, in: open.rooms[0]) }
        let plans = open.scene.callMedia.engine.plans
        await open.close()

        // Assert
        #expect(outcome == .notOneToOne)
        #expect(plans.isEmpty)
    }

    /// Content picked again while the call placed by sharing goes on is shared in that call's media session through
    /// the account's calls, with no new call prepared.
    @Test func screenPickedAgainIsSharedInTheCallPlacedBySharing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let room = open.rooms[0]
        let first = calls.registerScreenContent(PickedScreenContent(SCContentFilter()))
        let again = calls.registerScreenContent(PickedScreenContent(SCContentFilter()))
        _ = await open.scene.settled { await calls.startScreenShare(first, in: room) }
        let session = try #require(open.scene.callMedia.engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: session)

        // Act
        let outcome = await open.scene.settled { await calls.shareScreen(again, in: room) }
        let shares = open.scene.callMedia.engine.shares
        let prepared = open.scene.callMedia.engine.prepared
        await open.close()

        // Assert
        #expect(outcome == .sharing)
        #expect(shares == [ScriptedScreenShare(session: session, selection: again)])
        #expect(prepared == [session])
    }

    /// The running app's media parts hand picked content to the WebRTC engine that captures it: registering through
    /// them makes the engine hold the content, and forgetting through them makes it let go. No factory is created and
    /// nothing is captured; the engine is a test's, on silent devices.
    @Test func runningAppsPickedScreensAreTheEnginesContent() throws {
        // Arrange
        let parts = WebRTCMedia(time: ManualTimeSource().timeSource, configuration: .automated).media()
        let engine = try #require(parts.engine as? WebRTCCallEngine)

        // Act
        let selection = parts.screens.register(PickedScreenContent(SCContentFilter()))
        let heldAfterRegistering = engine.holdsScreenContent(selection)
        let answeredAfterRegistering = parts.screens.holds(selection)
        parts.screens.forget(selection)

        // Assert
        #expect(heldAfterRegistering)
        #expect(answeredAfterRegistering)
        #expect(engine.holdsScreenContent(selection) == false)
        #expect(parts.screens.holds(selection) == false)
    }
}
