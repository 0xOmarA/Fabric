import AppKit
import FabricComponents
import FabricUI
import Testing

/// A rail tab's caption is part of its tile's one target with one hover state (the owner's report 15: "the label under
/// it must be part of the same target with one hover state"), in any window, as the message hover bar's is.
@MainActor
struct RailCaptionHoverTests {
    /// Mistake: the pointer on a tab's caption lighting nothing, or lighting the tile otherwise than on its icon; a point
    /// beside the item lighting it; the hover asleep in a window of an app that is not frontmost (a test copy, or Fabric
    /// behind another app), so neither icon nor caption ever lights; or the caption outside the tile's tracking area.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theCaptionLightsItsTileAsTheIconDoes(appearance: NSAppearance.Name) throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = try #require(window.contentView)
        let rail = RailView()
        rail.frame = NSRect(x: 0, y: 0, width: 72, height: 700)
        host.addSubview(rail)
        rail.layoutSubtreeIfNeeded()
        var findings: [String] = []

        // Act
        for tile in rail.tabTiles {
            let item = try #require(tile.labelReach, "\(tile.kind) has no item")
            let below = CGPoint(x: item.midX, y: item.maxY - 3)
            let above = CGPoint(x: item.midX, y: item.minY + 3)
            let caption = tile.bounds.contains(below) ? above : below
            let onCaption = tile.convert(caption, to: nil)
            let onIcon = tile.convert(CGPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: nil)
            let beside = rail.convert(CGPoint(x: rail.bounds.maxX + 40, y: rail.bounds.midY), to: nil)
            PointerHover.refresh(in: window, at: onIcon)
            let iconLook = (tile.isHovered, tile.layer?.backgroundColor)
            PointerHover.refresh(in: window, at: beside)
            let besideHovered = tile.isHovered
            PointerHover.refresh(in: window, at: onCaption)
            let captionLook = (tile.isHovered, tile.layer?.backgroundColor)
            PointerHover.refresh(in: window, at: beside)
            let areas = rail.subviews.flatMap { view in
                view.trackingAreas.filter { ($0.owner as AnyObject?) === tile.hover }.map { (view, $0) }
            }
            let covering = areas.filter { view, area in area.rect.contains(view.convert(onCaption, from: nil)) }
            if !iconLook.0 || !captionLook.0 { findings.append("\(tile.kind): icon \(iconLook.0), caption \(captionLook.0)") }
            if iconLook.1 != captionLook.1 { findings.append("\(tile.kind): the caption's look differs from the icon's") }
            if besideHovered { findings.append("\(tile.kind): lit from beside the rail") }
            if covering.isEmpty { findings.append("\(tile.kind): no tracking area of its hover covers the caption") }
            if !covering.allSatisfy({ $0.1.options.contains(.activeAlways) }) { findings.append("\(tile.kind): the caption's area sleeps while the app is not frontmost") }
        }
        window.close()

        // Assert
        #expect(findings.isEmpty, "\(findings)")
    }
}
