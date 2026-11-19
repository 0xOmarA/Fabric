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

/// The person page Show Profile opens in the details pane, frame by frame (the owner's report of 2026-11-18, "the app
/// seems to be full of these flickers"; the rows helper's 60 Hz recording): a person whose photo is at hand gets a page
/// that shows the photo and their name in its first frame, never the generated picture or their user ID a frame before;
/// the conversation beside it is laid out at its new width when the page shows.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PersonPageFramesCompositionTests {
    /// Alice's photo.
    static let photo = "mxc://fabric.test/alice-face"

    /// What the details pane shows now: no page, or the page's picture and name.
    static func frame(of window: MainWindowController) -> String {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        guard window.split.isRightCardShown, let panel = window.details.panel else {
            return "no page"
        }
        let content = panel.body.content
        let picture: String =
            switch content.photo {
            case .photo: "the photo"
            default: "\(content.photo)"
            }
        return "page with \(picture), named \(content.name)"
    }

    /// Serves Alice's photo at every path the app asks it from.
    static func serve(_ scene: AppScene) throws {
        let bytes = try FilesTabActionsTests.png()
        for prefix in [
            "/_matrix/client/v1/media/thumbnail/fabric.test/alice-face", "/_matrix/client/v1/media/download/fabric.test/alice-face",
            "/_matrix/media/v3/thumbnail/fabric.test/alice-face", "/_matrix/media/v3/download/fabric.test/alice-face",
        ] {
            scene.transport.answer(.get, pathPrefix: prefix, status: 200, bytes: bytes)
        }
    }

    /// Alice with a name and a photo, her profile answering both: Show Profile opens her page, whose frames are no page,
    /// then the page with her photo and her name.
    @Test func thePageShowsThePhotoAndTheNameFromItsFirstFrame() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", avatar: Self.photo, in: try RoomId("!room0:fabric.test"), of: account.key)
            try Self.serve(scene)
        }
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: #"{"displayname":"Alice Liddell","avatar_url":"\#(Self.photo)"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        var frames: [String] = []
        let record = {
            let now = Self.frame(of: window)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        record()
        await open.scene.settle {
            record()
            return frames.last == "page with the photo, named Alice Liddell"
        }
        _ = await open.scene.rest()
        record()
        await open.close()

        // Assert
        #expect(frames == ["no page", "page with the photo, named Alice Liddell"], "\(frames)")
    }

    /// The conversation at its end beside a page that opens: once the page shows, every row on screen is laid out at the
    /// conversation's new width, the list still at its end.
    @Test func theConversationIsLaidOutAtItsNewWidthWhenThePageShows() async throws {
        // Arrange
        let (open, top) = try await ThreadPanelKeepsTheMessageInViewTests.shown(.atEnd)
        let window = open.window
        let before = window.timeline.table.bounds.width

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.split.isRightCardShown && window.details.panel != nil }
        let first = ThreadPanelKeepsTheMessageInViewTests.faults(open, top: top, place: .atEnd)
        _ = await open.scene.rest()
        let settled = ThreadPanelKeepsTheMessageInViewTests.faults(open, top: top, place: .atEnd)
        let after = window.timeline.table.bounds.width
        await open.close()

        // Assert
        #expect(after < before - 100, "the page took width: \(before) to \(after)")
        #expect(first.isEmpty, "\(first.count) faults as the page shows: \(first.prefix(4))")
        #expect(settled.isEmpty, "\(settled.count) faults at rest: \(settled.prefix(4))")
    }
}
