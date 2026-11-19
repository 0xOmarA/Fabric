import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricUI

/// A link preview's picture opens in the media viewer (DESIGN.md C71, C42): a click on the card's image hands the window
/// the page's image as a picture of the message, named by the page's title; a click on the rest of the card still opens
/// the link; the image refuses the click that only brings Fabric forward, which the rest of the card takes; a card
/// without an image opens the link wherever it is clicked.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkPictureViewerTests {
    /// A press on the card's image asks the window to open the page's image as a picture; a press on its text opens the
    /// link and nothing else.
    @Test func aClickOnTheImageOpensThePictureAndTheRestOpensTheLink() async throws {
        // Arrange
        let scene = try await Self.scene(picture: true)
        let card = try #require(LinkPreviewClickTests.card(of: "$m1", in: scene))
        let picture = card.picture.convert(card.picture.bounds, to: nil)
        let title = card.convert(CGRect(x: 8, y: 8, width: 4, height: 4), to: nil)
        let pointer = PointerPath(window: scene.window.window)

        // Act
        pointer.press(at: CGPoint(x: picture.midX, y: picture.midY))
        let interactions = scene.window.actions.interactions.map(\.interaction)
        let openedByPicture = scene.window.actions.opened.count
        pointer.press(at: CGPoint(x: title.midX, y: title.midY))
        let opened = scene.window.actions.opened.map(LinkPreviewTimelineTests.url)
        scene.close()

        // Assert
        guard case .openLinkPicture(let item) = interactions.first else {
            Issue.record("the image's click asked for no picture: \(interactions)")
            return
        }
        let uri = try MxcUri("mxc://example.com/page-1")
        let event = try EventId("$m1")
        #expect(interactions.count == 1)
        #expect(item.kind == .image && item.media.url == uri)
        #expect(item.body.revealForDisplay() == "Page 1")
        #expect(item.header.event == event)
        #expect(MediaViewerItem(item)?.declaredSize == MediaViewerSize(width: 800, height: 600))
        #expect(openedByPicture == 0)
        #expect(opened == ["https://example.com/1"])
    }

    /// The card takes the first click into an inactive window where it opens the link, and refuses it on its image, so
    /// the click that only brings Fabric forward opens no viewer.
    @Test func theImageRefusesTheFirstClickAndTheRestOfTheCardTakesIt() async throws {
        // Arrange
        let scene = try await Self.scene(picture: true)
        let card = try #require(LinkPreviewClickTests.card(of: "$m1", in: scene))
        let picture = card.picture.convert(card.picture.bounds, to: nil)
        let title = card.convert(CGRect(x: 8, y: 8, width: 4, height: 4), to: nil)

        // Act
        let onPicture = card.acceptsFirstMouse(for: InactiveWindowClick.mouseDown(at: CGPoint(x: picture.midX, y: picture.midY), in: scene.window.window))
        let onTitle = card.acceptsFirstMouse(for: InactiveWindowClick.mouseDown(at: CGPoint(x: title.midX, y: title.midY), in: scene.window.window))
        scene.close()

        // Assert
        #expect(!onPicture)
        #expect(onTitle)
    }

    /// VoiceOver reaches the picture through the card's Open Picture action, which asks the window to open it once the
    /// call has answered; a card without a picture offers no such action.
    @Test func voiceOverOpensThePictureThroughOpenPicture() async throws {
        // Arrange
        let scene = try await Self.scene(picture: true)
        let card = try #require(LinkPreviewClickTests.card(of: "$m1", in: scene))

        // Act
        let actions = card.accessibilityCustomActions() ?? []
        let performed = actions.first?.handler?() ?? false
        await Task.yield()
        let interactions = scene.window.actions.interactions.map(\.interaction)
        let opened = scene.window.actions.opened.count
        scene.close()
        let bare = try await Self.scene(picture: false)
        let bareActions = try #require(LinkPreviewClickTests.card(of: "$m1", in: bare)).accessibilityCustomActions()
        bare.close()

        // Assert
        #expect(actions.map(\.name) == [L10n.actionOpenPicture()])
        #expect(performed)
        guard case .openLinkPicture(let item) = interactions.first else {
            Issue.record("Open Picture asked for no picture: \(interactions)")
            return
        }
        #expect(item.body.revealForDisplay() == "Page 1")
        #expect(opened == 0)
        #expect(bareActions == nil)
    }

    /// A card whose page has no image opens no picture: a click anywhere on it opens the link.
    @Test func aCardWithoutAnImageOpensTheLink() async throws {
        // Arrange
        let scene = try await Self.scene(picture: false)
        let card = try #require(LinkPreviewClickTests.card(of: "$m1", in: scene))
        let frame = card.convert(card.bounds, to: nil)
        let pointer = PointerPath(window: scene.window.window)

        // Act
        pointer.press(at: CGPoint(x: frame.midX, y: frame.midY))
        let interactions = scene.window.actions.interactions.count
        let opened = scene.window.actions.opened.map(LinkPreviewTimelineTests.url)
        scene.close()

        // Assert
        #expect(card.onOpenPicture == nil)
        #expect(interactions == 0)
        #expect(opened == ["https://example.com/1"])
    }

    // MARK: Fixtures

    /// Three messages, the second with a link whose page has an 800 × 600 image (drawn when `picture`), its card shown.
    static func scene(picture: Bool) async throws -> PreviewScene {
        let url = "https://example.com/1"
        let body = Data(
            #"{"og:title":"Page 1","og:site_name":"Example","og:image":"mxc://example.com/page-1","og:image:width":800,"og:image:height":600}"#.utf8)
        let preview = try #require(LinkPreview(url: try PreviewURL(url), body: body))
        let image = InWindowMediaViewerTests.image(side: 80)
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(3, links: [1]), answers: [url: .preview(preview)]) { source in
            source.picture = picture ? image : nil
        }
        await scene.previews.untilSettled()
        scene.window.layout()
        return scene
    }
}
