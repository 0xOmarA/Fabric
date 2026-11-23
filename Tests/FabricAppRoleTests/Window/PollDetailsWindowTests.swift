import AppKit
import CoreImage
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Poll Details through the production composition (DESIGN.md C44, C66): the message menu's item reads the poll's voters
/// from the account's store and shows them in the window's popover, which the in-process scene records off screen.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PollDetailsWindowTests {
    /// Alice's poll in Room 0 and her vote for Wednesday: Poll Details lists Wednesday with Alice, then Tuesday, then
    /// "No Votes" with the account's user, the room's other member. The account's scope holds the popover while it shows,
    /// so the account's departure would dismiss it, and lets go of it once it closes.
    @Test func pollDetailsFromTheMenuListsTheRoomsVoters() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let start = #"{"m.poll":{"kind":"m.disclosed","max_selections":1,"question":{"m.text":[{"body":"Which day?"}]},"answers":[{"m.id":"tue","m.text":[{"body":"Tuesday"}]},{"m.id":"wed","m.text":[{"body":"Wednesday"}]}]}}"#
        let vote = #"{"m.relates_to":{"rel_type":"m.reference","event_id":"$poll:fabric.test"},"m.selections":["wed"]}"#
        let photoURI = try MxcUri("mxc://example.org/tern")
        let bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
        let photo = try #require(CIContext().createCGImage(CIImage(color: .blue).cropped(to: bounds), from: bounds))
        let member = SceneState(
            type: "m.room.member", content: #"{"membership":"join","avatar_url":"\#(photoURI.rawValue)"}"#, stateKey: AppScene.alice.rawValue)
        let open = try await OpenWindow.launch(
            rooms: 1,
            extra: [
                SceneMessage(room: room, id: "$poll:fabric.test", type: "m.poll.start", content: start, timestamp: 1_700_000_200_000),
                SceneMessage(room: room, id: "$vote:fabric.test", type: "m.poll.response", content: vote, timestamp: 1_700_000_210_000),
            ], state: [0: [member]])
        guard case .offscreen(let surfaces) = open.scene.parts.presentation else {
            Issue.record("the scene presents on screen")
            await open.close()
            return
        }
        open.session.keptPictures.keep(photo, for: photoURI)
        try await open.showRoomWithRows(room)
        let poll = try EventId("$poll:fabric.test")
        await open.scene.settle { open.window.timeline.displayed.contains { $0.id == .item(.event(poll)) } }
        let row = try #require(open.window.timeline.displayed.first { $0.id == .item(.event(poll)) })

        // Act
        open.window.timeline.perform(.pollDetails, on: row)
        let showedShellImmediately = surfaces.pollDetails?.content.groups.isEmpty == true
        await open.scene.settle { surfaces.pollDetails?.content.groups.isEmpty == false }
        let groups = surfaces.pollDetails?.content.groups
        surfaces.pollDetails?.loadViewIfNeeded()
        await open.scene.settle { surfaces.pollDetails?.avatarViews.first?.content == .photo(photo) }
        let voterPhoto = surfaces.pollDetails?.avatarViews.first?.content
        let heldWhileShown = open.session.ui.presented.contains(.pollDetails)
        surfaces.pollDetails?.dismiss?()
        let heldAfterClosing = open.session.ui.presented.contains(.pollDetails)
        await open.close()

        // Assert
        #expect(showedShellImmediately)
        #expect(groups?.map(\.title) == ["Wednesday", "Tuesday", "No Votes"])
        #expect(groups?.first?.rows.map(\.user) == ["@alice:fabric.test"])
        #expect(groups?.last?.rows.map(\.user) == ["@me:fabric.test"])
        #expect(voterPhoto == .photo(photo))
        #expect(heldWhileShown)
        #expect(!heldAfterClosing)
    }
}
