import AppKit
import Testing

@testable import FabricUI

/// The owner's report 15 of 2026-11-22: in the rail only the icon reacted to a click; the label under it must be part of
/// the same click target, with one hover state for both.
@MainActor
@Suite
struct RailLabelTargetTests {
    /// A click on a tab's label, or in the gap between its tile and its label, reaches the tab's tile and chooses the
    /// tab; the pointer over the label hovers the tile by the same rule, and the tile's hover tracks the label's area.
    @Test func aTabsLabelIsPartOfItsTilesClickAndHover() throws {
        // Arrange
        let rail = RailView()
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 72, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = rail
        rail.layoutSubtreeIfNeeded()
        var chosen: [RailTab] = []
        rail.onTab = { chosen.append($0) }
        let index = try #require(RailTab.allCases.firstIndex(of: .directMessages))
        let tile = rail.tabTiles[index]
        let label = try #require(rail.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == RailTab.directMessages.label })
        let labelPoint = rail.convert(CGPoint(x: label.frame.midX, y: label.frame.midY), to: nil)
        let gapPoint = rail.convert(CGPoint(x: tile.frame.midX, y: (min(tile.frame.maxY, label.frame.maxY) + max(tile.frame.minY, label.frame.minY)) / 2), to: nil)
        let besidePoint = rail.convert(CGPoint(x: label.frame.midX, y: label.frame.midY + (rail.isFlipped ? 40 : -40)), to: nil)

        // Act
        let labelHit = Self.hitView(rail.windowHit(at: labelPoint))
        let gapHit = Self.hitView(rail.windowHit(at: gapPoint))
        let hoveredOverLabel = tile.receivesClick(at: labelPoint)
        let hoveredBeside = tile.receivesClick(at: besidePoint)
        let tracksLabel = rail.subviews.contains { view in
            view.trackingAreas.contains { $0.owner === tile.hover && $0.rect.contains(view.convert(labelPoint, from: nil)) }
        }
        let click = InactiveWindowClick.second("the DMs label", on: tile, at: labelPoint)
        window.close()

        // Assert
        #expect(labelHit === tile, "\(String(describing: labelHit))")
        #expect(gapHit === tile, "\(String(describing: gapHit))")
        #expect(hoveredOverLabel && !hoveredBeside)
        #expect(tracksLabel)
        #expect(click.acted && chosen == [.directMessages], "\(click), chose \(chosen)")
    }

    /// The view a window hit found, if any.
    static func hitView(_ hit: WindowHit) -> NSView? {
        if case .view(let view) = hit {
            return view
        }
        return nil
    }
}
