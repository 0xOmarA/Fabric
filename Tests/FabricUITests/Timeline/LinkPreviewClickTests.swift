import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A person's click on a link preview card, through the window's own hit test as a click reaches a view (`PointerPath`):
/// the middle of the card opens the link (recorded by the window's action recorder, so nothing leaves the process), and
/// Hide Preview takes the card away.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkPreviewClickTests {
    /// A press in the middle of a shown card reaches the card and opens its link.
    @Test func clickInTheMiddleOfACardOpensItsLink() async throws {
        // Arrange
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(3, links: [1]))
        await scene.previews.untilSettled()
        scene.window.layout()
        let card = try #require(Self.card(of: "$m1", in: scene))
        let frame = card.convert(card.bounds, to: nil)
        let pointer = PointerPath(window: scene.window.window)

        // Act
        let pressed = pointer.press(at: CGPoint(x: frame.midX, y: frame.midY))
        let opened = scene.window.actions.opened.map(LinkPreviewTimelineTests.url)
        scene.close()

        // Assert
        #expect(pressed.map { $0 === card || $0.isDescendant(of: card) } == true, "the press reached \(String(describing: pressed))")
        #expect(opened == ["https://example.com/1"])
    }

    /// A press on Hide Preview, with the pointer over the card, reaches the button and takes the card away.
    @Test func clickOnHidePreviewHidesTheCard() async throws {
        // Arrange
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(3, links: [1]))
        await scene.previews.untilSettled()
        scene.window.layout()
        let card = try #require(Self.card(of: "$m1", in: scene))
        let hide = card.hideButton.convert(card.hideButton.bounds, to: nil)
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: CGPoint(x: hide.midX - 30, y: hide.midY))

        // Act
        let pressed = pointer.press(at: CGPoint(x: hide.midX, y: hide.midY))
        await Task.yield()
        scene.window.layout()
        let shown = Self.card(of: "$m1", in: scene)
        let opened = scene.window.actions.opened
        scene.close()

        // Assert
        #expect(pressed === card.hideButton, "the press reached \(String(describing: pressed))")
        #expect(shown == nil)
        #expect(scene.window.timeline.statistics.previewUpdates == 2)
        #expect(opened.isEmpty)
    }

    /// The shown card of the row of `event`.
    static func card(of event: String, in scene: PreviewScene) -> LinkPreviewCardView? {
        guard let id = try? EventId(event) else {
            return nil
        }
        return scene.window.rowViews().values.first { $0.item?.id == .item(.event(id)) }?.previewCards.first { !$0.isHidden }
    }
}
