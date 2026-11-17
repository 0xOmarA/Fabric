import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricVoIP
import Testing

/// A missed call's Call Back does what its name says (K8): the window shows the missed call's conversation and places a
/// voice call there, as the header's call button does, instead of only opening the conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallBackNavigationTests {
    /// The Call Back destination shows the room and places a voice call: the microphone is prepared and the invite
    /// recorded as a send.
    @Test func callBackPlacesAVoiceCallInTheMissedCallsRoom() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let room = open.rooms[0]

        // Act
        open.window.navigate(to: .callBack(open.account.key, room))
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        await open.scene.settle { open.session.calls.live[room] != nil }
        let plans = open.scene.callMedia.engine.plans
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(plans == [CapturePlan(audio: .microphone, video: .none)])
        #expect(shown == room)
    }
}
