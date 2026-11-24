import AppKit
import FabricComponents
import FabricAPI
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricUI

/// A message's link preview card as an assistive application in another process finds it (ES 1.8.9, DESIGN C42): one of
/// the message element's parts (`TimelineRowCell`), beside the text's links, and the card's Hide Preview inside it.
/// The acceptance row C4 (`scripts/acceptance.sh --only C4`) reads the same card from outside the process.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkPreviewElementTests {
    /// A message with a link whose preview arrived: its element lists the card as a link part named by the page's title,
    /// site and description, pointing back at the element, the same object each time it is asked; the card's one child
    /// is Hide Preview, pointing back at the card. Pressing the card opens the link, and pressing Hide Preview takes the
    /// card away, each only after the press has answered.
    @Test func cardIsOneOfTheMessagesPartsWithHidePreviewInside() async throws {
        // Arrange
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(5, links: [4]))
        await scene.previews.untilSettled()
        scene.window.layout()
        let row = TimelineRowID.item(.event(try EventId("$m4")))
        let element = try #require(TimelineMessageElementTests.element(of: row, in: scene.window)?.cell?.element)

        // Act
        let parts = (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        let card = parts.first { $0 is LinkPreviewCardView }
        let cardAskedAgain = (element.accessibilityChildren() ?? []).first { $0 is LinkPreviewCardView }
        let textLink = parts.first { $0.accessibilityRole() == .link && !($0 is LinkPreviewCardView) }
        let hide = (card?.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }.first
        let cardPressed = card?.accessibilityPerformPress() ?? false
        let openedBeforeAnswering = scene.window.actions.opened.count
        await Task.yield()
        let opened = scene.window.actions.opened.map(LinkPreviewTimelineTests.url)
        let hidePressed = hide?.accessibilityPerformPress() ?? false
        let updatesBeforeAnswering = scene.window.timeline.statistics.previewUpdates
        await Task.yield()
        scene.window.layout()
        let partsAfterHide = (element.accessibilityChildren() ?? []).filter { $0 is LinkPreviewCardView }
        scene.close()

        // Assert
        #expect(card?.accessibilityRole() == .link)
        #expect(card?.accessibilityLabel() == L10n.linkPreviewLabelWithDescription(title: "Page 4", site: "Example", description: "A page about 4."))
        #expect((card?.accessibilityParent() as AnyObject?) === element)
        #expect(card != nil && (cardAskedAgain as AnyObject?) === (card as AnyObject?))
        #expect(textLink?.accessibilityLabel()?.contains("example.com/4") == true)
        #expect(hide?.accessibilityRole() == .button)
        #expect(hide?.accessibilityLabel() == "Hide Preview")
        #expect((hide?.accessibilityParent() as AnyObject?) === (card as AnyObject?))
        #expect(cardPressed && openedBeforeAnswering == 0)
        #expect(opened == ["https://example.com/4"])
        #expect(hidePressed && updatesBeforeAnswering == 1)
        #expect(partsAfterHide.isEmpty)
        #expect(scene.window.timeline.statistics.previewUpdates == 2)
    }
}
