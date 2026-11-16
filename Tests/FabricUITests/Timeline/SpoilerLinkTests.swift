import AppKit
import FabricCore
import FabricTextLayout
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A spoiler that wraps a link (the hostile-input audit's A4): in the timeline window, the first click on the covered
/// words reveals them and opens nothing; only a click on the revealed link activates it. While covered the link shows
/// no underline, the message's context menu does not lead with it, and VoiceOver gets no element for it, so nothing
/// reads or presses what the person has not chosen to see.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SpoilerLinkTests {
    /// A message whose spoiler covers a link.
    static let coveredLink =
        #"{"msgtype":"m.text","body":"see it now","format":"org.matrix.custom.html","formatted_body":"see <span data-mx-spoiler><a href='https://evil.example/x'>tap to reveal</a></span> now"}"#

    @Test func theFirstClickRevealsAndOnlyAClickOnTheRevealedLinkOpensIt() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.coveredLink])
        let text = try scene.text(of: 1)
        let link = try #require(scene.links(in: text).first)
        let spoiler = try #require(
            text.regionFrames.compactMap { region -> SpoilerID? in
                if case .spoiler(let id) = region.target {
                    return id
                }
                return nil
            }.first)
        var activated: [RegionTarget] = []
        text.onActivate = { activated.append($0) }
        let menuWhileCovered = text.linkTarget(at: link.center)
        let elementsWhileCovered = text.regionElements(parent: text).count

        // Act
        text.mouseDown(with: try scene.event(.leftMouseDown, at: link.center))
        text.mouseUp(with: try scene.event(.leftMouseUp, at: link.center))
        let afterFirst = (revealed: text.isRevealed(spoiler), activated: activated)
        let menuWhenShown = text.linkTarget(at: link.center)
        let elementsWhenShown = text.regionElements(parent: text).compactMap { ($0 as? TextRegionElement)?.target }
        text.mouseDown(with: try scene.event(.leftMouseDown, at: link.center))
        text.mouseUp(with: try scene.event(.leftMouseUp, at: link.center))
        let afterSecond = activated
        await scene.close()

        // Assert
        #expect(menuWhileCovered == nil)
        #expect(elementsWhileCovered == 0)
        #expect(afterFirst.revealed)
        #expect(afterFirst.activated.isEmpty)
        #expect(menuWhenShown == link.target)
        #expect(elementsWhenShown == [link.target])
        #expect(afterSecond == [link.target])
    }
}
