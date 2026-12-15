import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The profile card, frame by frame (the owner's report of 2026-11-18, "the app seems to be full of these flickers"):
/// a person whose photo the conversation already shows gets a card that shows that photo in its first frame, never the
/// default avatar for a frame before it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfileCardFramesCompositionTests {
    /// Alice's photo.
    static let photo = "mxc://fabric.test/alice-face"

    /// What the card shows now: nothing, or its photo's kind.
    static func frame(of window: MainWindowController) -> String {
        guard let card = window.details.card else {
            return "no card"
        }
        switch card.photo {
        case .photo: return "card with the photo"
        default: return "card with \(card.photo)"
        }
    }

    private static func roomWithPhoto() async throws -> OpenWindow {
        let bytes = try FilesTabActionsTests.png()
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", avatar: Self.photo, in: try RoomId("!room0:fabric.test"), of: account.key)
            for prefix in ["/_matrix/client/v1/media/thumbnail/fabric.test/alice-face", "/_matrix/client/v1/media/download/fabric.test/alice-face",
                "/_matrix/media/v3/thumbnail/fabric.test/alice-face", "/_matrix/media/v3/download/fabric.test/alice-face"]
            {
                scene.transport.answer(.get, pathPrefix: prefix, status: 200, bytes: bytes)
            }
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.statistics.profilePhotos.isEmpty && Self.rowShowsPhoto(window) }
        return open
    }

    /// A slow server cannot replace the known name and picture with temporary placeholders.
    @Test func openingAProfileUsesTheMessageIdentityBeforeTheServerAnswers() async throws {
        // Arrange
        let open = try await Self.roomWithPhoto()
        let window = open.window
        let path = "/_matrix/client/v3/profile/@alice:fabric.test"
        open.scene.transport.hold(.get, path)

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: nil, in: open.rooms[0])
        await open.scene.settle { window.details.panel != nil }
        let first = window.details.panel?.content
        open.scene.transport.answerOnce(.get, path, status: 200, body: #"{"displayname":"Alice Global"}"#)
        await open.scene.settle { window.statistics.profilePhotos.count == 1 }
        let final = window.details.panel?.content
        await open.close()

        // Assert
        #expect(first?.name == "Alice Liddell")
        guard case .photo? = first?.photo else {
            Issue.record("The profile lost the message's photo while the server was answering")
            return
        }
        #expect(final?.name == "Alice Liddell")
    }

    /// Alice's photo shows on her message's row; her card, opened from her name, shows it from its first frame.
    @Test func aCardShowsThePhotoTheConversationShowsFromItsFirstFrame() async throws {
        // Arrange
        let open = try await Self.roomWithPhoto()
        let window = open.window
        let rowPhoto = Self.rowShowsPhoto(window)
        var frames: [String] = []
        let record = {
            let now = Self.frame(of: window)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()

        // Act
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        record()
        await open.scene.settle {
            record()
            return frames.last == "card with the photo"
        }
        await open.close()

        // Assert
        #expect(rowPhoto, "the conversation shows Alice's photo first")
        #expect(frames == ["no card", "card with the photo"], "\(frames)")
    }

    /// Whether a message row of the conversation shows a photo as its sender's avatar.
    static func rowShowsPhoto(_ window: MainWindowController) -> Bool {
        var found = false
        window.timeline.table.enumerateAvailableRowViews { view, _ in
            guard let row = view as? TimelineRowView else {
                return
            }
            if case .photo? = row.avatarContent {
                found = true
            }
        }
        return found
    }
}
