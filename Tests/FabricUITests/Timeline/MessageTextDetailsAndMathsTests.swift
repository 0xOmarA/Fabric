import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTextLayout
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The rest of a message text's pointer behaviour (DESIGN C41, ES 1.7.2), in the laid-out timeline window: hovering a
/// formula shows its LaTeX source as a standard tooltip, and a click on a `details` block's summary opens the block in
/// that message only, the row growing to show it, while a second click closes it again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageTextDetailsAndMathsTests {
    /// Which `details` blocks message `index` is laid out with now: what its row gets the next time it is typeset.
    static func details(of index: Int, in scene: LinkScene) throws -> DetailsDisclosure? {
        let timeline = scene.window.timeline
        let id = TimelineRowID.item(.event(try EventId("$m\(index)")))
        let item = try #require(timeline.displayed.first { $0.id == id })
        let width = try #require(timeline.layoutWidth)
        return timeline.environment.textLayout.textRow(for: item, width: width)?.key.details
    }

    /// A formula between plain words.
    static let maths =
        #"{"msgtype":"m.text","body":"area","format":"org.matrix.custom.html","formatted_body":"The area is <span data-mx-maths='\\pi r^2'>πr<sup>2</sup></span> exactly"}"#
    /// A `details` block whose body only shows once it is open.
    static let details =
        #"{"msgtype":"m.text","body":"more","format":"org.matrix.custom.html","formatted_body":"<details><summary>Show the plan</summary>The plan has three steps and a long body that only shows once the block is open</details>"}"#

    /// Over the formula the text's tooltip is its LaTeX source, over the plain words beside it there is none, and a
    /// click on the formula still reaches the text (the tooltip's view takes no click).
    @Test func aFormulaShowsItsLaTeXSourceOnHover() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.maths])
        let text = try scene.text(of: 1)
        let formula = try #require(text.text?.maths.first)
        let rect = try #require(formula.rects.first).cgRect
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        let plain = try #require(text.lineFrames.first).origin.applying(CGAffineTransform(translationX: 2, y: 4))

        // Act
        let overFormula = text.toolTip(at: middle)
        let overPlain = text.toolTip(at: plain)
        let hit = PointerPath(window: scene.window.window).view(at: text.convert(middle, to: nil))
        await scene.close()

        // Assert
        #expect(overFormula == #"\pi r^2"#)
        #expect(overPlain == nil)
        #expect(hit === text)
    }

    /// Two messages with a closed `details` block: a click on the first one's summary opens its block (its body is laid
    /// out and its row grows), the second message's block stays closed, and a second click closes the first again,
    /// the row back to its height.
    @Test func aClickOnASummaryOpensThatMessagesBlockAndASecondClosesIt() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.details, 2: Self.details])
        let first = try scene.text(of: 1)
        let summary = try #require(first.regionFrames.first { if case .disclosure = $0.target { true } else { false } }?.rects.first)
        let point = first.convert(CGPoint(x: summary.midX, y: summary.midY), to: nil)
        let closedHeight = first.bounds.height
        let pointer = PointerPath(window: scene.window.window)
        let body = "three steps"

        // Act
        pointer.press(at: point)
        await scene.window.timeline.tasks.untilRunning(atMost: 0)
        scene.window.layout()
        let opened = try scene.text(of: 1)
        let openState = (shows: opened.text?.attributedString.string.contains(body) == true, height: opened.bounds.height)
        let otherShows = try scene.text(of: 2).text?.attributedString.string.contains(body) == true
        let laidOut = try [1, 2].map { try Self.details(of: $0, in: scene) }
        let summaryAgain = try #require(opened.regionFrames.first { if case .disclosure = $0.target { true } else { false } }?.rects.first)
        pointer.press(at: opened.convert(CGPoint(x: summaryAgain.midX, y: summaryAgain.midY), to: nil))
        await scene.window.timeline.tasks.untilRunning(atMost: 0)
        scene.window.layout()
        let closed = try scene.text(of: 1)
        let closedAgain = (shows: closed.text?.attributedString.string.contains(body) == true, height: closed.bounds.height)
        await scene.close()

        // Assert
        #expect(openState.shows)
        #expect(openState.height > closedHeight)
        #expect(!otherShows)
        #expect(laidOut.first != .allCollapsed && laidOut.last == .allCollapsed, "the clicked message's layout opens its block, the other's does not: \(laidOut)")
        #expect(!closedAgain.shows)
        #expect(closedAgain.height == closedHeight)
    }
}
