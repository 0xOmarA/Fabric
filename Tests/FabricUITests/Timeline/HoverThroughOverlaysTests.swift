import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// While something that takes the click lies over the transcript (the Delete modal's scrim, the health line's clear
/// card layer), no message is hovered under it: the pointer hovers a message only where a click would reach it. Once
/// the overlay goes, the next move of the pointer hovers what is under it. Each test walks a pointer path through the
/// real rows, bar and overlay of a timeline in a window (`PointerPath`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HoverThroughOverlaysTests {
    /// With the Delete modal open, the pointer crossing the dimmed transcript, the bar's place and the row above hovers
    /// nothing, and the bar the hover had before goes; a press where the bar was reaches the scrim, which cancels the
    /// modal and acts on no message; then the next move hovers the message under the pointer again.
    @Test(arguments: PointerPath.Order.allCases)
    func deleteModalsScrimHoversNoMessageUnderIt(order: PointerPath.Order) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight)
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let before = scene.state()
        let bar = scene.barFrame()
        let preview = try #require(scene.window.timeline.messagePreview(of: try EventId("$m1")))
        var answers: [Bool] = []
        _ = try #require(DeleteMessageModal.show(preview, in: scene.window.window) { answers.append($0) })

        // Act
        var seen: [String] = []
        for (name, point) in [
            ("in the row", CGPoint(x: scene.inLowerRowAwayFromBar.x + 6, y: scene.inLowerRowAwayFromBar.y)),
            ("bar's lower half", CGPoint(x: bar.midX, y: scene.line - 4)), ("bar's upper half", CGPoint(x: bar.midX, y: scene.line + 4)),
            ("row above", CGPoint(x: scene.upperRowFrame().midX, y: scene.upperRowFrame().maxY - 4)),
        ] {
            pointer.move(to: point)
            seen.append("\(name): \(scene.state())")
        }
        let pressed = pointer.press(at: CGPoint(x: bar.midX, y: scene.line + 4))
        let closed = DeleteMessageModal.showing(in: scene.window.window) == nil
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let after = scene.state()
        let performed = scene.window.actions.performed
        await scene.close()

        // Assert
        #expect(before == scene.hoveredLower, "\(before)")
        #expect(seen.allSatisfy { $0.hasSuffix("none hovered") }, "\(seen)")
        #expect(pressed is ModalScrimView, "\(String(describing: pressed))")
        #expect(closed && answers == [false], "\(answers)")
        #expect(performed.isEmpty, "\(performed)")
        #expect(after == scene.hoveredLower, "\(after)")
    }

    /// With a health line's card showing, its clear layer over the window takes every click outside the card: the
    /// pointer crossing the transcript under it hovers nothing; a press there closes the card and acts on no message;
    /// then the next move hovers the message under the pointer.
    @Test func healthCardsClearLayerHoversNoMessageUnderIt() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight)
        let window = scene.window.window
        let content = try #require(window.contentView)
        let pointer = PointerPath(window: window)
        let card = NSViewController()
        card.view = NSView(frame: NSRect(x: 0, y: 0, width: HealthDetailSurface.width, height: 80))
        var closedCards = 0
        let surface = HealthDetailSurface(content: card, label: "Details") { _ in closedCards += 1 }
        surface.hostWindow = window
        surface.runsDown = content.isFlipped
        surface.frame = content.bounds
        content.addSubview(surface)
        surface.place(beside: CGRect(x: 0, y: 0, width: 10, height: 10))
        let lower = scene.lowerRowFrame()
        let upper = scene.upperRowFrame()

        // Act
        var seen: [String] = []
        for point in [scene.inLowerRowAwayFromBar, CGPoint(x: lower.maxX - 40, y: scene.line - 4), CGPoint(x: lower.maxX - 40, y: scene.line + 4), CGPoint(x: upper.midX, y: upper.maxY - 4)] {
            pointer.move(to: point)
            seen.append(scene.state())
        }
        let pressed = pointer.press(at: scene.inLowerRowAwayFromBar)
        pointer.move(to: CGPoint(x: scene.inLowerRowAwayFromBar.x + 6, y: scene.inLowerRowAwayFromBar.y))
        let after = scene.state()
        let performed = scene.window.actions.performed
        await scene.close()

        // Assert
        #expect(seen.allSatisfy { $0 == "none hovered" }, "\(seen)")
        #expect(pressed === surface)
        #expect(closedCards == 1 && surface.isClosed)
        #expect(performed.isEmpty, "\(performed)")
        #expect(after == scene.hoveredLower, "\(after)")
    }
}
