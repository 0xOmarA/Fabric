import AppKit
import FabricCore
import FabricStrings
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

    /// VoiceOver hears a covered spoiler as hidden, never its words, and the message offers Reveal Spoiler; the action
    /// reveals it, after which the row reads its words, the link is an element VoiceOver can press, and the action is gone.
    @Test func voiceOverRevealsTheSpoilerThroughTheMessagesAction() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.coveredLink])
        let text = try scene.text(of: 1)
        let row = try #require(scene.window.rowViews().values.first { $0.textView === text })
        let link = try #require(scene.links(in: text).first)
        let coveredLabel = row.accessibilityLabel() ?? ""
        let coveredActions = row.accessibilityCustomActions()?.map(\.name) ?? []
        let reveal = try #require(row.accessibilityCustomActions()?.first { $0.name == L10n.a11yRevealSpoiler() })

        // Act
        let performed = reveal.handler?() ?? false
        let shownLabel = row.accessibilityLabel() ?? ""
        let shownActions = row.accessibilityCustomActions()?.map(\.name) ?? []
        let elements = text.regionElements(parent: row).compactMap { ($0 as? TextRegionElement)?.target }
        await scene.close()

        // Assert
        #expect(coveredLabel.contains(L10n.a11yHiddenSpoiler()), "\(coveredLabel)")
        #expect(!coveredLabel.contains("tap to reveal"), "\(coveredLabel)")
        #expect(coveredActions.contains(L10n.a11yRevealSpoiler()))
        #expect(performed)
        #expect(shownLabel.contains("tap to reveal"), "\(shownLabel)")
        #expect(!shownLabel.contains(L10n.a11yHiddenSpoiler()), "\(shownLabel)")
        #expect(!shownActions.contains(L10n.a11yRevealSpoiler()))
        #expect(elements == [link.target])
    }

    /// Space on the message the arrows chose reveals its hidden spoiler, as Reveal Spoiler does, and opens nothing.
    @Test func spaceOnTheChosenMessageRevealsItsSpoiler() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.coveredLink])
        let text = try scene.text(of: 1)
        let table = scene.window.timeline.table
        let index = try #require(scene.window.rowViews().first { $0.value.textView === text }?.key)
        var activated: [RegionTarget] = []
        text.onActivate = { activated.append($0) }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let space = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))

        // Act
        let before = text.hasCoveredSpoiler
        table.keyDown(with: space)
        let after = text.hasCoveredSpoiler
        await scene.close()

        // Assert
        #expect(before)
        #expect(!after)
        #expect(activated.isEmpty)
    }
}
