import AppKit
import FabricComponents
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The selected recent search's cross (B-14: an invisible 4 pt rim around the 12 pt mark removed the query on the
/// press itself) and the keyboard's row under a resting pointer (B-13). Each test names the mistake it fails on.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchRecentCrossTests {
    /// Two recent searches, the first selected, so its cross shows.
    static let recents = SearchPanelContent(
        chips: [], sections: [SearchPanelSection(header: .recentSearches, rows: [.recentSearch("budget"), .recentSearch("launch")])], footer: false)

    /// Mistake: a press that removes the query on its way down, so a press dragged away still removes it; a release
    /// outside the target removing it; any part of the target outside what the hover fill shows (a rim the pointer
    /// cannot see), or a point beyond it removing instead of acting on the row.
    @Test func theCrossRemovesOnlyOnAReleaseInsideTheTargetItShows() throws {
        // Arrange
        let bench = try PanelBench()
        bench.panel.show(Self.recents, selection: .row(0))
        bench.layout()
        var removed: [String] = []
        bench.panel.removeRecent = { removed.append($0) }
        let row = try checked(0, of: bench.rows, "the recent rows")
        let cross = row.remove
        let centre = cross.convert(CGPoint(x: cross.bounds.midX, y: cross.bounds.midY), to: nil)
        let rim = cross.convert(CGPoint(x: cross.bounds.midX + 9, y: cross.bounds.midY), to: nil)
        let beyond = cross.convert(CGPoint(x: cross.bounds.minX - 6, y: cross.bounds.midY), to: nil)
        let away = row.convert(CGPoint(x: 60, y: row.bounds.midY), to: nil)

        // Act
        let shown = (cross.isHidden, cross.frame.size, cross.isTarget(cross.convert(rim, from: nil)))
        // hitTest takes its point in the row's superview: the row's left edge plus the point's x, on the row's middle,
        // where the cross sits.
        let rimHit = row.hitTest(CGPoint(x: row.frame.minX + row.convert(rim, from: nil).x, y: row.frame.midY))
        let beyondHit = row.hitTest(CGPoint(x: row.frame.minX + row.convert(beyond, from: nil).x, y: row.frame.midY))
        cross.mouseDown(with: try Self.event(.leftMouseDown, at: centre, in: bench.window))
        let afterDown = (removed, cross.held)
        cross.mouseUp(with: try Self.event(.leftMouseUp, at: away, in: bench.window))
        let draggedAway = removed
        cross.mouseDown(with: try Self.event(.leftMouseDown, at: rim, in: bench.window))
        cross.mouseUp(with: try Self.event(.leftMouseUp, at: rim, in: bench.window))
        let released = removed
        cross.mouseEntered(with: try Self.event(.mouseMoved, at: centre, in: bench.window))
        let hover = (cross.hovered, cross.hoverFill.alphaComponent)
        bench.close()

        // Assert
        #expect(!shown.0 && shown.1 == CGSize(width: 22, height: 22) && shown.2, "\(shown)")
        #expect(rimHit === cross, "the rim the fill shows is the cross's: \(String(describing: rimHit))")
        #expect(beyondHit === row, "past the target the row takes the press: \(String(describing: beyondHit))")
        #expect(afterDown.0.isEmpty && afterDown.1, "\(afterDown)")
        #expect(draggedAway.isEmpty)
        #expect(released == ["budget"])
        #expect(hover.0 && hover.1 > 0, "\(hover)")
    }

    /// B-13. Mistake: the scroll that reveals the keyboard's row selecting the row that comes under the resting pointer,
    /// so Return acts on another row than the keyboard chose; or the pointer that did not move taking the selection
    /// afterwards.
    @Test func revealingTheKeyboardsRowUnderARestingPointerKeepsIt() throws {
        // Arrange
        let bench = try PanelBench()
        bench.panel.show(try SearchPointerTests.typed(), selection: .row(0))
        bench.layout()
        bench.point(at: try checked(2, of: bench.rows, "the suggestion rows"))
        let resting = bench.panel.selection

        // Act
        for index in 3...17 {
            bench.panel.select(.row(index))
        }
        bench.layout()
        let revealed = bench.panel.selection
        let chosen = try checked(17, of: bench.rows, "the suggestion rows")
        let scroller = try #require(PanelBench.descendants(of: bench.panel).compactMap { $0 as? NSScrollView }.first)
        let visible = scroller.documentVisibleRect.contains(chosen.frame)
        bench.panel.hover.recompute(.move)
        let still = bench.panel.selection
        bench.close()

        // Assert
        #expect(resting == .row(2))
        #expect(visible)
        #expect(revealed == .row(17), "\(revealed)")
        #expect(still == .row(17), "\(still)")
    }

    /// A mouse event of `type` at `point` in `window` (the cross's entry reads none of its own event).
    static func event(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
    }
}
